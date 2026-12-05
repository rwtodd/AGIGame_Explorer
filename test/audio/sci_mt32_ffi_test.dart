// MT-32 M2 FFI spike tests.
//
// Dev-local discovery (NOT the M3 product path): the dylib is found via
// MT32EMU_LIBRARY else build/mt32emu/libmt32emu.dylib relative to the repo
// root (flutter test runs with CWD=repo root). ROMs are found via
// MT32EMU_ROM_DIR else the dev-machine conventional dir /Users/rtodd/gog/extras
// (holding CM32L_CONTROL.ROM + CM32L_PCM.ROM). Every test SKIPS (never
// fails) when the dylib, the ROMs, or reference_games are absent.

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/midi/mt32emu_ffi.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_driver.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_sysex.dart';
import 'package:flutter_agigame/audio/wav_encoder.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_parser.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';

import '../support/reference_games.dart';

const int _kNativeRate = 32000;

/// Env MT32EMU_LIBRARY else repo-relative build output.
String? _locateLibrary() {
  final env = Platform.environment['MT32EMU_LIBRARY'];
  if (env != null && env.isNotEmpty && File(env).existsSync()) return env;
  final candidate = 'build/mt32emu/libmt32emu.dylib';
  if (File(candidate).existsSync()) return candidate;
  return null;
}

/// Env MT32EMU_ROM_DIR else dev-local conventional dirs (incl. the
/// dev-machine /Users/rtodd/gog/extras). M3 uses settings instead.
List<String> _romDirCandidates() {
  final env = Platform.environment['MT32EMU_ROM_DIR'];
  return <String>[
    if (env != null && env.isNotEmpty) env,
    '/Users/rtodd/gog/extras',
  ];
}

String? _locateRom(String filename) {
  for (final dir in _romDirCandidates()) {
    final path = '$dir/$filename';
    if (File(path).existsSync()) return path;
  }
  return null;
}

bool _skipIfNoLibrary() {
  if (_locateLibrary() != null) return false;
  markTestSkipped('mt32emu dylib not found (run tool/build_mt32emu.sh)');
  return true;
}

bool _skipIfNoRoms() {
  if (_locateRom('CM32L_CONTROL.ROM') != null &&
      _locateRom('CM32L_PCM.ROM') != null) {
    return false;
  }
  markTestSkipped('MT-32 ROMs not found (MT32EMU_ROM_DIR or /Users/rtodd/gog/extras)');
  return true;
}

Mt32EmuSynth _openSynth() {
  final bindings = Mt32EmuLibrary.load(libraryPath: _locateLibrary());
  return Mt32EmuSynth.open(
    bindings: bindings,
    controlRomPath: _locateRom('CM32L_CONTROL.ROM'),
    pcmRomPath: _locateRom('CM32L_PCM.ROM'),
  );
}

int _peak(Int16List samples) {
  var peak = 0;
  for (final s in samples) {
    final a = s.abs();
    if (a > peak) peak = a;
  }
  return peak;
}

double _rms(Int16List samples) {
  if (samples.isEmpty) return 0;
  var sum = 0.0;
  for (final s in samples) {
    sum += s * s;
  }
  return sqrt(sum / samples.length);
}

void main() {
  group('Mt32EmuSynth (M2 FFI spike)', () {
    test('opens with CM32L ROMs and renders silence', () {
      if (_skipIfNoLibrary()) return;
      if (_skipIfNoRoms()) return;
      final synth = _openSynth();
      addTearDown(synth.dispose);
      expect(synth.nativeSampleRate, _kNativeRate);
      final out = Int16List(_kNativeRate * 2);
      synth.renderInt16(out, _kNativeRate);
      final peak = _peak(out);
      // ignore: avoid_print
      print('silence peak=$peak');
      expect(peak, lessThan(4));
    });

    test('plays a note: non-silent finite samples, tail decays', () {
      if (_skipIfNoLibrary()) return;
      if (_skipIfNoRoms()) return;
      final synth = _openSynth();
      addTearDown(synth.dispose);

      // Assign MIDI ch 0 -> part 1 (no patch loaded in this bare synth):
      // unassigned channels produce no sound, like the real hardware.
      synth.sendSysEx(SciMt32SysExMessage(
        kSciMt32AddrPartAssignment,
        Uint8List.fromList([0, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10]),
      ).toBytes());
      synth.sendShortMessage(0xC0, 0, -1); // program 0, ch 0
      synth.sendShortMessage(0x90, 69, 100); // note A4 vel 100
      final early = Int16List(16000 * 2); // 0.5 s
      synth.renderInt16(early, 16000);
      final earlyPeak = _peak(early);
      // ignore: avoid_print
      print('note early peak=$earlyPeak rms=${_rms(early)}');
      expect(earlyPeak, greaterThan(1000));

      synth.sendShortMessage(0x80, 69, 0); // note off
      final tail = Int16List(16000 * 2);
      synth.renderInt16(tail, 16000);
      final earlyRms = _rms(early);
      final tailRms = _rms(tail);
      // ignore: avoid_print
      print('note tail rms=$tailRms (early rms=$earlyRms)');
      expect(tailRms, lessThan(earlyRms));
    });

    test('dispose is idempotent; use-after-dispose throws', () {
      if (_skipIfNoLibrary()) return;
      if (_skipIfNoRoms()) return;
      final synth = _openSynth();
      synth.dispose();
      synth.dispose();
      expect(() => synth.sendShortMessage(0x90, 69, 100), throwsStateError);
      expect(() => synth.renderInt16(Int16List(8), 4), throwsStateError);
    });

    test('bad ROM path throws Mt32EmuUnavailableException', () {
      if (_skipIfNoLibrary()) return;
      final bindings = Mt32EmuLibrary.load(libraryPath: _locateLibrary());
      expect(
        () => Mt32EmuSynth.open(
          bindings: bindings,
          controlRomPath: '/nonexistent/CONTROL.ROM',
          pcmRomPath: '/nonexistent/PCM.ROM',
        ),
        throwsA(isA<Mt32EmuUnavailableException>()),
      );
    });

    test('missing library throws Mt32EmuUnavailableException with candidates',
        () {
      expect(
        () => Mt32EmuLibrary.load(
            libraryPath: '/nonexistent/libmt32emu.dylib'),
        throwsA(isA<Mt32EmuUnavailableException>()
            .having((e) => e.candidates.length, 'candidates', 1)),
      );
    });
  });

  group('PQ2 offline render (M2 gate)', () {
    test('title track renders non-silent finite WAV at 32000 Hz', () {
      if (_skipIfNoLibrary()) return;
      if (_skipIfNoRoms()) return;
      if (skipIfReferenceGameMissing('police-quest-2')) return;

      final volumes =
          SciVolumeManager.fromDirectory(referenceGamePath('police-quest-2'));
      final patchBytes = volumes.getResource(SciResourceType.patch, 1);
      final patch = SciMt32Patch.parse(patchBytes);

      // Pick the first sound whose events contain >100 noteOns under the
      // MT-32 channel mask (the title track; PQ2 has no single canonical
      // number the spike relies on).
      SciMidiTrack? title;
      for (final entry
          in volumes.resourceMap.entriesForType(SciResourceType.sound)) {
        final bytes = volumes.getResourceById(entry.id);
        final track = SciMidiParser.parse(bytes);
        final noteOns = track
            .eventsFor(SciMidiDevice.mt32)
            .where((e) => e.kind == SciMidiEventKind.noteOn)
            .length;
        if (noteOns > 100) {
          title = track;
          break;
        }
      }
      if (title == null) {
        markTestSkipped('no PQ2 sound with >100 MT-32 noteOns found');
        return;
      }
      final track = title;

      final synth = _openSynth();
      final driver = SciMt32Driver(patch: patch, sink: synth);
      driver.open();
      driver.initTrack(track);

      final mask = track.channelMaskFor(SciMidiDevice.mt32);
      final events = track.events
          .where((e) => e.channel < 0 || mask.contains(e.channel))
          .toList(growable: false);
      final totalFrames = (track.totalTicks * _kNativeRate / 60).round() +
          _kNativeRate; // +1 s tail
      final pcm = <int>[];
      final block = 1024;
      Int16List blockOut = Int16List(block * 2);
      var frame = 0;
      var eventIndex = 0;
      while (frame < totalFrames) {
        final step = min(block, totalFrames - frame);
        if (step != block) {
          blockOut = Int16List(step * 2);
        }
        while (eventIndex < events.length &&
            (events[eventIndex].tick * _kNativeRate / 60).round() <= frame) {
          driver.handleEvent(events[eventIndex]);
          eventIndex++;
        }
        synth.renderInt16(blockOut, step);
        pcm.addAll(blockOut);
        frame += step;
      }
      driver.allNotesOff();
      synth.dispose();

      final samples = Int16List.fromList(pcm);
      final bytes = WavEncoder.encode(samples: samples, sampleRate: _kNativeRate);
      final tmpDir = Directory.systemTemp.createTempSync('mt32_pq2_');
      try {
        final wavFile = File('${tmpDir.path}/pq2_title_32k.wav');
        wavFile.writeAsBytesSync(bytes);
        expect(wavFile.lengthSync(), greaterThan(0));
      } finally {
        tmpDir.deleteSync(recursive: true);
      }

      final peak = _peak(samples);
      final rms = _rms(samples);
      var clipped = 0;
      for (final s in samples) {
        if (s.abs() >= 32767) clipped++;
      }
      final clippedFraction = samples.isEmpty ? 0.0 : clipped / samples.length;
      final durationSec = samples.length / 2 / _kNativeRate;
      // ignore: avoid_print
      print('PQ2 render: ticks=${track.totalTicks} duration=${durationSec.toStringAsFixed(2)}s '
          'peak=$peak rms=${rms.toStringAsFixed(1)} clippedFrac=${clippedFraction.toStringAsFixed(4)}');
      expect(peak, greaterThan(1000));
      expect(rms, greaterThan(100));
      expect(clippedFraction, lessThan(0.01));
    }, timeout: const Timeout(Duration(seconds: 60)));
  });
}
