// MT-32 Roland SysEx builder (Stage M0).
//
// Turns a parsed [SciMt32Patch] into the Roland DT1 messages a MIDI driver
// sends during initialization. Pure data building: no synthesis, no
// inter-message delays (delay policy lives in the backend, per the plan),
// and no knowledge of the source bytes beyond the parsed model.
//
// Every addressed message carries the Roland header (F0 41 10 16 12),
// a 3-byte address packed from the 24-bit value, the data, and a checksum
// `(-(address bytes + data bytes)) & 0x7F`, followed by F7.

import 'dart:typed_data';

import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';

/// Address of the LCD display (20 bytes).
const int kSciMt32AddrLcd = 0x200000;

/// Address of the master volume (1 byte).
const int kSciMt32AddrMasterVolume = 0x100016;

/// Address of patches 1-48 part A (256 bytes).
const int kSciMt32AddrPatches1To48A = 0x050000;

/// Address of patches 1-48 part B (128 bytes).
const int kSciMt32AddrPatches1To48B = 0x050200;

/// Address of patches 49-96 part A (256 bytes).
const int kSciMt32AddrPatches49To96A = 0x050300;

/// Address of patches 49-96 part B (128 bytes).
const int kSciMt32AddrPatches49To96B = 0x050500;

/// Address of the rhythm key map (256 bytes).
const int kSciMt32AddrRhythmKeyMap = 0x030110;

/// Address of the partial reserve (9 bytes).
const int kSciMt32AddrPartialReserve = 0x100004;

/// Address of the reverb parameters (3 bytes).
const int kSciMt32AddrReverb = 0x100001;

/// Address of the reset (2 bytes).
const int kSciMt32AddrReset = 0x7F0000;

/// Address of the trailing mystery write (6 bytes of 0x16).
const int kSciMt32AddrMystery = 0x52000A;

/// Base address for timbre records; timbre i goes to base + (i << 9).
const int kSciMt32AddrTimbreBase = 0x080000;

/// One Roland DT1 SysEx message: addressed (addressed [address] + [data])
/// or raw (a complete F0..F7 buffer carried verbatim).
final class SciMt32SysExMessage {
  /// 24-bit target address, or null for a raw message (in which case
  /// [data] is the complete F0..F7 buffer).
  final int? address;

  /// Addressed-message payload, or the full raw SysEx buffer when
  /// [address] is null. Unmodifiable.
  final Uint8List data;

  /// An addressed message: [address] is the 24-bit value (packed
  /// MSB-first into 3 bytes by [toBytes]), [data] the payload bytes.
  SciMt32SysExMessage(this.address, Uint8List data)
      : data = Uint8List.fromList(data);

  /// A raw message: [fullBytes] is returned by [toBytes] unchanged
  /// (typically a complete embedded SysEx from an early driver).
  SciMt32SysExMessage.raw(Uint8List fullBytes)
      : address = null,
        data = Uint8List.fromList(fullBytes);

  /// Whether this message is a raw F0..F7 buffer carried verbatim.
  bool get isRaw => address == null;

  /// The complete SysEx byte sequence: `F0 41 10 16 12 a1 a2 a3
  /// data... checksum F7`. The checksum is
  /// `(-(a1 + a2 + a3 + sum(data))) & 0x7F`.
  Uint8List toBytes() {
    if (address == null) return Uint8List.fromList(data);
    final addr = address!;
    final a1 = (addr >> 16) & 0xFF;
    final a2 = (addr >> 8) & 0xFF;
    final a3 = addr & 0xFF;
    var sum = a1 + a2 + a3;
    for (final b in data) {
      sum += b;
    }
    final checksum = (-sum) & 0x7F;
    return Uint8List.fromList([
      0xF0, 0x41, 0x10, 0x16, 0x12, a1, a2, a3, ...data, checksum, 0xF7,
    ]);
  }
}

/// LCD message carrying exactly 20 bytes to [kSciMt32AddrLcd].
///
/// Used for the before/after texts and for the goodbye text. Throws
/// [ArgumentError] when [text] is not 20 bytes.
SciMt32SysExMessage sciMt32LcdMessage(Uint8List text) {
  if (text.length != kSciMt32LcdSize) {
    throw ArgumentError.value(
      text.length,
      'text',
      'LCD message needs exactly $kSciMt32LcdSize bytes',
    );
  }
  return SciMt32SysExMessage(kSciMt32AddrLcd, text);
}

/// Master-volume message (1 byte at [kSciMt32AddrMasterVolume]).
///
/// [volume0to100] is clamped to 0..100.
SciMt32SysExMessage sciMt32MasterVolumeMessage(int volume0to100) {
  final v = volume0to100 < 0
      ? 0
      : volume0to100 > 100
          ? 100
          : volume0to100;
  return SciMt32SysExMessage(kSciMt32AddrMasterVolume, Uint8List.fromList([v]));
}

/// MT-32 reset message: 0x7F0000 with data [0x01, 0x00].
SciMt32SysExMessage sciMt32ResetMessage() =>
    SciMt32SysExMessage(kSciMt32AddrReset, Uint8List.fromList([0x01, 0x00]));

/// Reverb message (3 config bytes at [kSciMt32AddrReverb]) for config
/// [index] (0..10).
///
/// Returns null when the patch carries no reverb table
/// ([SciMt32Patch.hasReverb] is false, e.g. early-driver patches), so
/// callers can skip re-sending without level checks. Throws
/// [ArgumentError] when the patch has a table and [index] is outside
/// 0..10. Note -1 (the "no reverb" default) is therefore not sendable;
/// callers check `defaultReverbIndex >= 0` before calling.
SciMt32SysExMessage? sciMt32ReverbMessage(SciMt32Patch patch, int index) {
  if (!patch.hasReverb) return null;
  if (index < 0 || index >= kSciMt32ReverbConfigCount) {
    throw ArgumentError.value(
      index,
      'index',
      'reverb config index must be in 0..${kSciMt32ReverbConfigCount - 1}',
    );
  }
  return SciMt32SysExMessage(
    kSciMt32AddrReverb,
    Uint8List.fromList(patch.reverbConfigs[index]),
  );
}

/// The full initialization sequence for [patch], in reference send order.
///
/// - [SciMt32PatchVariant.patchResource]: before-text, volume (clamped to
///   100), patches 1-48, timbres in order, patches 49-96 when present,
///   rhythm key map + partial reserve when present, after-text, and the
///   trailing mystery write (six 0x16 bytes). The mystery write is
///   always included: the reference skips it only for D-110 mode, which
///   this project does not support.
/// - [SciMt32PatchVariant.driverEarly]: before-text, after-text (these
///   drivers send both up front), volume, then the embedded reverb SysEx
///   verbatim. No patch/timbre sections, no mystery write.
/// - [SciMt32PatchVariant.driverLsl2Early]: before-text, volume,
///   patches 1-48, after-text. No mystery write.
List<SciMt32SysExMessage> sciMt32InitSequence(SciMt32Patch patch) {
  switch (patch.variant) {
    case SciMt32PatchVariant.patchResource:
      return [
        sciMt32LcdMessage(patch.beforeTextBytes),
        sciMt32MasterVolumeMessage(patch.masterVolumeRaw),
        SciMt32SysExMessage(kSciMt32AddrPatches1To48A, patch.patches1To48PartA!),
        SciMt32SysExMessage(kSciMt32AddrPatches1To48B, patch.patches1To48PartB!),
        for (var i = 0; i < patch.timbres.length; i++)
          SciMt32SysExMessage(kSciMt32AddrTimbreBase + (i << 9), patch.timbres[i]),
        if (patch.hasPatches49To96) ...[
          SciMt32SysExMessage(kSciMt32AddrPatches49To96A, patch.patches49To96PartA!),
          SciMt32SysExMessage(kSciMt32AddrPatches49To96B, patch.patches49To96PartB!),
        ],
        if (patch.hasRhythmSection) ...[
          SciMt32SysExMessage(kSciMt32AddrRhythmKeyMap, patch.rhythmKeyMap!),
          SciMt32SysExMessage(kSciMt32AddrPartialReserve, patch.partialReserve!),
        ],
        sciMt32LcdMessage(patch.afterTextBytes),
        SciMt32SysExMessage(
          kSciMt32AddrMystery,
          Uint8List.fromList([0x16, 0x16, 0x16, 0x16, 0x16, 0x16]),
        ),
      ];
    case SciMt32PatchVariant.driverEarly:
      return [
        sciMt32LcdMessage(patch.beforeTextBytes),
        sciMt32LcdMessage(patch.afterTextBytes),
        sciMt32MasterVolumeMessage(patch.masterVolumeRaw),
        SciMt32SysExMessage.raw(patch.embeddedReverbSysEx),
      ];
    case SciMt32PatchVariant.driverLsl2Early:
      return [
        sciMt32LcdMessage(patch.beforeTextBytes),
        sciMt32MasterVolumeMessage(patch.masterVolumeRaw),
        SciMt32SysExMessage(kSciMt32AddrPatches1To48A, patch.patches1To48PartA!),
        SciMt32SysExMessage(kSciMt32AddrPatches1To48B, patch.patches1To48PartB!),
        sciMt32LcdMessage(patch.afterTextBytes),
      ];
  }
}

/// Concatenates [messages] into one byte buffer: what the FFI layer
/// (Stage M2) feeds to `playSysex`.
Uint8List sciMt32FlattenMessages(List<SciMt32SysExMessage> messages) {
  final out = BytesBuilder(copy: false);
  for (final m in messages) {
    out.add(m.toBytes());
  }
  return out.takeBytes();
}
