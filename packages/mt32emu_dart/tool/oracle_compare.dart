// Copyright (C) 2026 Richard Todd
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Lesser General Public License as published by
// the Free Software Foundation, either version 2.1 of the License, or
// (at your option) any later version.
//
// Oracle comparison CLI (Phase 2). Renders the synthetic scripts
// through backend instances and reports differential metrics.
//
// ORACLE NONDETERMINISM (found in Phase 2): munt's TVP::nextPitch
// calls libc rand() for timer jitter (TVP.cpp, unseeded), so two
// renders in ONE process diverge as the global rand() sequence
// advances. Renders in FRESH processes are bit-identical. The
// identity gate therefore compares `--render` outputs across
// processes; the default in-process compare only measures the
// oracle noise floor that later Dart-vs-FFI tolerances must exceed
// to be meaningful. The Dart port will use a per-instance seeded
// PRNG for the same jitter (recorded deviation).
//
// Usage:
//   MT32EMU_LIBRARY=... MT32EMU_ROM_DIR=... \
//     dart run tool/oracle_compare.dart [--script single|combined]
//     dart run tool/oracle_compare.dart --render single out.raw
// Library default: <workspace>/build/mt32emu/libmt32emu.dylib.
// ROMs: CM32L pair preferred, then MT32 pair, case-insensitive.

import 'dart:io';
import 'dart:typed_data';

import 'ffi_mt32_renderer.dart';
import 'mt32_script.dart';
import 'pcm_metrics.dart';

/// Resolved oracle inputs (library + ROM paths), or null when absent.
({String libraryPath, String controlRom, String pcmRom})? resolveOracle() {
  final env = Platform.environment;
  final libName = Platform.isWindows ? 'mt32emu.dll' : 'libmt32emu.dylib';
  final libCandidates = <String?>[
    env['MT32EMU_LIBRARY'],
    '../../build/mt32emu/$libName',
    'build/mt32emu/$libName',
  ];
  String? libraryPath;
  for (final c in libCandidates) {
    if (c != null && File(c).existsSync()) {
      libraryPath = c;
      break;
    }
  }
  final romDir = env['MT32EMU_ROM_DIR'];
  if (libraryPath == null || romDir == null) return null;
  final dir = Directory(romDir);
  if (!dir.existsSync()) return null;
  String? find(String wanted) {
    for (final f in dir.listSync().whereType<File>()) {
      if (f.uri.pathSegments.last.toUpperCase() == wanted) return f.path;
    }
    return null;
  }

  for (final prefix in ['CM32L', 'MT32']) {
    final control = find('${prefix}_CONTROL.ROM');
    final pcm = find('${prefix}_PCM.ROM');
    if (control != null && pcm != null) {
      return (libraryPath: libraryPath, controlRom: control, pcmRom: pcm);
    }
  }
  return null;
}

/// Renders [script] through a fresh FFI renderer.
Int16List renderFfi(Mt32Script script) {
  final oracle = resolveOracle();
  if (oracle == null) {
    throw StateError(
      'oracle unavailable: set MT32EMU_LIBRARY and MT32EMU_ROM_DIR',
    );
  }
  final renderer = FfiMt32Renderer.open(
    libraryPath: oracle.libraryPath,
    controlRomPath: oracle.controlRom,
    pcmRomPath: oracle.pcmRom,
  );
  try {
    if (renderer.nativeSampleRate != 32000) {
      throw StateError('unexpected native rate ${renderer.nativeSampleRate}');
    }
    return script.renderWith(renderer);
  } finally {
    renderer.dispose();
  }
}

/// Renders [script] through two independent FFI instances and
/// compares them (Phase 2 identity gate).
PcmComparison compareFfiVsFfi(Mt32Script script) {
  final a = renderFfi(script);
  final b = renderFfi(script);
  return comparePcm(a, b);
}

Mt32Script _scriptByName(String name) => switch (name) {
  'single' => singleNoteScript(),
  'combined' => combinedScript(),
  _ => throw ArgumentError('unknown script: $name'),
};

void main(List<String> args) {
  if (resolveOracle() == null) {
    stderr.writeln(
      'oracle unavailable: set MT32EMU_LIBRARY (or build the library) '
      'and MT32EMU_ROM_DIR (user-supplied ROMs)',
    );
    exitCode = 2;
    return;
  }
  if (args.contains('--render')) {
    final i = args.indexOf('--render');
    final pcm = renderFfi(_scriptByName(args[i + 1]));
    File(args[i + 2]).writeAsBytesSync(
      pcm.buffer.asUint8List(pcm.offsetInBytes, pcm.lengthInBytes),
    );
    stdout.writeln(
      'peak=${pcmPeakAbs(pcm)} '
      'rms=${pcmRms(pcm).toStringAsFixed(2)} frames=${pcm.length ~/ 2}',
    );
    return;
  }
  final which = args.contains('--script')
      ? args[args.indexOf('--script') + 1]
      : 'both';
  final scripts = <String, Mt32Script>{
    if (which == 'single' || which == 'both') 'single': singleNoteScript(),
    if (which == 'combined' || which == 'both') 'combined': combinedScript(),
  };
  var ok = true;
  scripts.forEach((name, script) {
    final cmp = compareFfiVsFfi(script);
    final ref = renderFfi(script);
    stdout.writeln('[$name] ffi-vs-ffi in-process noise floor: $cmp');
    stdout.writeln(
      '[$name] reference: peak=${pcmPeakAbs(ref)} '
      'rms=${pcmRms(ref).toStringAsFixed(2)}',
    );
    // Sanity only: audible and highly correlated. Exact identity is
    // gated cross-process (see header comment).
    if (pcmPeakAbs(ref) == 0 || cmp.correlation < 0.95) ok = false;
  });
  exitCode = ok ? 0 : 1;
}
