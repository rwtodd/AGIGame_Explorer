// Sierra MT-32 patch parser (Stage M0).
//
// Pure-Dart, clean-room parser for the Sierra `patch.001` resource and the
// `MT32.DRV`-embedded variant. The byte layout is defined by the Sierra
// data itself and the MT-32 SysEx model; the ScummVM SCI driver was used
// only as a format/behavior oracle (never transliterated).
//
// Shape classification is purely structural: the MT-32 shape walks from the
// timbre-count byte through the optional flagged sections and must consume
// exactly the effective size, while the GM shape is recognized by its
// trailing MIDI-size word (or by exceeding the MT-32 maximum size).
//
// This file owns parsing only. It builds no SysEx bytes and performs no
// synthesis; `sci_mt32_sysex.dart` turns a parsed patch into the
// initialization sequence the FFI layer (Stage M2) will feed to `playSysex`.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';

/// Size of one LCD text field (before/after/goodbye), in bytes.
const int kSciMt32LcdSize = 20;

/// Byte offset of the master-volume u16LE inside a patch resource.
const int kSciMt32VolumeOffset = 60;

/// Byte offset of the default reverb index (signed byte).
const int kSciMt32ReverbIndexOffset = 62;

/// Byte offset of the 11-byte embedded reverb SysEx message.
const int kSciMt32EmbeddedReverbSysExOffset = 63;

/// Byte offset of the transposed reverb-config table (11 configs x 3 bytes).
const int kSciMt32ReverbConfigOffset = 74;

/// Byte offset of patches 1-48 (256 + 128 bytes).
const int kSciMt32Patches1To48Offset = 107;

/// Size of the patches 1-48 part A chunk (addresses 0x050000).
const int kSciMt32PatchesPartASize = 256;

/// Size of the patches 1-48 part B chunk (address 0x050200).
const int kSciMt32PatchesPartBSize = 128;

/// Byte offset of the timbre-count byte (end of the fixed header).
const int kSciMt32TimbreCountOffset = 491;

/// Size of one timbre record in the patch memory.
const int kSciMt32TimbreRecordSize = 246;

/// Maximum number of timbre records in one patch.
const int kSciMt32MaxTimbres = 64;

/// Flag word (u16BE 0xABCD) introducing patches 49-96.
const int kSciMt32PatchesFlag = 0xABCD;

/// Flag word (u16BE 0xDCBA) introducing the rhythm key map + partial reserve.
const int kSciMt32RhythmFlag = 0xDCBA;

/// Size of one optional flagged section including its 2-byte flag:
/// 2 + 256 + 128 for patches 49-96.
const int kSciMt32PatchesSectionSize = 386;

/// Size of one optional flagged section including its 2-byte flag:
/// 2 + 256 + 9 for rhythm key map + partial reserve.
const int kSciMt32RhythmSectionSize = 267;

/// Fixed-header size before the timbre records (491 + 1).
const int kSciMt32HeaderSize = 492;

/// Maximum MT-32 patch size: 491 + 1 + 64*246 + 386 + 267.
const int kSciMt32MaxPatchSize = 16889;

/// Minimum size for a GM patch to be plausible (1153 table bytes + 2).
const int kSciMt32GmMinSize = 1155;

/// Offset of the GM trailing MIDI-size word (u16LE) in a GM patch.
const int kSciMt32GmSizeWordOffset = 1153;

/// Number of reverb configs (indices 0..10).
const int kSciMt32ReverbConfigCount = 11;

/// Bytes per reverb config.
const int kSciMt32ReverbConfigBytes = 3;

/// Raw sizes whose `MT32.DRV` carries embedded init data starting at 0x59
/// (XMAS88 & early KQ4).
const Set<int> kSciMt32DrvEarlySizes = {1747, 1759, 1773};

/// `MT32.DRV` size for the early LSL2 driver (data starts at 0x29).
const int kSciMt32DrvLsl2Size = 2771;

/// Data-start offset in early (1747/1759/1773) `MT32.DRV` files.
const int kSciMt32DrvEarlyDataStart = 0x59;

/// Data-start offset in the 2771-byte `MT32.DRV` file. Note that
/// 0x29 + 20 == 0x3D, the absolute offset the reference driver re-reads
/// the after-text from; parsing linearly from the data start yields the
/// same field (see [SciMt32Patch.parseDriverData]).
const int kSciMt32DrvLsl2DataStart = 0x29;

/// Number of driver-code bytes skipped in the 2771-byte variant between
/// the reverb-config table and patches 1-48.
const int kSciMt32DrvLsl2CodeSkip = 2235;

/// Size of the complete embedded reverb SysEx (F0..F7) in early drivers.
const int kSciMt32DrvEmbeddedSysExSize = 13;

/// Structural shape of a `patch.001` byte blob.
enum SciMt32PatchKind {
  /// A well-formed MT-32 patch.
  mt32,

  /// An MT-32-to-GM patch (unsupported in v1; detected, never mapped).
  gm,

  /// Neither shape matched, or both matched.
  unknown,
}

/// Where a parsed patch came from. Drives the initialization-sequence
/// ordering in `sci_mt32_sysex.dart`, so it is kept explicit rather than
/// encoding provenance as bool soup.
enum SciMt32PatchVariant {
  /// `patch.001`, either from a volume resource or a loose file.
  patchResource,

  /// `MT32.DRV` embedded data, 1747/1759/1773-byte files: LCD texts,
  /// volume, and one complete reverb SysEx; no patch/timbre sections.
  driverEarly,

  /// `MT32.DRV` embedded data, 2771-byte file (early LSL2): patch-like
  /// layout with patches 1-48 but no timbres or optional sections.
  driverLsl2Early,
}

/// Immutable parsed MT-32 patch.
///
/// Always retains the raw byte fields (unmodifiable [Uint8List] copies) so
/// the SysEx builder sends exactly what the source carried; the [String]
/// getters are lossy latin1 decodings for display only.
final class SciMt32Patch {
  /// Where this patch came from.
  final SciMt32PatchVariant variant;

  /// Before-SysEx LCD text: 20 raw bytes (patch offset 0, or the first
  /// 20 bytes after the data start in a driver).
  final Uint8List beforeTextBytes;

  /// After-SysEx LCD text: 20 raw bytes (patch offset 20 normally, or
  /// offset 0 when [SciMt32Patch.parse] is called with
  /// `lcdTextsSwapped: true` for KQ4/LSL2-era patches).
  final Uint8List afterTextBytes;

  /// Goodbye LCD text: 20 raw bytes (patch offset 40).
  final Uint8List goodbyeTextBytes;

  /// Raw master volume u16LE as stored (may exceed 100; [masterVolume]
  /// is the clamped value, and the builder additionally clamps).
  final int masterVolumeRaw;

  /// Default reverb index as a signed byte; -1 means none. For
  /// [SciMt32PatchVariant.driverEarly] there is no index and this is -1.
  final int defaultReverbIndex;

  /// Embedded reverb SysEx bytes, retained for completeness/debug; the
  /// init builder does not send this for patch resources. Length is 11
  /// for patch resources and driverLsl2Early, and the full 13 bytes
  /// (F0..F7) for driverEarly.
  final Uint8List embeddedReverbSysEx;

  /// 11 reverb configs x 3 bytes, untransposed (config[i][j] is byte j
  /// of config i). Empty when [hasReverb] is false.
  final List<List<int>> reverbConfigs;

  /// Whether a reverb config table is present (true for patch resources
  /// and driverLsl2Early, false for driverEarly).
  final bool hasReverb;

  /// Patches 1-48 part A: 256 bytes for address 0x050000, or null when
  /// the variant carries no patch memory (driverEarly).
  final Uint8List? patches1To48PartA;

  /// Patches 1-48 part B: 128 bytes for address 0x050200, or null when
  /// absent (see [patches1To48PartA]).
  final Uint8List? patches1To48PartB;

  /// Timbre records in source order, each 246 bytes. Empty when the
  /// variant carries no timbres.
  final List<Uint8List> timbres;

  /// Patches 49-96 part A (256 bytes for 0x050300), null when the
  /// 0xABCD section is absent. Independent of the rhythm section.
  final Uint8List? patches49To96PartA;

  /// Patches 49-96 part B (128 bytes for 0x050500), null when absent.
  final Uint8List? patches49To96PartB;

  /// Rhythm key map (256 bytes for 0x030110), null when the 0xDCBA
  /// section is absent. Independent of the patches 49-96 section.
  final Uint8List? rhythmKeyMap;

  /// Partial reserve (9 bytes for 0x100004), null when absent.
  final Uint8List? partialReserve;

  /// Effective size of the parsed blob (16889 for a Mac 16890-byte
  /// resource, after the trailing extra byte is discounted).
  final int effectiveSize;

  SciMt32Patch._({
    required this.variant,
    required this.beforeTextBytes,
    required this.afterTextBytes,
    required this.goodbyeTextBytes,
    required this.masterVolumeRaw,
    required this.defaultReverbIndex,
    required this.embeddedReverbSysEx,
    required this.reverbConfigs,
    required this.hasReverb,
    required this.patches1To48PartA,
    required this.patches1To48PartB,
    required this.timbres,
    required this.patches49To96PartA,
    required this.patches49To96PartB,
    required this.rhythmKeyMap,
    required this.partialReserve,
    required this.effectiveSize,
  });

  /// Before-SysEx LCD text decoded lossily as latin1 for display.
  String get beforeText => _decodeLatin1(beforeTextBytes);

  /// After-SysEx LCD text decoded lossily as latin1 for display.
  String get afterText => _decodeLatin1(afterTextBytes);

  /// Goodbye LCD text decoded lossily as latin1 for display.
  String get goodbyeText => _decodeLatin1(goodbyeTextBytes);

  /// Master volume clamped to 0..100. The stored [masterVolumeRaw] is
  /// preserved for debugging; the builder clamps again defensively.
  int get masterVolume => masterVolumeRaw > 100 ? 100 : masterVolumeRaw;

  /// Number of timbre records.
  int get timbreCount => timbres.length;

  /// Whether patches 49-96 are present.
  bool get hasPatches49To96 => patches49To96PartA != null;

  /// Whether the rhythm key map + partial reserve are present.
  bool get hasRhythmSection => rhythmKeyMap != null;

  /// Single-line summary for debug UI, in the style of
  /// [SciAdlibBank.debugSummary].
  String debugSummary() => 'SciMt32Patch(${variant.name}, '
      'size=$effectiveSize, timbres=$timbreCount, '
      'patches49To96=$hasPatches49To96, '
      'rhythm=${hasRhythmSection ? 1 : 0}, '
      'reverb=${hasReverb ? 1 : 0}, volume=$masterVolumeRaw)';

  /// Classifies [data] structurally, without throwing.
  ///
  /// Never by filename or game identity. The effective size discounts a
  /// trailing extra byte on 16890-byte (some Mac) resources. Exactly one
  /// shape must match; both or neither yields [SciMt32PatchKind.unknown].
  static SciMt32PatchKind classify(Uint8List data) {
    final effective = _effectiveSize(data.length);
    if (_isGmShape(data, effective)) {
      // GM wins structurally here; the both-match case is decided below
      // by checking whether the MT-32 walk also lands exactly on size.
      if (_isMt32Shape(data, effective)) {
        return SciMt32PatchKind.unknown;
      }
      return SciMt32PatchKind.gm;
    }
    if (_isMt32Shape(data, effective)) return SciMt32PatchKind.mt32;
    return SciMt32PatchKind.unknown;
  }

  /// Parses [data] as a `patch.001` resource.
  ///
  /// [lcdTextsSwapped] tells the parser that the first two 20-byte fields
  /// are stored swapped (offset 0 = before-SysEx text, offset 20 =
  /// after-SysEx text), as in KQ4/LSL2-era patches; the caller decides
  /// from game identity later. Default is the standard order (offset 0 =
  /// after, offset 20 = before).
  ///
  /// Throws a [FormatException] on GM shapes (message names the GM
  /// format as unsupported), on unknown/truncated data, on a timbre
  /// count above 64, on a truncated section flag, and on an unknown
  /// section flag where a flag is expected.
  factory SciMt32Patch.parse(Uint8List data, {bool lcdTextsSwapped = false}) {
    final kind = classify(data);
    if (kind == SciMt32PatchKind.gm) {
      throw FormatException(
        'Unsupported MT-32 patch shape: MT32-to-GM patch '
        '(GM patch unsupported, ${data.length} bytes)',
      );
    }
    if (kind != SciMt32PatchKind.mt32) {
      // Name the precise problem when the data is recognizable enough
      // to diagnose: a timbre count above the maximum, a truncated
      // section flag, or an unknown section flag.
      if (data.length > kSciMt32TimbreCountOffset &&
          data[kSciMt32TimbreCountOffset] > kSciMt32MaxTimbres) {
        throw FormatException(
          'MT-32 patch timbre count '
          '${data[kSciMt32TimbreCountOffset]} exceeds maximum '
          '$kSciMt32MaxTimbres',
        );
      }
      final diag = _walkDiagnostic(data, _effectiveSize(data.length));
      if (diag != null) throw FormatException(diag);
      throw FormatException(
        'Unrecognized MT-32 patch shape: ${data.length} bytes matches '
        'neither the MT-32 nor the MT32-to-GM layout',
      );
    }

    final timbreCount = data[kSciMt32TimbreCountOffset];
    if (timbreCount > kSciMt32MaxTimbres) {
      throw FormatException(
        'MT-32 patch timbre count $timbreCount exceeds maximum '
        '$kSciMt32MaxTimbres',
      );
    }
    // classify() already proved size == pos for this walk, so the section
    // reads below are in bounds; the explicit checks keep this total
    // even if classification ever changes.
    final limit = _effectiveSize(data.length);
    var pos = kSciMt32HeaderSize + kSciMt32TimbreRecordSize * timbreCount;
    Uint8List? patches49A;
    Uint8List? patches49B;
    Uint8List? rhythmMap;
    Uint8List? partialReserve;
    if (_hasFlag(data, pos, kSciMt32PatchesFlag, limit)) {
      // Full 386 bytes: 2 flag + 256 + 128.
      patches49A = _slice(data, pos + 2, 256, 'patches 49-96 part A');
      patches49B = _slice(data, pos + 2 + 256, 128, 'patches 49-96 part B');
      pos += kSciMt32PatchesSectionSize;
    }
    if (_hasFlag(data, pos, kSciMt32RhythmFlag, limit)) {
      // Full 267 bytes: 2 flag + 256 + 9.
      rhythmMap = _slice(data, pos + 2, 256, 'rhythm key map');
      partialReserve =
          _slice(data, pos + 2 + 256, 9, 'partial reserve');
      pos += kSciMt32RhythmSectionSize;
    }

    final firstText = _slice(data, 0, kSciMt32LcdSize, 'before-text field');
    final secondText = _slice(data, 20, kSciMt32LcdSize, 'after-text field');
    return SciMt32Patch._(
      variant: SciMt32PatchVariant.patchResource,
      beforeTextBytes: lcdTextsSwapped ? firstText : secondText,
      afterTextBytes: lcdTextsSwapped ? secondText : firstText,
      goodbyeTextBytes: _slice(data, 40, kSciMt32LcdSize, 'goodbye text'),
      masterVolumeRaw: _u16Le(data, kSciMt32VolumeOffset),
      defaultReverbIndex: _s8(data, kSciMt32ReverbIndexOffset),
      embeddedReverbSysEx: _slice(
        data,
        kSciMt32EmbeddedReverbSysExOffset,
        11,
        'embedded reverb SysEx',
      ),
      reverbConfigs: _untranspose(data, kSciMt32ReverbConfigOffset),
      hasReverb: true,
      patches1To48PartA: _slice(
        data,
        kSciMt32Patches1To48Offset,
        256,
        'patches 1-48 part A',
      ),
      patches1To48PartB: _slice(
        data,
        kSciMt32Patches1To48Offset + 256,
        128,
        'patches 1-48 part B',
      ),
      timbres: List<Uint8List>.unmodifiable([
        for (var i = 0; i < timbreCount; i++)
          _slice(
            data,
            kSciMt32HeaderSize + kSciMt32TimbreRecordSize * i,
            kSciMt32TimbreRecordSize,
            'timbre $i',
          ),
      ]),
      patches49To96PartA: patches49A,
      patches49To96PartB: patches49B,
      rhythmKeyMap: rhythmMap,
      partialReserve: partialReserve,
      effectiveSize: _effectiveSize(data.length),
    );
  }

  /// Parses `MT32.DRV`-embedded init data (early games without usable
  /// `patch.001`).
  ///
  /// Only the known driver sizes are accepted: 1747/1759/1773 (data at
  /// 0x59) and 2771 (data at 0x29); any other size throws a
  /// [FormatException] naming the size. When the u16LE at the data
  /// start is 0, those 2 bytes are skipped (some drivers carry 2 extra
  /// zero bytes). For the 2771 variant the after-text is parsed
  /// linearly at (start + 20), which equals the absolute offset 0x3D
  /// (0x29 + 20 == 0x3D) that the reference driver re-reads it from.
  factory SciMt32Patch.parseDriverData(Uint8List drvBytes) {
    final size = drvBytes.length;
    final int start;
    if (kSciMt32DrvEarlySizes.contains(size)) {
      start = kSciMt32DrvEarlyDataStart;
    } else if (size == kSciMt32DrvLsl2Size) {
      start = kSciMt32DrvLsl2DataStart;
    } else {
      throw FormatException(
        'Unknown MT32.DRV size ($size bytes, expected one of '
        '{1747, 1759, 1773, 2771})',
      );
    }
    // Bounds: never throw RangeError on adversarial lengths.
    if (start + 2 > size) {
      throw FormatException(
        'MT32.DRV data start +2 exceeds file size ($size bytes)',
      );
    }
    var pos = start + (_u16Le(drvBytes, start) == 0 ? 2 : 0);
    final isLsl2 = size == kSciMt32DrvLsl2Size;

    Uint8List slice(int offset, int length, String what) {
      if (offset < 0 || offset + length > size) {
        throw FormatException(
          'MT32.DRV truncated while reading $what '
          '(need ${offset + length}, have $size bytes)',
        );
      }
      return Uint8List.fromList(
        Uint8List.sublistView(drvBytes, offset, offset + length),
      );
    }

    final before = slice(pos, 20, 'before-text');
    pos += 20;
    final after = slice(pos, 20, 'after-text');
    pos += 20;
    final goodbye = slice(pos, 20, 'goodbye message');
    pos += 20;
    if (pos + 2 > size) {
      throw FormatException(
        'MT32.DRV truncated while reading master volume '
        '(need ${pos + 2}, have $size bytes)',
      );
    }
    final volume = _u16Le(drvBytes, pos);
    pos += 2;

    if (isLsl2) {
      if (pos + 1 > size) {
        throw FormatException(
          'MT32.DRV (2771) truncated while reading default reverb index',
        );
      }
      final reverbIndex = _s8(drvBytes, pos);
      pos += 1;
      final embedded = slice(pos, 11, 'embedded reverb SysEx');
      pos += 11;
      if (pos + 33 > size) {
        throw FormatException(
          'MT32.DRV (2771) truncated while reading reverb configs '
          '(need ${pos + 33}, have $size bytes)',
        );
      }
      final configs = _untranspose(drvBytes, pos);
      pos += 33 + kSciMt32DrvLsl2CodeSkip;
      final patchesA = slice(pos, 256, 'patches 1-48 part A');
      final patchesB = slice(pos + 256, 128, 'patches 1-48 part B');
      return SciMt32Patch._(
        variant: SciMt32PatchVariant.driverLsl2Early,
        beforeTextBytes: before,
        afterTextBytes: after,
        goodbyeTextBytes: goodbye,
        masterVolumeRaw: volume,
        defaultReverbIndex: reverbIndex,
        embeddedReverbSysEx: embedded,
        reverbConfigs: configs,
        hasReverb: true,
        patches1To48PartA: patchesA,
        patches1To48PartB: patchesB,
        timbres: const [],
        patches49To96PartA: null,
        patches49To96PartB: null,
        rhythmKeyMap: null,
        partialReserve: null,
        effectiveSize: size,
      );
    }

    final sysEx = slice(pos, kSciMt32DrvEmbeddedSysExSize,
        'embedded reverb SysEx');
    if (sysEx[0] != 0xF0 || sysEx[12] != 0xF7) {
      throw FormatException(
        'MT32.DRV embedded reverb SysEx framing invalid '
        '(first byte 0x${sysEx[0].toRadixString(16)}, '
        'last byte 0x${sysEx[12].toRadixString(16)}, expected F0..F7 over '
        '13 bytes)',
      );
    }
    return SciMt32Patch._(
      variant: SciMt32PatchVariant.driverEarly,
      beforeTextBytes: before,
      afterTextBytes: after,
      goodbyeTextBytes: goodbye,
      masterVolumeRaw: volume,
      defaultReverbIndex: -1,
      embeddedReverbSysEx: sysEx,
      reverbConfigs: const [],
      hasReverb: false,
      patches1To48PartA: null,
      patches1To48PartB: null,
      timbres: const [],
      patches49To96PartA: null,
      patches49To96PartB: null,
      rhythmKeyMap: null,
      partialReserve: null,
      effectiveSize: size,
    );
  }

  static String _decodeLatin1(Uint8List bytes) =>
      String.fromCharCodes(bytes);

  /// Discounts the trailing extra byte on some Mac releases.
  static int _effectiveSize(int rawSize) => rawSize == 16890 ? 16889 : rawSize;

  static bool _isGmShape(Uint8List data, int effective) {
    if (effective < kSciMt32GmMinSize) return false;
    if (effective > kSciMt32MaxPatchSize) return true;
    if (effective >= kSciMt32GmMinSize &&
        _u16Le(data, kSciMt32GmSizeWordOffset) + kSciMt32GmMinSize ==
            effective) {
      return true;
    }
    return false;
  }

  static bool _isMt32Shape(Uint8List data, int effective) {
    if (effective < kSciMt32HeaderSize) return false;
    final timbreCount = data[kSciMt32TimbreCountOffset];
    var pos = kSciMt32HeaderSize + kSciMt32TimbreRecordSize * timbreCount;
    if (effective >= pos + kSciMt32PatchesSectionSize &&
        _u16Be(data, pos) == kSciMt32PatchesFlag) {
      pos += kSciMt32PatchesSectionSize;
    }
    if (effective >= pos + kSciMt32RhythmSectionSize &&
        _u16Be(data, pos) == kSciMt32RhythmFlag) {
      pos += kSciMt32RhythmSectionSize;
    }
    return effective == pos;
  }

  /// Returns a precise diagnostic for data that [classify] calls
  /// [SciMt32PatchKind.unknown], or null when no sharper message than the
  /// generic one applies (e.g. data too short to even read a flag).
  static String? _walkDiagnostic(Uint8List data, int effective) {
    if (effective < kSciMt32HeaderSize) return null;
    final timbreCount = data[kSciMt32TimbreCountOffset];
    if (timbreCount > kSciMt32MaxTimbres) return null; // handled above
    var pos = kSciMt32HeaderSize + kSciMt32TimbreRecordSize * timbreCount;
    if (pos > effective) {
      return 'MT-32 patch truncated: timbre data ends at byte $pos but '
          'size is $effective';
    }
    // Walk the two optional sections, naming truncation precisely.
    if (pos < effective) {
      if (effective - pos < 2) {
        return 'MT-32 patch truncated: ${effective - pos} trailing '
            'byte(s) after timbres cannot hold a section flag';
      }
      final flag = _u16Be(data, pos);
      if (flag == kSciMt32PatchesFlag) {
        if (effective < pos + kSciMt32PatchesSectionSize) {
          return 'MT-32 patch truncated: 0xABCD patches 49-96 flag at '
              'byte $pos needs ${pos + kSciMt32PatchesSectionSize} bytes '
              'but size is $effective';
        }
        pos += kSciMt32PatchesSectionSize;
        if (pos < effective) {
          if (effective - pos < 2) {
            return 'MT-32 patch truncated: ${effective - pos} trailing '
                'byte(s) after patches 49-96 cannot hold a section flag';
          }
          final rhythmFlag = _u16Be(data, pos);
          if (rhythmFlag == kSciMt32RhythmFlag) {
            if (effective < pos + kSciMt32RhythmSectionSize) {
              return 'MT-32 patch truncated: 0xDCBA rhythm flag at byte '
                  '$pos needs ${pos + kSciMt32RhythmSectionSize} bytes '
                  'but size is $effective';
            }
            return null; // unreachable: walk would have matched
          }
          return 'MT-32 patch unknown section flag 0x'
              '${rhythmFlag.toRadixString(16).padLeft(4, '0')} at byte '
              '$pos (expected 0xdcba)';
        }
        return null; // unreachable: walk would have matched
      }
      if (flag == kSciMt32RhythmFlag) {
        if (effective < pos + kSciMt32RhythmSectionSize) {
          return 'MT-32 patch truncated: 0xDCBA rhythm flag at byte $pos '
              'needs ${pos + kSciMt32RhythmSectionSize} bytes but size '
              'is $effective';
        }
        return null; // unreachable: walk would have matched
      }
      return 'MT-32 patch unknown section flag 0x'
          '${flag.toRadixString(16).padLeft(4, '0')} at byte $pos '
          '(expected 0xabcd or 0xdcba)';
    }
    return null;
  }

  /// Untransposes the 11x3 reverb table at [offset]: stored as
  /// (for j in 0..2, for i in 0..10: config[i][j] = next byte).
  static List<List<int>> _untranspose(Uint8List data, int offset) {
    return List<List<int>>.unmodifiable([
      for (var i = 0; i < kSciMt32ReverbConfigCount; i++)
        List<int>.unmodifiable([
          data[offset + i],
          data[offset + kSciMt32ReverbConfigCount + i],
          data[offset + 2 * kSciMt32ReverbConfigCount + i],
        ]),
    ]);
  }

  static bool _hasFlag(Uint8List data, int pos, int flag, int limit) =>
      pos + 2 <= limit && _u16Be(data, pos) == flag;

  static Uint8List _slice(Uint8List data, int offset, int length, String what) {
    if (offset < 0 || offset + length > data.length) {
      throw FormatException(
        'MT-32 patch truncated while reading $what '
        '(need ${offset + length}, have ${data.length} bytes)',
      );
    }
    return Uint8List.fromList(
      Uint8List.sublistView(data, offset, offset + length),
    );
  }

  static int _u16Le(Uint8List data, int offset) =>
      data[offset] | (data[offset + 1] << 8);

  static int _u16Be(Uint8List data, int offset) =>
      (data[offset] << 8) | data[offset + 1];

  static int _s8(Uint8List data, int offset) {
    final b = data[offset] & 0xFF;
    return b >= 128 ? b - 256 : b;
  }
}

/// Loads the MT-32 patch for volume [vol]: the `patch.001` resource
/// first (structurally classified, with the KQ4/LSL2/early-SCI0
/// `lcdTextsSwapped` heuristic), else a loose `MT32.DRV` file found
/// by case-insensitive scan of the game directory.
///
/// Returns the parsed patch (with a null reason) on success, or a
/// null patch with a human-readable reason. This mirrors the
/// kernel's historical `_loadMt32Patch`/`_findMt32Drv` exactly,
/// including the reason strings; failures never throw.
({SciMt32Patch? patch, String? reason}) sciLoadMt32Patch(SciVolumeManager vol) {
  final entry = vol.resourceMap.find(SciResourceType.patch, 1);
  if (entry != null) {
    final Uint8List bytes;
    try {
      bytes = vol.getResource(SciResourceType.patch, 1);
    } catch (e) {
      return (patch: null, reason: 'patch.001 could not be read: $e');
    }
    final kind = SciMt32Patch.classify(bytes);
    if (kind == SciMt32PatchKind.gm) {
      return (
        patch: null,
        reason: 'patch.001 is an MT-32-to-GM patch (unsupported)'
      );
    }
    if (kind == SciMt32PatchKind.unknown) {
      return (
        patch: null,
        reason: 'patch.001 has unrecognized MT-32 format'
      );
    }
    final base = vol.gameDirectory.split('/').last.toLowerCase();
    final swapped = base.contains('kings-quest-4') ||
        base.contains('lsl-2') ||
        vol.isEarlySci0;
    try {
      return (
        patch: SciMt32Patch.parse(bytes, lcdTextsSwapped: swapped),
        reason: null
      );
    } on FormatException catch (e) {
      return (patch: null, reason: 'patch.001 could not be parsed: ${e.message}');
    }
  }
  // No patch.001 resource: try a loose MT32.DRV in the game
  // directory (case-insensitive scan).
  final drv = _findMt32Drv(vol.gameDirectory);
  if (drv != null) {
    try {
      final bytes = drv.readAsBytesSync();
      return (patch: SciMt32Patch.parseDriverData(bytes), reason: null);
    } on FormatException catch (e) {
      return (patch: null, reason: 'MT32.DRV could not be parsed: ${e.message}');
    } catch (e) {
      return (patch: null, reason: 'MT32.DRV could not be read: $e');
    }
  }
  return (
    patch: null,
    reason: 'No MT-32 patch (patch.001 / MT32.DRV) in game data'
  );
}

/// Loose MT32.DRV lookup: case-insensitive scan of [gameDirectory].
File? _findMt32Drv(String gameDirectory) {
  if (gameDirectory.isEmpty) return null;
  final dir = Directory(gameDirectory);
  if (!dir.existsSync()) return null;
  try {
    for (final entity in dir.listSync()) {
      if (entity is! File) continue;
      if (entity.path.split('/').last.toLowerCase() == 'mt32.drv') {
        return entity;
      }
    }
  } catch (_) {
    return null;
  }
  return null;
}
