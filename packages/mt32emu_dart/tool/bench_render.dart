// Copyright (C) 2026 Richard Todd
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Lesser General Public License as published by
// the Free Software Foundation, either version 2.1 of the License, or
// (at your option) any later version.
//
// Render-throughput benchmark for the Phase 4 / 4.5 feasibility
// gates. Sustains heavy polyphony (rotating note-ons across all 8
// melodic parts, reverb on) and reports render speed as a multiple
// of realtime. ROM-gated via MT32EMU_ROM_DIR like the oracle tools.
//
// Usage:
//   MT32EMU_ROM_DIR=... dart run tool/bench_render.dart [seconds]
//   (compile with `dart compile exe` for AOT numbers)

import 'dart:io';
import 'dart:typed_data';

import 'package:mt32emu_dart/mt32emu_dart.dart';

int pack(int status, int d1, [int d2 = 0]) =>
    (status & 0xFF) | ((d1 & 0x7F) << 8) | ((d2 & 0x7F) << 16);

void main(List<String> args) {
  final seconds = args.isNotEmpty ? int.parse(args[0]) : 20;
  // Optional mode: digital (default), coarse, accurate, oversampled,
  // float (float renderer, digital-only), src44100 (float + SRC).
  final mode = args.length > 1 ? args[1] : 'digital';
  final romDir = Platform.environment['MT32EMU_ROM_DIR'];
  if (romDir == null) {
    stderr.writeln('set MT32EMU_ROM_DIR to a directory with MT-32/CM-32L ROMs');
    exitCode = 2;
    return;
  }
  String find(String wanted) {
    for (final f in Directory(romDir).listSync().whereType<File>()) {
      if (f.uri.pathSegments.last.toUpperCase() == wanted) return f.path;
    }
    throw StateError('$wanted not found in $romDir');
  }

  String? control, pcm;
  for (final prefix in ['CM32L', 'MT32']) {
    try {
      control = find('${prefix}_CONTROL.ROM');
      pcm = find('${prefix}_PCM.ROM');
      break;
    } on StateError {
      control = null;
    }
  }
  if (control == null) {
    stderr.writeln('no ROM pair in $romDir');
    exitCode = 2;
    return;
  }

  final analogMode = switch (mode) {
    'coarse' => AnalogOutputMode.coarse,
    'accurate' => AnalogOutputMode.accurate,
    'oversampled' => AnalogOutputMode.oversampled,
    _ => AnalogOutputMode.digitalOnly,
  };
  final synth = Mt32Synth.fromRomBytes(
    controlRomBytes: File(control).readAsBytesSync(),
    pcmRomBytes: File(pcm!).readAsBytesSync(),
    analogOutputMode: analogMode,
    floatRenderer: mode == 'float' || mode == 'src44100',
    outputSampleRate: mode == 'src44100' ? 44100 : 0,
  );
  final rate = synth.actualOutputSampleRate;

  // Assign varied factory programs to channels 2..9 (factory parts).
  const programs = [0, 5, 11, 24, 33, 45, 60, 88];
  for (var ch = 0; ch < 8; ch++) {
    synth.sendShortMessage(pack(0xC1 + ch, programs[ch]));
    synth.sendShortMessage(pack(0xB1 + ch, 7, 110));
    synth.sendShortMessage(pack(0xB1 + ch, 64, 127)); // sustain on
  }

  final totalFrames = seconds * rate;
  final block = Int16List(1024 * 2);
  var rendered = 0;
  var noteCursor = 0;
  var peak = 0;
  final sw = Stopwatch()..start();
  while (rendered < totalFrames) {
    // Every 100 ms of audio, fire 4 fresh notes on rotating
    // channels so envelopes keep most partials busy.
    if (rendered % (rate ~/ 10) < 1024) {
      for (var n = 0; n < 4; n++) {
        final ch = 1 + (noteCursor % 8);
        final key = 36 + (noteCursor * 7) % 60;
        synth.sendShortMessage(pack(0x90 | ch, key, 100));
        noteCursor++;
      }
    }
    synth.render(block, 1024);
    for (final s in block) {
      final a = s.abs();
      if (a > peak) peak = a;
    }
    rendered += 1024;
  }
  sw.stop();
  final audioSeconds = totalFrames / rate;
  final wallSeconds = sw.elapsedMicroseconds / 1e6;
  stdout.writeln(
    '[$mode @ $rate Hz] rendered ${audioSeconds.toStringAsFixed(1)}s audio in '
    '${wallSeconds.toStringAsFixed(3)}s wall = '
    '${(audioSeconds / wallSeconds).toStringAsFixed(1)}x realtime, '
    'peak=$peak, dropped=${synth.droppedMessageCount}, '
    'activePartials@end=${synth.activePartialCount}',
  );
  synth.dispose();
}
