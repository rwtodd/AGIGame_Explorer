/// Phase 5 A/B listening renders: one SCI game's sounds rendered
/// three ways from the same track data —
///   `game_soundN_mt32_dart.wav/.flac`  pure-Dart mt32emu_dart
///   `game_soundN_mt32_ffi.wav/.flac`   FFI libmt32emu (munt)
///   `game_soundN_opl2.wav/.flac`       opl2 package (AdLib path)
///
/// Both MT-32 renders go through the app's own SciMt32Driver +
/// SciMt32PcmSource (44.1 kHz), so the only difference is the synth
/// backend. Prints peak/RMS per render and the dart-vs-ffi sample
/// correlation. FLAC encoding uses the `flac` CLI when present.
///
/// Usage:
/// ```sh
/// MT32EMU_ROM_DIR=/path/to/roms dart run tool/render_mt32_ab.dart \
///   --game reference_games/police-quest-2 --out ab_listen \
///   [--sound 57 --sound 99] [--seconds 45] [--max-sounds 2]
/// ```
/// Without --sound, the longest parseable sounds are chosen.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_agigame/audio/midi/dart_mt32_session.dart';
import 'package:flutter_agigame/audio/midi/mt32_roms.dart';
import 'package:flutter_agigame/audio/midi/mt32_synth_session.dart';
import 'package:flutter_agigame/audio/midi/mt32emu_ffi.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_driver.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_pcm_source.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_patch.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_renderer.dart';
import 'package:flutter_agigame/audio/wav_encoder.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_parser.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';

const int _outRate = 44100;

SciMt32Patch _loadPatch(SciVolumeManager vol) {
  final entry = vol.resourceMap.find(SciResourceType.patch, 1);
  if (entry != null) {
    final bytes = vol.getResource(SciResourceType.patch, 1);
    final kind = SciMt32Patch.classify(bytes);
    if (kind != SciMt32PatchKind.mt32) {
      throw StateError('patch.001 classifies as $kind, not MT-32');
    }
    final base = vol.gameDirectory.split('/').last.toLowerCase();
    final swapped = base.contains('kings-quest-4') ||
        base.contains('lsl-2') ||
        vol.isEarlySci0;
    return SciMt32Patch.parse(bytes, lcdTextsSwapped: swapped);
  }
  for (final entity in Directory(vol.gameDirectory).listSync()) {
    if (entity is File &&
        entity.path.split('/').last.toLowerCase() == 'mt32.drv') {
      return SciMt32Patch.parseDriverData(entity.readAsBytesSync());
    }
  }
  throw StateError('no patch.001 / MT32.DRV in ${vol.gameDirectory}');
}

Int16List _renderMt32(
  SciMidiTrack track,
  SciMt32Patch patch,
  Mt32SynthSession synth,
  int seconds,
) {
  final driver = SciMt32Driver(patch: patch, sink: synth)..open();
  final source = SciMt32PcmSource(
    track,
    driver: driver,
    synth: synth,
    outputSampleRate: _outRate,
  );
  final frames = math.min(source.totalFrames!, seconds * _outRate);
  final out = Int16List(frames * 2);
  var done = 0;
  while (done < frames) {
    final view = Int16List.sublistView(out, done * 2);
    done += source.renderInto(view, frames - done);
  }
  source.dispose();
  return out;
}

({int peak, double rms}) _stats(Int16List s) {
  var peak = 0;
  var sum = 0.0;
  for (final v in s) {
    final a = v.abs();
    if (a > peak) peak = a;
    sum += v * v;
  }
  return (peak: peak, rms: s.isEmpty ? 0 : math.sqrt(sum / s.length));
}

double _correlation(Int16List a, Int16List b) {
  final n = math.min(a.length, b.length);
  double ma = 0, mb = 0;
  for (var i = 0; i < n; i++) {
    ma += a[i];
    mb += b[i];
  }
  ma /= n;
  mb /= n;
  double num = 0, da = 0, db = 0;
  for (var i = 0; i < n; i++) {
    final xa = a[i] - ma, xb = b[i] - mb;
    num += xa * xb;
    da += xa * xa;
    db += xb * xb;
  }
  return (da == 0 || db == 0) ? 0 : num / math.sqrt(da * db);
}

Future<void> _writeAudio(
  Directory outDir,
  String base,
  Int16List pcm,
  int sampleRate,
  int channels,
  bool flacAvailable,
) async {
  final wav = File('${outDir.path}/$base.wav');
  wav.writeAsBytesSync(WavEncoder.encode(
    samples: pcm,
    sampleRate: sampleRate,
    numChannels: channels,
  ));
  if (flacAvailable) {
    final r = await Process.run('flac', [
      '-f',
      '-s',
      '-o',
      '${outDir.path}/$base.flac',
      wav.path,
    ]);
    if (r.exitCode != 0) {
      stderr.writeln('flac failed for $base: ${r.stderr}');
    }
  }
}

Future<void> main(List<String> args) async {
  String? game;
  var outPath = 'ab_listen';
  var seconds = 45;
  var maxSounds = 2;
  final soundIds = <int>[];
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--game':
        game = args[++i];
      case '--out':
        outPath = args[++i];
      case '--sound':
        soundIds.add(int.parse(args[++i]));
      case '--seconds':
        seconds = int.parse(args[++i]);
      case '--max-sounds':
        maxSounds = int.parse(args[++i]);
      default:
        stderr.writeln('unknown argument: ${args[i]}');
        exit(2);
    }
  }
  if (game == null) {
    stderr.writeln('--game <dir> is required');
    exit(2);
  }
  final outDir = Directory(outPath)..createSync(recursive: true);
  final gameName = game.split('/').last;

  final romDir = Platform.environment['MT32EMU_ROM_DIR'];
  final roms = findMt32Roms(configuredDir: romDir ?? '');
  if (roms == null) {
    stderr.writeln('MT-32 ROMs not found (set MT32EMU_ROM_DIR)');
    exit(1);
  }
  final flacOk = (await Process.run('which', ['flac'])).exitCode == 0;
  stdout.writeln('ROMs: ${roms.controlPath}, ${roms.pcmPath}');
  stdout.writeln('flac CLI: ${flacOk ? 'found' : 'missing (WAV only)'}');

  final vol = SciVolumeManager.fromDirectory(game);
  final patch = _loadPatch(vol);
  final bank = sciLoadAdlibBank(vol).bank;

  // Parse candidate sounds.
  final entries =
      vol.resourceMap.entriesForType(SciResourceType.sound);
  final tracks = <int, SciMidiTrack>{};
  for (final e in entries) {
    try {
      tracks[e.id.number] = SciMidiParser.parse(
        vol.getResource(SciResourceType.sound, e.id.number),
        headerSize: SciMidiParser.headerLate,
      );
    } catch (_) {
      // Unparseable sounds are not A/B material.
    }
  }
  final chosen = soundIds.isNotEmpty
      ? soundIds
      : (tracks.entries.toList()
            ..sort((a, b) => b.value.totalTicks.compareTo(a.value.totalTicks)))
          .take(maxSounds)
          .map((e) => e.key)
          .toList();
  stdout.writeln('sounds: $chosen');

  for (final id in chosen) {
    final track = tracks[id];
    if (track == null) {
      stderr.writeln('sound $id did not parse; skipping');
      continue;
    }
    final base = '${gameName}_sound$id';
    stdout.writeln('--- sound $id (${track.totalTicks} ticks) ---');

    final dartSynth = DartMt32Session.open(
      controlRomPath: roms.controlPath,
      pcmRomPath: roms.pcmPath,
    );
    final dartPcm = _renderMt32(track, patch, dartSynth, seconds);
    dartSynth.dispose();
    await _writeAudio(outDir, '${base}_mt32_dart', dartPcm, _outRate, 2,
        flacOk);
    var st = _stats(dartPcm);
    stdout.writeln('  dart: peak=${st.peak} rms=${st.rms.toStringAsFixed(1)} '
        '(${(dartPcm.length / 2 / _outRate).toStringAsFixed(1)}s)');

    Mt32EmuSynth? ffiSynth;
    try {
      ffiSynth = Mt32EmuSynth.open(
        bindings: Mt32EmuLibrary.load(),
        controlRomPath: roms.controlPath,
        pcmRomPath: roms.pcmPath,
      );
      final ffiPcm = _renderMt32(track, patch, ffiSynth, seconds);
      ffiSynth.dispose();
      await _writeAudio(
          outDir, '${base}_mt32_ffi', ffiPcm, _outRate, 2, flacOk);
      st = _stats(ffiPcm);
      stdout.writeln('  ffi : peak=${st.peak} '
          'rms=${st.rms.toStringAsFixed(1)}, '
          'dart-vs-ffi correlation='
          '${_correlation(dartPcm, ffiPcm).toStringAsFixed(5)}');
    } catch (e) {
      ffiSynth?.dispose();
      stderr.writeln('  ffi render unavailable: $e');
    }

    if (bank != null) {
      final opl = sciAdLibRenderTrack(track, bank,
          maxTicks: seconds * 60);
      await _writeAudio(outDir, '${base}_opl2', opl.pcm, opl.sampleRate,
          opl.channels, flacOk);
      st = _stats(opl.pcm);
      stdout.writeln('  opl2: peak=${st.peak} rms=${st.rms.toStringAsFixed(1)}');
    } else {
      stderr.writeln('  no AdLib bank; OPL2 render skipped');
    }
  }
  vol.close();
  stdout.writeln('done -> $outPath');
}
