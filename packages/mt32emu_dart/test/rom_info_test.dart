import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:mt32emu_dart/src/rom_info.dart';
import 'package:test/test.dart';

String _sha1Hex(Uint8List bytes) => sha1.convert(bytes).toString();

Uint8List _bytes(List<int> values) => Uint8List.fromList(values);

RomInfo _entry({
  required Uint8List bytes,
  required String shortName,
  required RomPairType pairType,
  RomInfo? pairRomInfo,
  RomType type = RomType.control,
}) {
  return RomInfo(
    fileSize: bytes.length,
    sha1Digest: _sha1Hex(bytes),
    type: type,
    shortName: shortName,
    description: 'synthetic $shortName',
    pairType: pairType,
    pairRomInfo: pairRomInfo,
  );
}

void main() {
  group('upstream tables', () {
    test(
      'counts match ROMInfo.cpp (14 full + 14 partial = 28, 12 configs)',
      () {
        expect(fullRomInfos, hasLength(14));
        expect(partialRomInfos, hasLength(14));
        expect(allRomInfos, hasLength(28));
        expect(allMachineConfigurations, hasLength(12));
      },
    );

    test('allRomInfos lists full entries before partial entries', () {
      expect(
        allRomInfos.take(14).map((info) => info.shortName),
        fullRomInfos.map((info) => info.shortName),
      );
      expect(
        allRomInfos.skip(14).map((info) => info.shortName),
        partialRomInfos.map((info) => info.shortName),
      );
      expect(fullRomInfos.first.shortName, 'ctrl_mt32_1_04');
      expect(fullRomInfos.last.shortName, 'pcm_cm32l');
      expect(partialRomInfos.first.shortName, 'ctrl_mt32_1_04_a');
      expect(partialRomInfos.last.shortName, 'pcm_cm32l_h');
    });

    test('every digest is 40 lowercase hex characters', () {
      final hex40 = RegExp(r'^[0-9a-f]{40}$');
      for (final info in allRomInfos) {
        expect(info.sha1Digest, matches(hex40), reason: info.shortName);
      }
    });

    test('partial pairs point at each other by identity', () {
      for (final info in partialRomInfos) {
        final pair = info.pairRomInfo;
        expect(pair, isNotNull, reason: info.shortName);
        expect(pair!.pairRomInfo, same(info), reason: info.shortName);
        expect(pair.fileSize, info.fileSize, reason: info.shortName);
      }
      for (final info in fullRomInfos) {
        expect(info.pairRomInfo, isNull, reason: info.shortName);
      }
    });

    test('pcm_cm32l_l aliases the full MT-32 PCM digest and size', () {
      final byName = {for (final info in allRomInfos) info.shortName: info};
      final full = byName['pcm_mt32']!;
      final alias = byName['pcm_cm32l_l']!;
      expect(alias.sha1Digest, full.sha1Digest);
      expect(alias.fileSize, full.fileSize);
      expect(alias.pairType, RomPairType.firstHalf);
      expect(alias.pairRomInfo, same(byName['pcm_cm32l_h']));
    });

    test('machine configuration ids and compatible counts', () {
      expect(allMachineConfigurations.map((config) => config.machineId), [
        'mt32_1_04',
        'mt32_1_05',
        'mt32_1_06',
        'mt32_1_07',
        'mt32_bluer',
        'mt32_2_03',
        'mt32_2_04',
        'mt32_2_06',
        'mt32_2_07',
        'cm32l_1_00',
        'cm32l_1_02',
        'cm32ln_1_00',
      ]);
      expect(
        allMachineConfigurations.map(
          (config) => config.compatibleRomInfos.length,
        ),
        [6, 6, 6, 6, 6, 4, 4, 4, 4, 4, 4, 2],
      );
      // Compatible entries are the very instances from allRomInfos.
      final cm32ln = allMachineConfigurations.last;
      expect(cm32ln.compatibleRomInfos.map((info) => info.shortName), [
        'ctrl_cm32ln_1_00',
        'pcm_cm32l',
      ]);
      expect(
        cm32ln.compatibleRomInfos.first,
        same(
          allRomInfos.firstWhere(
            (info) => info.shortName == 'ctrl_cm32ln_1_00',
          ),
        ),
      );
    });
  });

  group('identifyRom with synthetic entries', () {
    final data = _bytes([1, 2, 3, 4]);
    final entry = _entry(
      bytes: data,
      shortName: 'synth_full',
      pairType: RomPairType.full,
    );

    test('hit: matching size and SHA1 returns the entry', () {
      expect(identifyRom(data, [entry]), same(entry));
    });

    test('miss: same size but different bytes returns null', () {
      expect(identifyRom(_bytes([9, 9, 9, 9]), [entry]), isNull);
    });

    test('size mismatch returns null even for a digest-prefix match', () {
      expect(identifyRom(_bytes([1, 2, 3]), [entry]), isNull);
      expect(identifyRom(_bytes([1, 2, 3, 4, 5]), [entry]), isNull);
    });

    test('empty allowed list matches nothing', () {
      expect(identifyRom(data, const []), isNull);
    });

    test('full image is preferred over a partial alias, in list order', () {
      // Same size and digest for both entries, mirroring PCM_MT32 vs
      // PCM_CM32L_L upstream. The allowed list order decides.
      final partialAlias = _entry(
        bytes: data,
        shortName: 'synth_partial_alias',
        pairType: RomPairType.firstHalf,
      );
      expect(identifyRom(data, [entry, partialAlias]), same(entry));
      expect(identifyRom(data, [partialAlias, entry]), same(partialAlias));
      expect(identifyRom(data, [partialAlias]), same(partialAlias));
    });

    test('RomImage.fromBytes throws ArgumentError when unidentified', () {
      expect(
        () => RomImage.fromBytes(_bytes([7, 7]), [entry]),
        throwsArgumentError,
      );
      final image = RomImage.fromBytes(data, [entry]);
      expect(image.info, same(entry));
      expect(image.data, data);
    });
  });

  group('RomImage.merge', () {
    test('mux halves interleave even/odd bytes in merge order', () {
      final evenData = _bytes([1, 3, 5]);
      final oddData = _bytes([2, 4, 6]);
      final expected = _bytes([1, 2, 3, 4, 5, 6]);

      final mux0 = RomInfo(
        fileSize: evenData.length,
        sha1Digest: _sha1Hex(evenData),
        type: RomType.control,
        shortName: 'synth_mux0',
        description: 'synthetic mux0',
        pairType: RomPairType.mux0,
      );
      final mux1 = RomInfo(
        fileSize: oddData.length,
        sha1Digest: _sha1Hex(oddData),
        type: RomType.control,
        shortName: 'synth_mux1',
        description: 'synthetic mux1',
        pairType: RomPairType.mux1,
        pairRomInfo: mux0,
      );
      mux0.pairRomInfo = mux1;
      final full = _entry(
        bytes: expected,
        shortName: 'synth_mux_full',
        pairType: RomPairType.full,
      );
      final allowed = [full, mux0, mux1];

      final image0 = RomImage(data: evenData, info: mux0);
      final image1 = RomImage(data: oddData, info: mux1);

      final merged = RomImage.merge(image0, image1, allowed);
      expect(merged, isNotNull);
      expect(merged!.data, expected);
      expect(merged.info, same(full));

      // Reversed argument order (Mux1 branch) yields the same bytes.
      final mergedReversed = RomImage.merge(image1, image0, allowed);
      expect(mergedReversed, isNotNull);
      expect(mergedReversed!.data, expected);
      expect(mergedReversed.info, same(full));
    });

    test('halves append low then high in merge order', () {
      final lowData = _bytes([10, 11]);
      final highData = _bytes([20, 21]);
      final expected = _bytes([10, 11, 20, 21]);

      final firstHalf = RomInfo(
        fileSize: lowData.length,
        sha1Digest: _sha1Hex(lowData),
        type: RomType.pcm,
        shortName: 'synth_pcm_l',
        description: 'synthetic pcm low',
        pairType: RomPairType.firstHalf,
      );
      final secondHalf = RomInfo(
        fileSize: highData.length,
        sha1Digest: _sha1Hex(highData),
        type: RomType.pcm,
        shortName: 'synth_pcm_h',
        description: 'synthetic pcm high',
        pairType: RomPairType.secondHalf,
        pairRomInfo: firstHalf,
      );
      firstHalf.pairRomInfo = secondHalf;
      final full = _entry(
        bytes: expected,
        shortName: 'synth_pcm_full',
        pairType: RomPairType.full,
        type: RomType.pcm,
      );
      final allowed = [full, firstHalf, secondHalf];

      final lowImage = RomImage(data: lowData, info: firstHalf);
      final highImage = RomImage(data: highData, info: secondHalf);

      final merged = RomImage.merge(lowImage, highImage, allowed);
      expect(merged, isNotNull);
      expect(merged!.data, expected);
      expect(merged.info, same(full));

      // Reversed argument order (SecondHalf branch) yields same bytes.
      final mergedReversed = RomImage.merge(highImage, lowImage, allowed);
      expect(mergedReversed, isNotNull);
      expect(mergedReversed!.data, expected);
      expect(mergedReversed.info, same(full));
    });

    test('incompatible pairs return null', () {
      final aData = _bytes([1, 2]);
      final bData = _bytes([3, 4]);
      final a = RomInfo(
        fileSize: aData.length,
        sha1Digest: _sha1Hex(aData),
        type: RomType.control,
        shortName: 'synth_a',
        description: 'synthetic a',
        pairType: RomPairType.mux0,
      );
      final bPair = RomInfo(
        fileSize: bData.length,
        sha1Digest: _sha1Hex(bData),
        type: RomType.control,
        shortName: 'synth_b_pair',
        description: 'synthetic b pair',
        pairType: RomPairType.mux1,
        pairRomInfo: a,
      );
      a.pairRomInfo = bPair;
      // Unrelated entry whose pair pointer is not `a`'s partner.
      final unrelated = _entry(
        bytes: _bytes([9, 8]),
        shortName: 'synth_unrelated',
        pairType: RomPairType.mux1,
        pairRomInfo: a,
      );
      final fullA = _entry(
        bytes: aData,
        shortName: 'synth_a_full',
        pairType: RomPairType.full,
      );

      final imageA = RomImage(data: aData, info: a);
      final imageUnrelated = RomImage(data: _bytes([9, 8]), info: unrelated);
      final imageFull = RomImage(data: aData, info: fullA);

      // a.pairRomInfo is bPair, not unrelated.
      expect(RomImage.merge(imageA, imageUnrelated), isNull);
      // An image is not its own pair.
      expect(RomImage.merge(imageA, imageA), isNull);
      // Full images have no pair at all.
      expect(RomImage.merge(imageFull, imageA), isNull);
    });

    test(
      'compatible pair whose merged bytes match no known ROM returns null',
      () {
        final lowData = _bytes([1]);
        final highData = _bytes([2]);
        final low = RomInfo(
          fileSize: 1,
          sha1Digest: _sha1Hex(lowData),
          type: RomType.pcm,
          shortName: 'synth_half_l',
          description: 'synthetic half low',
          pairType: RomPairType.firstHalf,
        );
        final high = RomInfo(
          fileSize: 1,
          sha1Digest: _sha1Hex(highData),
          type: RomType.pcm,
          shortName: 'synth_half_h',
          description: 'synthetic half high',
          pairType: RomPairType.secondHalf,
          pairRomInfo: low,
        );
        low.pairRomInfo = high;

        final merged = RomImage.merge(
          RomImage(data: lowData, info: low),
          RomImage(data: highData, info: high),
          [low, high],
        );
        expect(merged, isNull);
      },
    );
  });
}
