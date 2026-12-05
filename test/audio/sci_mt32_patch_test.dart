// Stage M0: SCI MT-32 patch parser + SysEx builder tests.
//
// All fixtures are synthetic (no Sierra bytes asserted). Corpus gates only
// assert counts/sizes/classification, never game byte content.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_sysex.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';

import '../support/reference_games.dart';

/// Fills [buf] at [offset] with [length] copies of [value].
void _fill(Uint8List buf, int offset, int length, int value) {
  for (var i = 0; i < length; i++) {
    buf[offset + i] = value & 0xFF;
  }
}

/// Writes a 20-byte LCD text field filled with one char code.
void _text(Uint8List buf, int offset, int code) {
  _fill(buf, offset, kSciMt32LcdSize, code);
}

/// Builds a synthetic MT-32 patch with distinct marker bytes per section.
///
/// Reverb config[i][j] is (i*20 + j) & 0xFF, stored transposed; patch /
/// timbre / section bytes carry per-position markers so field extraction
/// is checked byte-exactly, not just by length.
Uint8List _buildPatch({
  int timbres = 2,
  bool patches49 = true,
  bool rhythm = true,
  int volumeRaw = 42,
  int reverbIndex = 3,
}) {
  final size = kSciMt32HeaderSize +
      kSciMt32TimbreRecordSize * timbres +
      (patches49 ? kSciMt32PatchesSectionSize : 0) +
      (rhythm ? kSciMt32RhythmSectionSize : 0);
  final buf = Uint8List(size);
  _text(buf, 0, 0x41); // field 0: 'A' x 20 (after-text, standard order)
  _text(buf, 20, 0x42); // field 1: 'B' x 20 (before-text)
  _text(buf, 40, 0x43); // goodbye: 'C' x 20
  buf[60] = volumeRaw & 0xFF;
  buf[61] = (volumeRaw >> 8) & 0xFF;
  buf[62] = reverbIndex & 0xFF;
  _fill(buf, 63, 11, 0xE0); // embedded reverb SysEx marker bytes
  // Reverb configs, transposed: config[i][j] = (i*20 + j) & 0xFF.
  for (var j = 0; j < 3; j++) {
    for (var i = 0; i < 11; i++) {
      buf[74 + j * 11 + i] = (i * 20 + j) & 0xFF;
    }
  }
  for (var k = 0; k < 256; k++) {
    buf[107 + k] = k & 0xFF;
  }
  for (var k = 0; k < 128; k++) {
    buf[107 + 256 + k] = (0x80 + k) & 0xFF;
  }
  buf[491] = timbres & 0xFF;
  for (var t = 0; t < timbres; t++) {
    for (var k = 0; k < kSciMt32TimbreRecordSize; k++) {
      buf[492 + 246 * t + k] = (t * 7 + k) & 0xFF;
    }
  }
  var pos = 492 + 246 * timbres;
  if (patches49) {
    buf[pos] = 0xAB;
    buf[pos + 1] = 0xCD;
    for (var k = 0; k < 256; k++) {
      buf[pos + 2 + k] = (0x30 + (k & 0x3F)) & 0xFF;
    }
    for (var k = 0; k < 128; k++) {
      buf[pos + 2 + 256 + k] = (0x70 + (k & 0x3F)) & 0xFF;
    }
    pos += kSciMt32PatchesSectionSize;
  }
  if (rhythm) {
    buf[pos] = 0xDC;
    buf[pos + 1] = 0xBA;
    for (var k = 0; k < 256; k++) {
      buf[pos + 2 + k] = (0x50 + (k & 0x3F)) & 0xFF;
    }
    _fill(buf, pos + 2 + 256, 9, 0x99);
    pos += kSciMt32RhythmSectionSize;
  }
  assert(pos == size);
  return buf;
}

/// Verifies one message's serialized bytes: F0..F7 framing always, the
/// Roland header + checksum for addressed messages.
void _verifyMessage(SciMt32SysExMessage msg) {
  final bytes = msg.toBytes();
  expect(bytes.first, 0xF0);
  expect(bytes.last, 0xF7);
  if (msg.isRaw) return;
  expect(bytes.sublist(1, 5), [0x41, 0x10, 0x16, 0x12]);
  var sum = 0;
  for (var i = 5; i < bytes.length - 2; i++) {
    sum += bytes[i];
  }
  expect((sum + bytes[bytes.length - 2]) % 128, 0);
}

void main() {
  group('Classification', () {
    test('minimum 492-byte patch (0 timbres) classifies mt32', () {
      final bytes = _buildPatch(timbres: 0, patches49: false, rhythm: false);
      expect(bytes.length, 492);
      expect(SciMt32Patch.classify(bytes), SciMt32PatchKind.mt32);
    });

    test('GM shape via trailing size word', () {
      final buf = Uint8List(1155 + 10);
      buf[1153] = 10;
      buf[1154] = 0;
      expect(SciMt32Patch.classify(buf), SciMt32PatchKind.gm);
      expect(
        () => SciMt32Patch.parse(buf),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('GM patch unsupported'),
        )),
      );
    });

    test('oversize (> 16889) classifies gm', () {
      final buf = Uint8List(17000);
      expect(SciMt32Patch.classify(buf), SciMt32PatchKind.gm);
      expect(
        () => SciMt32Patch.parse(buf),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('GM patch unsupported'),
        )),
      );
    });

    test('Mac 16890-byte resource adjusts to 16889 and parses', () {
      // Max size: 491 + 1 + 64*246 + 386 + 267 = 16889.
      final full = _buildPatch(timbres: 64, patches49: true, rhythm: true);
      expect(full.length, 16889);
      final mac = Uint8List.fromList([...full, 0xEE]);
      expect(mac.length, 16890);
      expect(SciMt32Patch.classify(mac), SciMt32PatchKind.mt32);
      final patch = SciMt32Patch.parse(mac);
      expect(patch.effectiveSize, 16889);
      expect(patch.timbreCount, 64);
    });

    test('garbage classifies unknown and parse throws', () {
      final buf = Uint8List(100);
      expect(SciMt32Patch.classify(buf), SciMt32PatchKind.unknown);
      expect(() => SciMt32Patch.parse(buf), throwsA(isA<FormatException>()));
    });

    test('both shapes matching classifies unknown', () {
      // MT-32 walk: timbres=3 -> pos=1230. GM: u16LE@1153=75, 75+1155=1230.
      final buf = Uint8List(1230);
      buf[491] = 3;
      buf[1153] = 75;
      buf[1154] = 0;
      expect(SciMt32Patch.classify(buf), SciMt32PatchKind.unknown);
      expect(() => SciMt32Patch.parse(buf), throwsA(isA<FormatException>()));
    });
  });

  group('Patch parse', () {
    test('round-trip of every section incl. transposed reverb configs', () {
      final bytes = _buildPatch();
      final patch = SciMt32Patch.parse(bytes);
      expect(patch.variant, SciMt32PatchVariant.patchResource);
      expect(patch.beforeTextBytes, List.filled(20, 0x42));
      expect(patch.afterTextBytes, List.filled(20, 0x41));
      expect(patch.goodbyeTextBytes, List.filled(20, 0x43));
      expect(patch.beforeText, 'B' * 20);
      expect(patch.afterText, 'A' * 20);
      expect(patch.goodbyeText, 'C' * 20);
      expect(patch.masterVolumeRaw, 42);
      expect(patch.masterVolume, 42);
      expect(patch.defaultReverbIndex, 3);
      expect(patch.hasReverb, isTrue);
      expect(patch.embeddedReverbSysEx, List.filled(11, 0xE0));
      expect(patch.reverbConfigs.length, 11);
      for (var i = 0; i < 11; i++) {
        expect(patch.reverbConfigs[i], [(i * 20) & 0xFF, (i * 20 + 1) & 0xFF, (i * 20 + 2) & 0xFF]);
      }
      expect(patch.patches1To48PartA!.length, 256);
      expect(patch.patches1To48PartB!.length, 128);
      expect(patch.patches1To48PartA![0], 0);
      expect(patch.patches1To48PartA![255], 255);
      expect(patch.patches1To48PartB![0], 0x80);
      expect(patch.timbreCount, 2);
      expect(patch.timbres[1].length, 246);
      expect(patch.timbres[1][0], 7);
      expect(patch.patches49To96PartA!.length, 256);
      expect(patch.patches49To96PartB!.length, 128);
      expect(patch.rhythmKeyMap!.length, 256);
      expect(patch.partialReserve!.length, 9);
      expect(patch.hasPatches49To96, isTrue);
      expect(patch.hasRhythmSection, isTrue);
      expect(patch.debugSummary(), contains('patchResource'));
    });

    test('signed reverb index -1 kept raw', () {
      final bytes = _buildPatch(reverbIndex: -1 & 0xFF);
      expect(SciMt32Patch.parse(bytes).defaultReverbIndex, -1);
    });

    test('LCD texts swapped for KQ4/LSL2-era patches', () {
      final bytes = _buildPatch();
      final swapped = SciMt32Patch.parse(bytes, lcdTextsSwapped: true);
      expect(swapped.beforeText, 'A' * 20);
      expect(swapped.afterText, 'B' * 20);
    });

    test('optional sections independently present', () {
      final only49 = SciMt32Patch.parse(_buildPatch(patches49: true, rhythm: false));
      expect(only49.hasPatches49To96, isTrue);
      expect(only49.hasRhythmSection, isFalse);
      final onlyRhythm = SciMt32Patch.parse(_buildPatch(patches49: false, rhythm: true));
      expect(onlyRhythm.hasPatches49To96, isFalse);
      expect(onlyRhythm.hasRhythmSection, isTrue);
      final neither = SciMt32Patch.parse(_buildPatch(patches49: false, rhythm: false));
      expect(neither.hasPatches49To96, isFalse);
      expect(neither.hasRhythmSection, isFalse);
    });

    test('truncated section flag throws with precise message', () {
      final buf = _buildPatch(timbres: 1, patches49: false, rhythm: false);
      final cut = Uint8List.fromList([...buf, 0xAB, 0xCD]);
      // A flag alone with no section is truncated data -> unknown shape,
      // and the diagnostic must name truncation, not just "unknown".
      expect(SciMt32Patch.classify(cut), SciMt32PatchKind.unknown);
      expect(
        () => SciMt32Patch.parse(cut),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('truncated'),
        )),
      );
    });

    test('truncated 0xABCD section throws truncated', () {
      final parts = _buildPatch(timbres: 0, patches49: true, rhythm: false);
      // Keep 492 header + flag + only 100 of the 384 section bytes.
      final cut = Uint8List.sublistView(parts, 0, 492 + 2 + 100);
      expect(
        () => SciMt32Patch.parse(cut),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('truncated'),
        )),
      );
    });

    test('unknown section flag throws precise message', () {
      final buf = _buildPatch(timbres: 0, patches49: false, rhythm: false);
      final bad = Uint8List.fromList([...buf, 0x12, 0x34, 0x56]);
      expect(
        () => SciMt32Patch.parse(bad),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('unknown section flag'),
        )),
      );
    });

    test('timbre count above 64 throws', () {
      final buf = Uint8List(492 + 246 * 65);
      buf[491] = 65;
      // The walk lands exactly on size, so kind is mt32 and the count
      // check itself must fire.
      expect(SciMt32Patch.classify(buf), SciMt32PatchKind.mt32);
      expect(
        () => SciMt32Patch.parse(buf),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('timbre count'),
        )),
      );
    });
  });

  group('SysEx', () {
    test('checksum known-vector (hand-computed Roland formula)', () {
      // Address 0x200000 -> 0x20,0x00,0x00. Data = 20 x 0x41.
      // Sum = 0x20 + 20*0x41 = 32 + 1300 = 1332. 1332 mod 128 = 52,
      // so checkout = (-52) & 0x7F = 76 = 0x4C.
      final msg = SciMt32SysExMessage(
        0x200000,
        Uint8List.fromList(List<int>.filled(20, 0x41)),
      );
      final bytes = msg.toBytes();
      expect(bytes.length, 8 + 20 + 2);
      expect(bytes.sublist(0, 8), [0xF0, 0x41, 0x10, 0x16, 0x12, 0x20, 0x00, 0x00]);
      expect(bytes[28], 0x4C);
      expect(bytes[29], 0xF7);
      _verifyMessage(msg);
    });

    test('address packing for 0x050000 and 0x52000A', () {
      final a = SciMt32SysExMessage(0x050000, Uint8List(2)).toBytes();
      expect(a.sublist(5, 8), [0x05, 0x00, 0x00]);
      final b = SciMt32SysExMessage(0x52000A, Uint8List(6)).toBytes();
      expect(b.sublist(5, 8), [0x52, 0x00, 0x0A]);
    });

    test('volume clamp at 100', () {
      expect(sciMt32MasterVolumeMessage(250).data, [100]);
      expect(sciMt32MasterVolumeMessage(-5).data, [0]);
      expect(sciMt32MasterVolumeMessage(42).data, [42]);
    });

    test('reset message bytes', () {
      final bytes = sciMt32ResetMessage().toBytes();
      expect(bytes.sublist(0, 8), [0xF0, 0x41, 0x10, 0x16, 0x12, 0x7F, 0x00, 0x00]);
      expect(bytes.sublist(8, 10), [0x01, 0x00]);
      expect(bytes.last, 0xF7);
      _verifyMessage(sciMt32ResetMessage());
    });

    test('reverb message bytes and range checks', () {
      final patch = SciMt32Patch.parse(_buildPatch());
      final msg = sciMt32ReverbMessage(patch, 3)!;
      expect(msg.address, kSciMt32AddrReverb);
      expect(msg.data, patch.reverbConfigs[3]);
      expect(() => sciMt32ReverbMessage(patch, 11), throwsArgumentError);
      expect(() => sciMt32ReverbMessage(patch, -1), throwsArgumentError);
    });

    test('LCD message requires exactly 20 bytes', () {
      expect(() => sciMt32LcdMessage(Uint8List(19)), throwsArgumentError);
      expect(
        sciMt32LcdMessage(Uint8List(20)).address,
        kSciMt32AddrLcd,
      );
    });

    test('init sequence order, addresses and lengths (full patch)', () {
      final patch = SciMt32Patch.parse(_buildPatch());
      final seq = sciMt32InitSequence(patch);
      expect(seq.map((m) => m.address), [
        0x200000, 0x100016, 0x050000, 0x050200, 0x080000, 0x080200,
        0x050300, 0x050500, 0x030110, 0x100004, 0x200000, 0x52000A,
      ]);
      expect(seq.map((m) => m.data.length), [20, 1, 256, 128, 246, 246, 256, 128, 256, 9, 20, 6]);
      for (final m in seq) {
        _verifyMessage(m);
      }
      expect(seq.last.data, [0x16, 0x16, 0x16, 0x16, 0x16, 0x16]);
    });

    test('init sequence for minimal patch', () {
      final patch = SciMt32Patch.parse(
        _buildPatch(timbres: 0, patches49: false, rhythm: false),
      );
      final seq = sciMt32InitSequence(patch);
      expect(seq.map((m) => m.address), [
        0x200000, 0x100016, 0x050000, 0x050200, 0x200000, 0x52000A,
      ]);
    });

    test('init volume clamps raw volume', () {
      final patch = SciMt32Patch.parse(_buildPatch(volumeRaw: 250));
      final volumeMsg = sciMt32InitSequence(patch)[1];
      expect(volumeMsg.address, kSciMt32AddrMasterVolume);
      expect(volumeMsg.data, [100]);
      expect(patch.masterVolume, 100);
      expect(patch.masterVolumeRaw, 250);
    });

    test('flatten concatenates messages', () {
      final patch = SciMt32Patch.parse(_buildPatch());
      final seq = sciMt32InitSequence(patch);
      final flat = sciMt32FlattenMessages(seq);
      var expected = 0;
      for (final m in seq) {
        expected += m.toBytes().length;
      }
      expect(flat.length, expected);
      expect(flat.first, 0xF0);
      expect(flat.last, 0xF7);
    });
  });

  group('MT32.DRV driver variant', () {
    /// Builds a 1747-byte driver: data at 0x59, optional 2 zero bytes,
    /// then before/after/goodbye texts, volume, and the 13-byte reverb
    /// SysEx. The tail is arbitrary filler the parser must not read.
    Uint8List buildEarlyDriver({
      bool zeroPrefix = false,
      bool validFraming = true,
    }) {
      final buf = Uint8List(1747);
      _fill(buf, 0, 1747, 0x77);
      var pos = 0x59 + (zeroPrefix ? 2 : 0);
      if (zeroPrefix) {
        buf[0x59] = 0;
        buf[0x5A] = 0;
      }
      _text(buf, pos, 0x44); // before: 'D' x 20
      _text(buf, pos + 20, 0x45); // after: 'E' x 20
      _text(buf, pos + 40, 0x46); // goodbye: 'F' x 20
      buf[pos + 60] = 55;
      buf[pos + 61] = 0;
      // Complete 13-byte reverb SysEx F0..F7.
      const embedded = [0xF0, 0x41, 0x10, 0x16, 0x12, 0x10, 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0xF7];
      buf.setRange(pos + 62, pos + 62 + 13, embedded);
      if (!validFraming) {
        buf[pos + 62 + 12] = 0x00;
      }
      return buf;
    }

    test('1747-byte driver parses without zero prefix', () {
      final patch = SciMt32Patch.parseDriverData(buildEarlyDriver());
      expect(patch.variant, SciMt32PatchVariant.driverEarly);
      expect(patch.beforeText, 'D' * 20);
      expect(patch.afterText, 'E' * 20);
      expect(patch.goodbyeText, 'F' * 20);
      expect(patch.masterVolumeRaw, 55);
      expect(patch.hasReverb, isFalse);
      expect(patch.defaultReverbIndex, -1);
      expect(patch.embeddedReverbSysEx.length, 13);
      expect(patch.embeddedReverbSysEx.first, 0xF0);
      expect(patch.embeddedReverbSysEx.last, 0xF7);
      expect(patch.patches1To48PartA, isNull);
      expect(patch.timbreCount, 0);
      // No reverb table -> reverb builder returns null.
      expect(sciMt32ReverbMessage(patch, 0), isNull);
    });

    test('1747-byte driver parses with 2 zero prefix bytes', () {
      final patch = SciMt32Patch.parseDriverData(buildEarlyDriver(zeroPrefix: true));
      expect(patch.beforeText, 'D' * 20);
      expect(patch.afterText, 'E' * 20);
      expect(patch.masterVolumeRaw, 55);
    });

    test('bad embedded reverb framing throws', () {
      expect(
        () => SciMt32Patch.parseDriverData(buildEarlyDriver(validFraming: false)),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('framing'),
        )),
      );
    });

    test('unknown driver size throws naming the size', () {
      expect(
        () => SciMt32Patch.parseDriverData(Uint8List(1000)),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('1000'),
        )),
      );
    });

    test('driverEarly init order: before, after, volume, raw reverb', () {
      final patch = SciMt32Patch.parseDriverData(buildEarlyDriver());
      final seq = sciMt32InitSequence(patch);
      expect(seq.length, 4);
      expect(seq[0].address, 0x200000);
      expect(seq[1].address, 0x200000);
      expect(seq[2].address, 0x100016);
      expect(seq[3].isRaw, isTrue);
      expect(seq[3].toBytes(), patch.embeddedReverbSysEx);
      for (final m in seq) {
        _verifyMessage(m);
      }
    });

    test('2771-byte driver: 2235-byte skip honored, init order', () {
      final buf = Uint8List(2771);
      _fill(buf, 0, 2771, 0x77);
      const start = 0x29;
      _text(buf, start, 0x44);
      _text(buf, start + 20, 0x45);
      _text(buf, start + 40, 0x46);
      buf[start + 60] = 30;
      buf[start + 61] = 0;
      buf[start + 62] = 5; // default reverb index
      // 11-byte embedded reverb SysEx marker bytes (skipped).
      _fill(buf, start + 63, 11, 0xE1);
      // Transposed reverb configs: config[i][j] = (i*3 + j) & 0xFF.
      for (var j = 0; j < 3; j++) {
        for (var i = 0; i < 11; i++) {
          buf[start + 74 + j * 11 + i] = (i * 3 + j) & 0xFF;
        }
      }
      // 2235 driver-code bytes of filler between configs and patches.
      _fill(buf, start + 74 + 33, 2235, 0x88);
      final patchOff = start + 74 + 33 + 2235;
      for (var k = 0; k < 256; k++) {
        buf[patchOff + k] = (0x20 + (k & 0x1F)) & 0xFF;
      }
      for (var k = 0; k < 128; k++) {
        buf[patchOff + 256 + k] = (0x40 + (k & 0x1F)) & 0xFF;
      }
      final patch = SciMt32Patch.parseDriverData(buf);
      expect(patch.variant, SciMt32PatchVariant.driverLsl2Early);
      expect(patch.beforeText, 'D' * 20);
      expect(patch.afterText, 'E' * 20);
      expect(patch.masterVolumeRaw, 30);
      expect(patch.defaultReverbIndex, 5);
      expect(patch.hasReverb, isTrue);
      expect(patch.reverbConfigs[2], [6, 7, 8]);
      expect(patch.embeddedReverbSysEx, List.filled(11, 0xE1));
      expect(patch.patches1To48PartA![0], 0x20);
      expect(patch.patches1To48PartB![0], 0x40);
      final seq = sciMt32InitSequence(patch);
      expect(seq.map((m) => m.address), [0x200000, 0x100016, 0x050000, 0x050200, 0x200000]);
      for (final m in seq) {
        _verifyMessage(m);
      }
    });
  });

  group('Corpus gates (reference games)', () {
    const sciDirs = [
      'codename-iceman',
      'colonels-bequest',
      'conquests-of-camelot',
      'kings-quest-1-sci',
      'kings-quest-4-sci',
      'lsl-2',
      'lsl-3',
      'police-quest-2',
      'quest-for-glory-1',
      'quest-for-glory-2',
      'space-quest-3',
    ];

    test('every local title with patch 1 classifies mt32 and dumps well-formed', () {
      if (!Directory('reference_games').existsSync()) {
        markTestSkipped('reference_games not present (see doc/testing.md)');
        return;
      }
      var patchCount = 0;
      for (final dir in sciDirs) {
        if (skipIfReferenceGameMissing(dir)) return;
        final path = referenceGamePath(dir);
        final SciVolumeManager vol;
        try {
          vol = SciVolumeManager.fromDirectory(path);
        } catch (_) {
          continue; // No RESOURCE.MAP (AGI title) - patch 1 unreachable.
        }
        try {
          if (vol.findResource(SciResourceType.patch, 1) == null) {
            continue; // Early KQ4: data lives in MT32.DRV instead.
          }
          final bytes = vol.getResource(SciResourceType.patch, 1);
          expect(SciMt32Patch.classify(bytes), SciMt32PatchKind.mt32, reason: dir);
          final patch = SciMt32Patch.parse(bytes);
          expect(patch.timbreCount, inInclusiveRange(0, kSciMt32MaxTimbres), reason: dir);
          final seq = sciMt32InitSequence(patch);
          expect(seq.length, greaterThanOrEqualTo(6), reason: dir);
          for (final m in seq) {
            _verifyMessage(m);
          }
          final flat = sciMt32FlattenMessages(seq);
          expect(flat.first, 0xF0, reason: dir);
          expect(flat.last, 0xF7, reason: dir);
          patchCount++;
        } finally {
          vol.close();
        }
      }
      // The local corpus (plan inventory, 2026-12-05) holds 10 patch.001
      // files; require most of them so a silently empty sweep fails.
      expect(patchCount, greaterThanOrEqualTo(6));
    });

    test('KQ4 MT32.DRV parses as driverEarly and dumps well-formed', () {
      if (skipIfReferenceGameMissing('kings-quest-4-sci')) return;
      final path = '${referenceGamePath('kings-quest-4-sci')}/MT32.DRV';
      if (skipIfPathMissing(path)) return;
      final bytes = File(path).readAsBytesSync();
      expect(bytes.length, 1747);
      final patch = SciMt32Patch.parseDriverData(bytes);
      expect(patch.variant, SciMt32PatchVariant.driverEarly);
      expect(patch.hasReverb, isFalse);
      final seq = sciMt32InitSequence(patch);
      expect(seq.length, 4);
      for (final m in seq) {
        _verifyMessage(m);
      }
      final flat = sciMt32FlattenMessages(seq);
      expect(flat.first, 0xF0);
      expect(flat.last, 0xF7);
    });
  });
}
