// MT-32 ROM discovery (Stage M3, kernel-side helper).
//
// Scans candidate directories in order and returns the first usable
// ROM pair (control + PCM). A pair matches by case-insensitive
// filename: (CM32L_CONTROL.ROM + CM32L_PCM.ROM) or
// (MT32_CONTROL.ROM + MT32_PCM.ROM), and both files must have the
// agreed plausible sizes (control exactly 64 KiB, PCM 512 KiB or
// 1024 KiB; the observed CM32L pair is 65536/1048576). Any other
// size rejects the pair.
//
// Directory order: [configuredDir] (the settings value, when
// non-empty), env MT32EMU_ROM_DIR (desktop only — [Platform.environment]
// throws on web, so this file is only used on desktop; the guard is
// kept for safety), then [gameDirectory]. The first directory with a
// valid pair wins.
//
// This file never reads ROM contents (only names and sizes), and
// never opens a synth: size validation here, plus Munt's own ROM
// identification at open time, is the full gate.

import 'dart:io';

/// The agreed plausible sizes for a usable MT-32 ROM set.
const int kMt32ControlRomSize = 64 * 1024;
const Set<int> kMt32PcmRomSizes = {512 * 1024, 1024 * 1024};

/// One usable MT-32 ROM set.
final class Mt32RomSet {
  /// Absolute path of the control ROM.
  final String controlPath;

  /// Absolute path of the PCM ROM.
  final String pcmPath;

  /// Human label for UI: 'CM32L' or 'MT32'.
  final String label;

  const Mt32RomSet({
    required this.controlPath,
    required this.pcmPath,
    required this.label,
  });
}

String _lower(String s) => s.toLowerCase();

/// Finds a usable MT-32 ROM pair, or null when none exists.
///
/// [configuredDir]: the settings-configured ROM directory (empty
/// string means "not configured").
/// [gameDirectory]: the game directory (last resort); null or empty
/// is skipped.
Mt32RomSet? findMt32Roms({
  required String configuredDir,
  String? gameDirectory,
}) {
  final dirs = <String>[];
  if (configuredDir.isNotEmpty) dirs.add(configuredDir);
  try {
    final env = Platform.environment['MT32EMU_ROM_DIR'];
    if (env != null && env.isNotEmpty) dirs.add(env);
  } catch (_) {
    // Platform.environment throws on web; discovery is desktop-only.
  }
  if (gameDirectory != null && gameDirectory.isNotEmpty) {
    dirs.add(gameDirectory);
  }
  for (final dir in dirs) {
    final found = _scanDir(dir);
    if (found != null) return found;
  }
  return null;
}

/// Scans one directory for a valid (control, PCM) pair, or null.
Mt32RomSet? _scanDir(String dirPath) {
  final dir = Directory(dirPath);
  if (!dir.existsSync()) return null;
  final List<FileSystemEntity> entities;
  try {
    entities = dir.listSync();
  } catch (_) {
    return null;
  }
  String? cm32lControl;
  String? cm32lPcm;
  String? mt32Control;
  String? mt32Pcm;
  for (final entity in entities) {
    if (entity is! File) continue;
    final name = _lower(entity.path.split('/').last);
    if (name == 'cm32l_control.rom') {
      cm32lControl = entity.path;
    } else if (name == 'cm32l_pcm.rom') {
      cm32lPcm = entity.path;
    } else if (name == 'mt32_control.rom') {
      mt32Control = entity.path;
    } else if (name == 'mt32_pcm.rom') {
      mt32Pcm = entity.path;
    }
  }
  if (cm32lControl != null && cm32lPcm != null) {
    if (_validSizeSingle(cm32lControl, kMt32ControlRomSize) &&
        _validSize(cm32lPcm, kMt32PcmRomSizes)) {
      return Mt32RomSet(controlPath: cm32lControl, pcmPath: cm32lPcm, label: 'CM32L');
    }
  }
  if (mt32Control != null && mt32Pcm != null) {
    if (_validSizeSingle(mt32Control, kMt32ControlRomSize) &&
        _validSize(mt32Pcm, kMt32PcmRomSizes)) {
      return Mt32RomSet(controlPath: mt32Control, pcmPath: mt32Pcm, label: 'MT32');
    }
  }
  return null;
}

bool _validSize(String path, Set<int> expected) {
  try {
    return expected.contains(File(path).lengthSync());
  } catch (_) {
    return false;
  }
}

bool _validSizeSingle(String path, int size) => _validSize(path, {size});
