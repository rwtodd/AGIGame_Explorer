// Copyright (C) 2003, 2004, 2005, 2006, 2008, 2009 Dean Beeler, Jerome Fisher
// Copyright (C) 2011-2024 Dean Beeler, Jerome Fisher, Sergey V. Mikayev
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Lesser General Public License as published by
// the Free Software Foundation, either version 2.1 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU Lesser General Public License for more details.
//
// You should have received a copy of the GNU Lesser General Public License
// along with this program.  If not, see <http://www.gnu.org/licenses/>.
//
// Pure-Dart port of ROMInfo.cpp from munt libmt32emu 2.8.4.

import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Transliteration of `ROMInfo::Type` (ROMInfo.h), in upstream order.
enum RomType { pcm, control, reverb }

/// Transliteration of `ROMInfo::PairType` (ROMInfo.h), in upstream order.
enum RomPairType {
  /// Complete ROM image ready to use with Synth.
  full,

  /// ROM image contains data that occupies lower addresses.
  /// Needs pairing before use.
  firstHalf,

  /// ROM image contains data that occupies higher addresses.
  /// Needs pairing before use.
  secondHalf,

  /// ROM image contains data that occupies even addresses.
  /// Needs pairing before use.
  mux0,

  /// ROM image contains data that occupies odd addresses.
  /// Needs pairing before use.
  mux1,
}

/// Transliteration of `ROMInfo` (ROMInfo.h).
///
/// [pairRomInfo] stays mutable because upstream patches the pair pointer
/// of the first half of each pair after construction (ROMInfo.cpp lines
/// 148-155 in the C++ source); the mutual (_RomData) entries below do the
/// same. It is null for [RomPairType.full] images.
final class RomInfo {
  final int fileSize;

  /// Lowercase hex SHA1 digest (upstream `File::SHA1Digest`, a 41-char
  /// array including the terminator; here the 40 hex characters).
  final String sha1Digest;
  final RomType type;
  final String shortName;
  final String description;
  final RomPairType pairType;

  /// Null for full images or the corresponding other image for pairing.
  ///
  /// This field is mutable (and the constructor therefore cannot be
  /// const), mirroring upstream: mechanically paired entries are
  /// declared `static ROMInfo` (non-const) in ROMInfo.cpp while only
  /// unpaired entries are `static const ROMInfo`, because the pair
  /// pointers are patched in after both halves exist.
  RomInfo? pairRomInfo;

  RomInfo({
    required this.fileSize,
    required this.sha1Digest,
    required this.type,
    required this.shortName,
    required this.description,
    required this.pairType,
    this.pairRomInfo,
  });
}

/// Transliteration of `MachineConfiguration` (ROMInfo.h).
final class MachineConfiguration {
  final String machineId;
  final List<RomInfo> compatibleRomInfos;

  const MachineConfiguration({
    required this.machineId,
    required this.compatibleRomInfos,
  });
}

/// Transliteration of `ROMInfo::getROMInfo` (ROMInfo.cpp): returns the
/// first entry in [allowed] (default [allRomInfos]) whose file size and
/// SHA1 digest both match [bytes], or null.
///
/// Upstream compares `fileSize == romInfo->fileSize && !strcmp(sha1, ...)`
/// in list order, and [allRomInfos] lists full images before partial
/// ones, so a full image always wins over a partial alias with the same
/// size and digest (e.g. PCM_CM32L_L shares PCM_MT32's digest).
RomInfo? identifyRom(Uint8List bytes, [List<RomInfo>? allowed]) {
  final candidates = allowed ?? allRomInfos;
  // Upstream File::getSHA1() caches the digest after computing it once;
  // compute lazily here on the first size match for the same effect.
  // crypto's Digest renders as lowercase hex, matching SHA1Digest.
  String? sha1Digest;
  for (final romInfo in candidates) {
    if (bytes.length == romInfo.fileSize) {
      sha1Digest ??= sha1.convert(bytes).toString();
      if (sha1Digest == romInfo.sha1Digest.toLowerCase()) {
        return romInfo;
      }
    }
  }
  return null;
}

/// Transliteration of `ROMImage` (ROMInfo.h), bytes-based instead of
/// File-based: [data] is held directly (upstream keeps a File pointer
/// plus an ownFile flag; a merged image's bytes here are a fresh copy,
/// exactly like upstream's owned ArrayFile).
final class RomImage {
  final Uint8List data;
  final RomInfo info;

  const RomImage({required this.data, required this.info});

  /// Transliteration of `ROMImage::makeROMImage(File *)` /
  /// `makeROMImage(File *, romInfos)`: identifies [bytes] against
  /// [allowed] (default [allRomInfos], full images first).
  ///
  /// Upstream returns an image whose ROMInfo may be null; here an
  /// unidentified image is meaningless, so this throws [ArgumentError]
  /// instead (use [identifyRom] directly to probe without throwing).
  factory RomImage.fromBytes(Uint8List bytes, [List<RomInfo>? allowed]) {
    final info = identifyRom(bytes, allowed);
    if (info == null) {
      throw ArgumentError.value(
        bytes.length,
        'bytes',
        'bytes do not match any known ROM image '
            '(size/SHA1 not in the allowed list)',
      );
    }
    return RomImage(data: bytes, info: info);
  }

  /// Transliteration of `ROMImage::mergeROMImages` together with the
  /// static `mergePartialROMs` helper (ROMInfo.cpp).
  ///
  /// The pair check is upstream's pointer comparison
  /// (`romImage1->getROMInfo()->pairROMInfo != romImage2->getROMInfo()`),
  /// transliterated as an identity check. The merged bytes are then
  /// re-identified (upstream against the known-ROM list), and null is
  /// returned when that identification fails. [allowed] defaults to
  /// [allRomInfos] exactly as upstream; it exists so callers/tests with
  /// a custom ROM list can merge against that list.
  static RomImage? merge(RomImage a, RomImage b, [List<RomInfo>? allowed]) {
    final mergedData = _mergePartialRomData(a, b);
    if (mergedData == null) {
      return null;
    }
    final mergedInfo = identifyRom(mergedData, allowed);
    if (mergedInfo == null) {
      return null;
    }
    return RomImage(data: mergedData, info: mergedInfo);
  }
}

/// Transliteration of `appendROMFiles` (ROMInfo.cpp): low half first,
/// then the high half. Upstream sizes both copies by the low file's
/// size (`partSize`); identified pairs always have equal sizes, and
/// unequal inputs are rejected by [_mergePartialRomData] before here.
Uint8List _appendRomFiles(Uint8List low, Uint8List high) {
  final partSize = low.length;
  final data = Uint8List(2 * partSize);
  data.setRange(0, partSize, low);
  data.setRange(partSize, 2 * partSize, high);
  return data;
}

/// Transliteration of `interleaveROMFiles` (ROMInfo.cpp): even-address
/// bytes first, odd-address bytes second, one pair at a time.
Uint8List _interleaveRomFiles(Uint8List even, Uint8List odd) {
  final partSize = even.length;
  final data = Uint8List(2 * partSize);
  var writeIndex = 0;
  for (var romDataIndex = 0; romDataIndex < partSize; romDataIndex++) {
    data[writeIndex++] = even[romDataIndex];
    data[writeIndex++] = odd[romDataIndex];
  }
  return data;
}

/// Transliteration of `mergePartialROMs` (ROMInfo.cpp).
Uint8List? _mergePartialRomData(RomImage romImage1, RomImage romImage2) {
  if (!identical(romImage1.info.pairRomInfo, romImage2.info)) {
    return null;
  }
  final romData1 = romImage1.data;
  final romData2 = romImage2.data;
  // Upstream implicitly assumes equal part sizes (guaranteed for
  // identified pairs); refuse mismatched custom images instead of
  // reading out of bounds.
  if (romData1.length != romData2.length) {
    return null;
  }
  switch (romImage1.info.pairType) {
    case RomPairType.firstHalf:
      return _appendRomFiles(romData1, romData2);
    case RomPairType.secondHalf:
      return _appendRomFiles(romData2, romData1);
    case RomPairType.mux0:
      return _interleaveRomFiles(romData1, romData2);
    case RomPairType.mux1:
      return _interleaveRomFiles(romData2, romData1);
    case RomPairType.full:
      // Upstream switch falls through to the final `return NULL`.
      return null;
  }
}

// ---------------------------------------------------------------------------
// Known ROM tables, transcribed from ROMInfo.cpp `getROMInfoLists()`.
// ---------------------------------------------------------------------------

class _RomData {
  late final List<RomInfo> fullRomInfos;
  late final List<RomInfo> partialRomInfos;
  late final List<RomInfo> allRomInfos;
  late final List<MachineConfiguration> machineConfigurations;

  _RomData() {
    // SHA1 constants (upstream `File::SHA1Digest` values, ROMInfo.cpp).
    const ctrlMt32V104ASha1 = '9cd4858014c4e8a9dff96053f784bfaac1092a2e';
    const ctrlMt32V104BSha1 = 'fe8db469b5bfeb37edb269fd47e3ce6d91014652';
    const ctrlMt32V104Sha1 = '5a5cb5a77d7d55ee69657c2f870416daed52dea7';
    const ctrlMt32V105ASha1 = '57a09d80d2f7ca5b9734edbe9645e6e700f83701';
    const ctrlMt32V105BSha1 = '52e3c6666db9ef962591a8ee99be0cde17f3a6b6';
    const ctrlMt32V105Sha1 = 'e17a3a6d265bf1fa150312061134293d2b58288c';
    const ctrlMt32V106ASha1 = 'cc83bf23cee533097fb4c7e2c116e43b50ebacc8';
    const ctrlMt32V106BSha1 = 'bf4f15666bc46679579498386704893b630c1171';
    const ctrlMt32V106Sha1 = 'a553481f4e2794c10cfe597fef154eef0d8257de';
    const ctrlMt32V107ASha1 = '13f06b38f0d9e0fc050b6503ab777bb938603260';
    const ctrlMt32V107BSha1 = 'c55e165487d71fa88bd8c5e9c083bc456c1a89aa';
    const ctrlMt32V107Sha1 = 'b083518fffb7f66b03c23b7eb4f868e62dc5a987';
    const ctrlMt32BluerASha1 = '11a6ae5d8b6ee328b371af7f1e40b82125aa6b4d';
    const ctrlMt32BluerBSha1 = 'e0934320d7cbb5edfaa29e0d01ae835ef620085b';
    const ctrlMt32BluerSha1 = '7b8c2a5ddb42fd0732e2f22b3340dcf5360edf92';

    const ctrlMt32V203Sha1 = '5837064c9df4741a55f7c4d8787ac158dff2d3ce';
    const ctrlMt32V204Sha1 = '2c16432b6c73dd2a3947cba950a0f4c19d6180eb';
    const ctrlMt32V206Sha1 = '2869cf4c235d671668cfcb62415e2ce8323ad4ed';
    const ctrlMt32V207Sha1 = '47b52adefedaec475c925e54340e37673c11707c';
    const ctrlCm32lV100Sha1 = '73683d585cd6948cc19547942ca0e14a0319456d';
    const ctrlCm32lV102Sha1 = 'a439fbb390da38cada95a7cbb1d6ca199cd66ef8';
    const ctrlCm32lnV100Sha1 = 'dc1c5b1b90a4646d00f7daf3679733c7badc7077';

    const pcmMt32LSha1 = '3a1e19b0cd4036623fd1d1d11f5f25995585962b';
    const pcmMt32HSha1 = '2cadb99d21a6a4a6f5b61b6218d16e9b43f61d01';
    const pcmMt32Sha1 = 'f6b1eebc4b2d200ec6d3d21d51325d5b48c60252';
    const pcmCm32lHSha1 = '3ad889fde5db5b6437cbc2eb6e305312fec3df93';
    const pcmCm32lSha1 = '289cc298ad532b702461bfc738009d9ebe8025ea';

    // ROMInfo entries, in upstream declaration order. The `_a` (Mux0 /
    // FirstHalf) entries start with a null pair pointer and are patched
    // after both halves exist, exactly as upstream does.
    final ctrlMt32V104A = RomInfo(
      fileSize: 32768,
      sha1Digest: ctrlMt32V104ASha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_1_04_a',
      description: 'MT-32 Control v1.04',
      pairType: RomPairType.mux0,
    );
    final ctrlMt32V104B = RomInfo(
      fileSize: 32768,
      sha1Digest: ctrlMt32V104BSha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_1_04_b',
      description: 'MT-32 Control v1.04',
      pairType: RomPairType.mux1,
      pairRomInfo: ctrlMt32V104A,
    );
    final ctrlMt32V104 = RomInfo(
      fileSize: 65536,
      sha1Digest: ctrlMt32V104Sha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_1_04',
      description: 'MT-32 Control v1.04',
      pairType: RomPairType.full,
    );
    final ctrlMt32V105A = RomInfo(
      fileSize: 32768,
      sha1Digest: ctrlMt32V105ASha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_1_05_a',
      description: 'MT-32 Control v1.05',
      pairType: RomPairType.mux0,
    );
    final ctrlMt32V105B = RomInfo(
      fileSize: 32768,
      sha1Digest: ctrlMt32V105BSha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_1_05_b',
      description: 'MT-32 Control v1.05',
      pairType: RomPairType.mux1,
      pairRomInfo: ctrlMt32V105A,
    );
    final ctrlMt32V105 = RomInfo(
      fileSize: 65536,
      sha1Digest: ctrlMt32V105Sha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_1_05',
      description: 'MT-32 Control v1.05',
      pairType: RomPairType.full,
    );
    final ctrlMt32V106A = RomInfo(
      fileSize: 32768,
      sha1Digest: ctrlMt32V106ASha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_1_06_a',
      description: 'MT-32 Control v1.06',
      pairType: RomPairType.mux0,
    );
    final ctrlMt32V106B = RomInfo(
      fileSize: 32768,
      sha1Digest: ctrlMt32V106BSha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_1_06_b',
      description: 'MT-32 Control v1.06',
      pairType: RomPairType.mux1,
      pairRomInfo: ctrlMt32V106A,
    );
    final ctrlMt32V106 = RomInfo(
      fileSize: 65536,
      sha1Digest: ctrlMt32V106Sha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_1_06',
      description: 'MT-32 Control v1.06',
      pairType: RomPairType.full,
    );
    final ctrlMt32V107A = RomInfo(
      fileSize: 32768,
      sha1Digest: ctrlMt32V107ASha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_1_07_a',
      description: 'MT-32 Control v1.07',
      pairType: RomPairType.mux0,
    );
    final ctrlMt32V107B = RomInfo(
      fileSize: 32768,
      sha1Digest: ctrlMt32V107BSha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_1_07_b',
      description: 'MT-32 Control v1.07',
      pairType: RomPairType.mux1,
      pairRomInfo: ctrlMt32V107A,
    );
    final ctrlMt32V107 = RomInfo(
      fileSize: 65536,
      sha1Digest: ctrlMt32V107Sha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_1_07',
      description: 'MT-32 Control v1.07',
      pairType: RomPairType.full,
    );
    final ctrlMt32BluerA = RomInfo(
      fileSize: 32768,
      sha1Digest: ctrlMt32BluerASha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_bluer_a',
      description: 'MT-32 Control BlueRidge',
      pairType: RomPairType.mux0,
    );
    final ctrlMt32BluerB = RomInfo(
      fileSize: 32768,
      sha1Digest: ctrlMt32BluerBSha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_bluer_b',
      description: 'MT-32 Control BlueRidge',
      pairType: RomPairType.mux1,
      pairRomInfo: ctrlMt32BluerA,
    );
    final ctrlMt32Bluer = RomInfo(
      fileSize: 65536,
      sha1Digest: ctrlMt32BluerSha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_bluer',
      description: 'MT-32 Control BlueRidge',
      pairType: RomPairType.full,
    );

    final ctrlMt32V203 = RomInfo(
      fileSize: 131072,
      sha1Digest: ctrlMt32V203Sha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_2_03',
      description: 'MT-32 Control v2.03',
      pairType: RomPairType.full,
    );
    final ctrlMt32V204 = RomInfo(
      fileSize: 131072,
      sha1Digest: ctrlMt32V204Sha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_2_04',
      description: 'MT-32 Control v2.04',
      pairType: RomPairType.full,
    );
    final ctrlMt32V206 = RomInfo(
      fileSize: 131072,
      sha1Digest: ctrlMt32V206Sha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_2_06',
      description: 'MT-32 Control v2.06',
      pairType: RomPairType.full,
    );
    final ctrlMt32V207 = RomInfo(
      fileSize: 131072,
      sha1Digest: ctrlMt32V207Sha1,
      type: RomType.control,
      shortName: 'ctrl_mt32_2_07',
      description: 'MT-32 Control v2.07',
      pairType: RomPairType.full,
    );
    final ctrlCm32lV100 = RomInfo(
      fileSize: 65536,
      sha1Digest: ctrlCm32lV100Sha1,
      type: RomType.control,
      shortName: 'ctrl_cm32l_1_00',
      description: 'CM-32L/LAPC-I Control v1.00',
      pairType: RomPairType.full,
    );
    final ctrlCm32lV102 = RomInfo(
      fileSize: 65536,
      sha1Digest: ctrlCm32lV102Sha1,
      type: RomType.control,
      shortName: 'ctrl_cm32l_1_02',
      description: 'CM-32L/LAPC-I Control v1.02',
      pairType: RomPairType.full,
    );
    final ctrlCm32lnV100 = RomInfo(
      fileSize: 65536,
      sha1Digest: ctrlCm32lnV100Sha1,
      type: RomType.control,
      shortName: 'ctrl_cm32ln_1_00',
      description: 'CM-32LN/CM-500/LAPC-N Control v1.00',
      pairType: RomPairType.full,
    );

    final pcmMt32L = RomInfo(
      fileSize: 262144,
      sha1Digest: pcmMt32LSha1,
      type: RomType.pcm,
      shortName: 'pcm_mt32_l',
      description: 'MT-32 PCM ROM',
      pairType: RomPairType.firstHalf,
    );
    final pcmMt32H = RomInfo(
      fileSize: 262144,
      sha1Digest: pcmMt32HSha1,
      type: RomType.pcm,
      shortName: 'pcm_mt32_h',
      description: 'MT-32 PCM ROM',
      pairType: RomPairType.secondHalf,
      pairRomInfo: pcmMt32L,
    );
    final pcmMt32 = RomInfo(
      fileSize: 524288,
      sha1Digest: pcmMt32Sha1,
      type: RomType.pcm,
      shortName: 'pcm_mt32',
      description: 'MT-32 PCM ROM',
      pairType: RomPairType.full,
    );
    // Alias of PCM_MT32 ROM, only useful for pairing with PCM_CM32L_H.
    final pcmCm32lL = RomInfo(
      fileSize: 524288,
      sha1Digest: pcmMt32Sha1,
      type: RomType.pcm,
      shortName: 'pcm_cm32l_l',
      description: 'CM-32L/CM-64/LAPC-I PCM ROM',
      pairType: RomPairType.firstHalf,
    );
    final pcmCm32lH = RomInfo(
      fileSize: 524288,
      sha1Digest: pcmCm32lHSha1,
      type: RomType.pcm,
      shortName: 'pcm_cm32l_h',
      description: 'CM-32L/CM-64/LAPC-I PCM ROM',
      pairType: RomPairType.secondHalf,
      pairRomInfo: pcmCm32lL,
    );
    final pcmCm32l = RomInfo(
      fileSize: 1048576,
      sha1Digest: pcmCm32lSha1,
      type: RomType.pcm,
      shortName: 'pcm_cm32l',
      description: 'CM-32L/CM-64/LAPC-I PCM ROM',
      pairType: RomPairType.full,
    );

    // Pair patching (ROMInfo.cpp lines 148-155): the first half of each
    // pair (Mux0 / FirstHalf) points back at its second half.
    ctrlMt32V104A.pairRomInfo = ctrlMt32V104B;
    ctrlMt32V105A.pairRomInfo = ctrlMt32V105B;
    ctrlMt32V106A.pairRomInfo = ctrlMt32V106B;
    ctrlMt32V107A.pairRomInfo = ctrlMt32V107B;
    ctrlMt32BluerA.pairRomInfo = ctrlMt32BluerB;
    pcmMt32L.pairRomInfo = pcmMt32H;
    pcmCm32lL.pairRomInfo = pcmCm32lH;

    // FULL_ROM_INFOS (upstream order).
    fullRomInfos = [
      ctrlMt32V104,
      ctrlMt32V105,
      ctrlMt32V106,
      ctrlMt32V107,
      ctrlMt32Bluer,
      ctrlMt32V203,
      ctrlMt32V204,
      ctrlMt32V206,
      ctrlMt32V207,
      ctrlCm32lV100,
      ctrlCm32lV102,
      ctrlCm32lnV100,
      pcmMt32,
      pcmCm32l,
    ];

    // PARTIAL_ROM_INFOS (upstream order).
    partialRomInfos = [
      ctrlMt32V104A,
      ctrlMt32V104B,
      ctrlMt32V105A,
      ctrlMt32V105B,
      ctrlMt32V106A,
      ctrlMt32V106B,
      ctrlMt32V107A,
      ctrlMt32V107B,
      ctrlMt32BluerA,
      ctrlMt32BluerB,
      pcmMt32L,
      pcmMt32H,
      pcmCm32lL,
      pcmCm32lH,
    ];

    // ALL_ROM_INFOS: FULL_ROM_INFOS copied first, then PARTIAL_ROM_INFOS
    // (upstream memcpy order, ROMInfo.cpp lines 157-158).
    allRomInfos = [...fullRomInfos, ...partialRomInfos];

    // Compatible-ROM lists per machine configuration (upstream order).
    final mt32V104Roms = [
      ctrlMt32V104,
      pcmMt32,
      ctrlMt32V104A,
      ctrlMt32V104B,
      pcmMt32L,
      pcmMt32H,
    ];
    final mt32V105Roms = [
      ctrlMt32V105,
      pcmMt32,
      ctrlMt32V105A,
      ctrlMt32V105B,
      pcmMt32L,
      pcmMt32H,
    ];
    final mt32V106Roms = [
      ctrlMt32V106,
      pcmMt32,
      ctrlMt32V106A,
      ctrlMt32V106B,
      pcmMt32L,
      pcmMt32H,
    ];
    final mt32V107Roms = [
      ctrlMt32V107,
      pcmMt32,
      ctrlMt32V107A,
      ctrlMt32V107B,
      pcmMt32L,
      pcmMt32H,
    ];
    final mt32BluerRoms = [
      ctrlMt32Bluer,
      pcmMt32,
      ctrlMt32BluerA,
      ctrlMt32BluerB,
      pcmMt32L,
      pcmMt32H,
    ];
    final mt32V203Roms = [ctrlMt32V203, pcmMt32, pcmMt32L, pcmMt32H];
    final mt32V204Roms = [ctrlMt32V204, pcmMt32, pcmMt32L, pcmMt32H];
    final mt32V206Roms = [ctrlMt32V206, pcmMt32, pcmMt32L, pcmMt32H];
    final mt32V207Roms = [ctrlMt32V207, pcmMt32, pcmMt32L, pcmMt32H];
    final cm32lV100Roms = [ctrlCm32lV100, pcmCm32l, pcmCm32lL, pcmCm32lH];
    final cm32lV102Roms = [ctrlCm32lV102, pcmCm32l, pcmCm32lL, pcmCm32lH];
    final cm32lnV100Roms = [ctrlCm32lnV100, pcmCm32l];

    machineConfigurations = [
      MachineConfiguration(
        machineId: 'mt32_1_04',
        compatibleRomInfos: mt32V104Roms,
      ),
      MachineConfiguration(
        machineId: 'mt32_1_05',
        compatibleRomInfos: mt32V105Roms,
      ),
      MachineConfiguration(
        machineId: 'mt32_1_06',
        compatibleRomInfos: mt32V106Roms,
      ),
      MachineConfiguration(
        machineId: 'mt32_1_07',
        compatibleRomInfos: mt32V107Roms,
      ),
      MachineConfiguration(
        machineId: 'mt32_bluer',
        compatibleRomInfos: mt32BluerRoms,
      ),
      MachineConfiguration(
        machineId: 'mt32_2_03',
        compatibleRomInfos: mt32V203Roms,
      ),
      MachineConfiguration(
        machineId: 'mt32_2_04',
        compatibleRomInfos: mt32V204Roms,
      ),
      MachineConfiguration(
        machineId: 'mt32_2_06',
        compatibleRomInfos: mt32V206Roms,
      ),
      MachineConfiguration(
        machineId: 'mt32_2_07',
        compatibleRomInfos: mt32V207Roms,
      ),
      MachineConfiguration(
        machineId: 'cm32l_1_00',
        compatibleRomInfos: cm32lV100Roms,
      ),
      MachineConfiguration(
        machineId: 'cm32l_1_02',
        compatibleRomInfos: cm32lV102Roms,
      ),
      MachineConfiguration(
        machineId: 'cm32ln_1_00',
        compatibleRomInfos: cm32lnV100Roms,
      ),
    ];
  }
}

final _RomData _romData = _RomData();

/// All supported full ROMInfos, in upstream FULL_ROM_INFOS order
/// (mirrors `ROMInfo::getFullROMInfos`).
final List<RomInfo> fullRomInfos = _romData.fullRomInfos;

/// All supported partial ROMInfos, in upstream PARTIAL_ROM_INFOS order
/// (mirrors `ROMInfo::getPartialROMInfos`).
final List<RomInfo> partialRomInfos = _romData.partialRomInfos;

/// All supported (full and partial) ROMInfos: full entries first, then
/// partial entries (mirrors `ROMInfo::getAllROMInfos`).
final List<RomInfo> allRomInfos = _romData.allRomInfos;

/// All supported machine configurations, in upstream order (mirrors
/// `MachineConfiguration::getAllMachineConfigurations`).
final List<MachineConfiguration> allMachineConfigurations =
    _romData.machineConfigurations;
