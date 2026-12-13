// MT-32 M3 streaming source tests: SciMt32PcmSource over a real
// Munt session.
//
// Discovery mirrors the M2 FFI test: dylib via MT32EMU_LIBRARY else
// build/mt32emu/libmt32emu.dylib (relative to repo root — flutter
// test CWD), ROMs via MT32EMU_ROM_DIR else /Users/rtodd/gog/extras
// (CM32L_CONTROL.ROM + CM32L_PCM.ROM). Every synth test SKIPS (never
// fails) when the dylib or ROMs are absent; never opens a synth with
// dummy ROMs.
//
// The track/patch fixtures are synthetic and duplicated here (the M1
// driver-test builders are not exported — small duplication per the
// M3 brief): a 2-timbre patch in the M0 shape and a late-header
// track on MT-32 channel 1 with CC7 (so master volume is audible:
// the driver scales CC7 by master volume, 0 -> silent).

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/midi/mt32_roms.dart';
import 'package:flutter_agigame/audio/midi/mt32_synth_session.dart';
import 'package:flutter_agigame/audio/midi/mt32emu_ffi.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_driver.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_pcm_source.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';

const int _kOutRate = 44100;
const int _kTailTicks = 30;
const int _kTotalTicks = 120;

// --- discovery (mirrors sci_mt32_ffi_test.dart) ---

String? _locateLibrary() {
  final env = Platform.environment['MT32EMU_LIBRARY'];
  if (env != null && env.isNotEmpty && File(env).existsSync()) return env;
  final candidate = 'build/mt32emu/libmt32emu.dylib';
  if (File(candidate).existsSync()) return candidate;
  return null;
}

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

/// Session driver for one synth: the patch dump runs EXACTLY ONCE
/// here (mirroring the kernel session). Tests sharing a synth
/// across sources share this driver; tests with two synths build
/// one driver per synth (each synth gets exactly one dump).
SciMt32Driver _openDriver(Mt32EmuSynth synth, [SciMt32Patch? patch]) {
  final driver =
      SciMt32Driver(patch: patch ?? makePatch(), sink: synth)..open();
  return driver;
}

/// Convenience: session driver + source in one call.
SciMt32PcmSource _makeSource(Mt32EmuSynth synth, SciMidiTrack track,
    {int masterVolume = 15}) {
  return SciMt32PcmSource(track,
      driver: _openDriver(synth), synth: synth, masterVolume: masterVolume);
}

/// Delegating sink wrapping a real synth, counting sendSysExNow
/// calls (the patch dump) so the regression test can prove the
/// dump happened exactly once across construct + reset + a second
/// source on the same driver.
final class CountingSink implements SciMt32MessageSink {
  final Mt32EmuSynth synth;
  int nowCount = 0;
  int queuedCount = 0;
  CountingSink(this.synth);

  @override
  void sendShortMessage(int status, int data1, int data2) =>
      synth.sendShortMessage(status, data1, data2);

  @override
  void sendSysEx(Uint8List bytes) {
    queuedCount++;
    synth.sendSysEx(bytes);
  }

  @override
  void sendSysExNow(Uint8List bytes) {
    nowCount++;
    synth.sendSysExNow(bytes);
  }
}

// --- fixtures (synthetic; mirrors M1 driver-test builders) ---

SciMt32Patch makePatch({int reverbIndex = 3}) {
  const timbres = 2;
  final size = kSciMt32HeaderSize + kSciMt32TimbreRecordSize * timbres;
  final buf = Uint8List(size);
  buf[60] = 42;
  buf[61] = 0;
  buf[62] = reverbIndex & 0xFF;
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
  buf[491] = timbres;
  for (var t = 0; t < timbres; t++) {
    for (var k = 0; k < kSciMt32TimbreRecordSize; k++) {
      buf[492 + 246 * t + k] = (t * 7 + k) & 0xFF;
    }
  }
  return SciMt32Patch.parse(buf);
}

SciMidiEvent _ev(int tick, SciMidiEventKind kind, int channel, int status,
    int data1, [int data2 = -1]) {
  return SciMidiEvent(
    tick: tick,
    kind: kind,
    channel: channel,
    status: status,
    data1: data1,
    data2: data2,
  );
}

SciMidiTrack makeTrack() {
  final channels = <SciMidiChannelInit>[];
  for (var i = 0; i < 16; i++) {
    final mask = i == 1 ? 0x01 : 0;
    channels.add(SciMidiChannelInit(
      channel: i,
      rawBytes: [0, mask],
      requestedVoices: 0,
      playMask: mask,
    ));
  }
  return SciMidiTrack(
    variant: SciMidiHeaderVariant.late,
    headerSize: 33,
    flagsByte: 0,
    soundFormat: SciMidiSoundFormat.sci0,
    hasDigitalSample: false,
    sampleFlagSetButNoData: false,
    sample: null,
    channels: channels,
    events: [
      // CC7 first so masterVolume 0 -> part volume 0 -> silence.
      _ev(0, SciMidiEventKind.controlChange, 1, 0xB1, 7, 127),
      _ev(0, SciMidiEventKind.programChange, 1, 0xC1, 0),
      _ev(30, SciMidiEventKind.noteOn, 1, 0x91, 60, 100),
      _ev(90, SciMidiEventKind.noteOff, 1, 0x81, 60, 0),
    ],
    cues: const [],
    loopTick: null,
    totalTicks: _kTotalTicks,
    hasEndOfTrack: false,
    isTruncated: false,
    truncatedTail: Uint8List(0),
  );
}

/// PQ2-sound-1-shaped rhythm-only track: channel 9 raw [128, 0]
/// (rhythm-enable in the voices byte, play mask 0), notes only on
/// channel 9. Regression fixture for the missing-percussion bug:
/// without wantsRhythm selection + voices-byte assignment this
/// rendered pure silence.
SciMidiTrack makeRhythmOnlyTrack() {
  final channels = <SciMidiChannelInit>[];
  for (var i = 0; i < 16; i++) {
    channels.add(SciMidiChannelInit(
      channel: i,
      rawBytes: i == 9 ? [128, 0] : [0, 0],
      requestedVoices: 0,
      playMask: 0,
    ));
  }
  return SciMidiTrack(
    variant: SciMidiHeaderVariant.late,
    headerSize: 33,
    flagsByte: 0,
    soundFormat: SciMidiSoundFormat.sci0,
    hasDigitalSample: false,
    sampleFlagSetButNoData: false,
    sample: null,
    channels: channels,
    events: [
      _ev(0, SciMidiEventKind.controlChange, 9, 0xB9, 7, 127),
      for (var t = 30; t < 120; t += 15) ...[
        _ev(t, SciMidiEventKind.noteOn, 9, 0x99, 36, 110),
        _ev(t + 7, SciMidiEventKind.noteOn, 9, 0x99, 42, 90),
      ],
    ],
    cues: const [],
    loopTick: null,
    totalTicks: _kTotalTicks,
    hasEndOfTrack: false,
    isTruncated: false,
    truncatedTail: Uint8List(0),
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

/// Asserts two renders are equivalent up to Munt's cross-instance
/// noise.
///
/// Bit-exactness across [Mt32EmuSynth] instances is NOT achievable:
/// measured on raw driver+render runs (no source/resampler
/// involved), two fresh instances differ on ~2% of samples by up to
/// 16 LSB (this repo's synthetic fixtures; recheck if fixtures
/// change). Everything else in the source must be exactly
/// split-independent (same structure/history discipline as
/// SciAdLibPcmSource); this tolerance exists solely for that
/// residual. Bound is generous (64) to stay stable: observed
/// maxDiff was 9-16.
void _expectEquivalent(Int16List a, Int16List b, {int maxDiff = 64}) {
  expect(b.length, a.length);
  var worst = 0;
  for (var i = 0; i < a.length; i++) {
    final d = (a[i] - b[i]).abs();
    if (d > worst) worst = d;
  }
  expect(worst, lessThanOrEqualTo(maxDiff));
  final ra = _rms(a);
  final rb = _rms(b);
  expect((ra - rb).abs(), lessThan(0.05 * (ra == 0 ? 1 : ra)));
}

/// Position-dependent fake synth for seek tests: every rendered
/// frame's value derives from a running counter, so forward-seek
/// equality is meaningful without ROMs. Native rate == the source's
/// default output rate (44100), keeping the resampler out.
final class CounterSynth implements Mt32SynthSession {
  int _frame = 0;

  @override
  int get nativeSampleRate => 44100;

  @override
  int get droppedMessageCount => 0;

  @override
  void sendShortMessage(int status, int data1, int data2) {}

  @override
  void sendSysEx(Uint8List bytes) {}

  @override
  void sendSysExNow(Uint8List bytes) {}

  @override
  void renderInt16(Int16List out, int frames) {
    for (var i = 0; i < frames; i++) {
      final v = ((_frame * 7919) % 40001) - 20000;
      out[i * 2] = v;
      out[i * 2 + 1] = -v;
      _frame++;
    }
  }

  @override
  void dispose() {}
}

/// Renders [frames] frames from [source] in blocks of [block].
Int16List _render(SciMt32PcmSource source, int frames, int block) {
  final out = Int16List(frames * 2);
  var done = 0;
  final chunk = Int16List(block * 2);
  while (done < frames) {
    final step = frames - done < block ? frames - done : block;
    final got = source.renderInto(chunk, step);
    out.setRange(done * 2, (done + got) * 2, chunk);
    done += got;
    if (got == 0) break;
  }
  return out;
}

void main() {
  group('SciMt32PcmSource (M3 streaming)', () {
    test('totalFrames is round((ticks+tail)*44100/60)', () {
      if (_skipIfNoLibrary()) return;
      if (_skipIfNoRoms()) return;
      final synth = _openSynth();
      addTearDown(synth.dispose);
      final source = _makeSource(synth, makeTrack());
      expect(source.totalFrames, (_kTotalTicks + _kTailTicks) * _kOutRate ~/ 60);
      expect(source.channels, 2);
      expect(source.sampleRate, _kOutRate);
    });

    test('renders non-silent after the first note (peak/rms reported)', () {
      if (_skipIfNoLibrary()) return;
      if (_skipIfNoRoms()) return;
      final synth = _openSynth();
      addTearDown(synth.dispose);
      expect(synth.nativeSampleRate, 32000);
      final source = _makeSource(synth, makeTrack());
      final total = source.totalFrames!;
      final out = _render(source, total, 8192);
      final peak = _peak(out);
      final rms = _rms(out);
      // ignore: avoid_print
      print('source full-render peak=$peak rms=${rms.toStringAsFixed(1)} '
          'frames=${out.length ~/ 2}');
      expect(peak, greaterThan(1000));
      expect(rms, greaterThan(10));
      expect(out.every((s) => s >= -32768 && s <= 32767), isTrue);
      expect(source.isFinished, isTrue);
      expect(source.renderInto(Int16List(16), 8), 0);
    });

    test('rhythm-only channel 9 (PQ2 shape) renders percussion', () {
      if (_skipIfNoLibrary()) return;
      if (_skipIfNoRoms()) return;
      final synth = _openSynth();
      addTearDown(synth.dispose);
      final source = _makeSource(synth, makeRhythmOnlyTrack());
      final out = _render(source, source.totalFrames!, 8192);
      final peak = _peak(out);
      // ignore: avoid_print
      print('rhythm-only render peak=$peak rms=${_rms(out).toStringAsFixed(1)}');
      expect(peak, greaterThan(200));
    });

    test('block-split determinism vs one-shot render', () {
      if (_skipIfNoLibrary()) return;
      if (_skipIfNoRoms()) return;
      final synthA = _openSynth();
      final synthB = _openSynth();
      addTearDown(synthA.dispose);
      addTearDown(synthB.dispose);
      final a = _makeSource(synthA, makeTrack());
      final b = _makeSource(synthB, makeTrack());
      final total = a.totalFrames!;
      final oneShot = _render(a, total, total);
      final split = _render(b, total, 137);
      expect(split.length, oneShot.length);
      // Exact up to Munt cross-instance noise (see _expectEquivalent).
      _expectEquivalent(split, oneShot);
      // Pre-note samples are silence and must match exactly.
      final preNote = 22050; // tick 30 at 44100.
      for (var i = 0; i < preNote * 2; i++) {
        expect(split[i], oneShot[i], reason: 'pre-note sample $i');
      }
    });

    test('seekToFrame == render-discard equivalence from a fresh source', () {
      if (_skipIfNoLibrary()) return;
      if (_skipIfNoRoms()) return;
      final synthA = _openSynth();
      final synthB = _openSynth();
      addTearDown(synthA.dispose);
      addTearDown(synthB.dispose);
      const mid = 50000;
      final a = _makeSource(synthA, makeTrack())..seekToFrame(mid);
      final b = _makeSource(synthB, makeTrack());
      b.renderInto(Int16List(mid * 2), mid);
      expect(a.positionFrames, mid);
      expect(b.positionFrames, mid);
      const block = 2000;
      final oa = _render(a, block, block);
      final ob = _render(b, block, block);
      // Exact up to Munt cross-instance noise (see _expectEquivalent).
      _expectEquivalent(oa, ob);
    });

    test('masterVolume 0 from construction renders near-silence', () {
      if (_skipIfNoLibrary()) return;
      if (_skipIfNoRoms()) return;
      final synthLoud = _openSynth();
      final synthQuiet = _openSynth();
      addTearDown(synthLoud.dispose);
      addTearDown(synthQuiet.dispose);
      final loud = _makeSource(synthLoud, makeTrack());
      final quiet =
          _makeSource(synthQuiet, makeTrack(), masterVolume: 0);
      final total = loud.totalFrames!;
      final loudPeak = _peak(_render(loud, total, 8192));
      final quietOut = _render(quiet, total, 8192);
      final quietPeak = _peak(quietOut);
      // ignore: avoid_print
      print('quiet peak=$quietPeak (loud peak=$loudPeak) '
          'rms=${_rms(quietOut).toStringAsFixed(2)}');
      expect(loudPeak, greaterThan(1000));
      expect(quietPeak, lessThan(loudPeak ~/ 10));
    });

    test('dispose does not dispose the shared synth', () {
      if (_skipIfNoLibrary()) return;
      if (_skipIfNoRoms()) return;
      final synth = _openSynth();
      addTearDown(synth.dispose);
      // One session driver shared by both sources (kernel model).
      final driver = _openDriver(synth);
      final first = SciMt32PcmSource(makeTrack(),
          driver: driver, synth: synth);
      first.dispose();
      // A second source on the same synth still renders.
      final second = SciMt32PcmSource(makeTrack(),
          driver: driver, synth: synth);
      final out = _render(second, second.totalFrames!, 8192);
      final peak = _peak(out);
      // ignore: avoid_print
      print('second-source peak=$peak');
      expect(peak, greaterThan(1000));
    });

    test('MT-32 queue-full regression: reset() dumps nothing, no throw',
        () {
      if (_skipIfNoLibrary()) return;
      if (_skipIfNoRoms()) return;
      final synth = _openSynth();
      addTearDown(synth.dispose);
      final counting = CountingSink(synth);
      final driver =
          SciMt32Driver(patch: makePatch(), sink: counting)..open();
      final dumpsAfterOpen = counting.nowCount;
      expect(dumpsAfterOpen, greaterThan(0));

      final source = SciMt32PcmSource(makeTrack(),
          driver: driver, synth: synth);
      // Construction (reset) must not dump.
      expect(counting.nowCount, dumpsAfterOpen);

      // The StreamingPcmPlayer.stop path: render, stop/reset, render.
      // 44100 frames covers the note (on at tick 30 of 120).
      final before = _render(source, 44100, 8192);
      expect(_peak(before), greaterThan(0));
      expect(() => source.reset(), returnsNormally);
      expect(counting.nowCount, dumpsAfterOpen);
      final after = _render(source, 44100, 8192);
      expect(_peak(after), greaterThan(0));
      expect(counting.nowCount, dumpsAfterOpen);
      expect(synth.droppedMessageCount, 0);

      // A second source on the same driver: still exactly one dump.
      final second = SciMt32PcmSource(makeTrack(),
          driver: driver, synth: synth);
      expect(counting.nowCount, dumpsAfterOpen);
      expect(_peak(_render(second, 44100, 8192)), greaterThan(0));
      expect(counting.nowCount, dumpsAfterOpen);
    });

    test('explicit bogus libraryPath throws Mt32EmuUnavailableException', () {
      expect(
        () => Mt32EmuLibrary.load(libraryPath: '/nonexistent/libmt32emu.dylib'),
        throwsA(isA<Mt32EmuUnavailableException>()),
      );
    });
  });

  group('SciMt32PcmSource forward seek (fake synth, no ROMs)', () {
    SciMt32PcmSource fakeSource(CounterSynth synth) {
      final driver = SciMt32Driver(patch: makePatch(), sink: synth)..open();
      return SciMt32PcmSource(makeTrack(), driver: driver, synth: synth);
    }

    test('forward seek from mid-stream equals continuous rendering', () {
      final reference = fakeSource(CounterSynth());
      final full = _render(reference, reference.totalFrames!, 8192);

      final seeked = fakeSource(CounterSynth());
      final head = Int16List(5000 * 2);
      expect(seeked.renderInto(head, 5000), 5000);
      expect(head, equals(Int16List.sublistView(full, 0, 5000 * 2)));

      seeked.seekToFrame(20000);
      expect(seeked.positionFrames, 20000);
      final tail = Int16List(3000 * 2);
      expect(seeked.renderInto(tail, 3000), 3000);
      expect(
        tail,
        equals(Int16List.sublistView(full, 20000 * 2, 23000 * 2)),
      );
    });

    test('backward seek resets position and re-renders', () {
      // Sample equality on the backward path cannot be asserted with
      // this fake: its counter is synth state (like real Munt voice
      // bleed), so a reset stream continues from the current counter
      // value rather than frame 0's. Position semantics only here;
      // the real-synth reset tests cover sample behavior.
      final seeked = fakeSource(CounterSynth());
      seeked.renderInto(Int16List(20000 * 2), 20000);
      seeked.seekToFrame(5000);
      expect(seeked.positionFrames, 5000);
      expect(seeked.renderInto(Int16List(1000 * 2), 1000), 1000);
      expect(seeked.positionFrames, 6000);
    });
  });

  group('findMt32Roms (pure, no synth)', () {
    Directory withFiles(String name, Map<String, int> files) {
      final dir = Directory.systemTemp.createTempSync(name);
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      files.forEach((fileName, size) {
        File('${dir.path}/$fileName').writeAsBytesSync(Uint8List(size));
      });
      return dir;
    }

    test('CM32L pair matches case-insensitively with plausible sizes', () {
      final dir = withFiles('mt32_roms_cm32l_', {
        'cm32l_control.rom': 64 * 1024,
        'CM32L_PCM.ROM': 1024 * 1024,
      });
      final roms = findMt32Roms(configuredDir: dir.path);
      expect(roms, isNotNull);
      expect(roms!.label, 'CM32L');
      expect(roms.controlPath, '${dir.path}/cm32l_control.rom');
      expect(roms.pcmPath, '${dir.path}/CM32L_PCM.ROM');
    });

    test('MT32 pair (512 KiB PCM) matches; wrong sizes rejected', () {
      final ok = withFiles('mt32_roms_mt32_', {
        'MT32_CONTROL.ROM': 64 * 1024,
        'MT32_PCM.ROM': 512 * 1024,
      });
      expect(findMt32Roms(configuredDir: ok.path)?.label, 'MT32');
      final bad = withFiles('mt32_roms_bad_', {
        'MT32_CONTROL.ROM': 64 * 1024 - 1,
        'MT32_PCM.ROM': 512 * 1024,
      });
      expect(findMt32Roms(configuredDir: bad.path), isNull);
      final badPcm = withFiles('mt32_roms_badpcm_', {
        'MT32_CONTROL.ROM': 64 * 1024,
        'MT32_PCM.ROM': 12345,
      });
      expect(findMt32Roms(configuredDir: badPcm.path), isNull);
    });

    test('configured dir wins over game dir; missing => null', () {
      final configured = withFiles('mt32_roms_cfg_', {
        'CM32L_CONTROL.ROM': 64 * 1024,
        'CM32L_PCM.ROM': 1024 * 1024,
        'MT32_CONTROL.ROM': 64 * 1024,
        'MT32_PCM.ROM': 512 * 1024,
      });
      final game = withFiles('mt32_roms_game_', {
        'MT32_CONTROL.ROM': 64 * 1024,
        'MT32_PCM.ROM': 512 * 1024,
      });
      // CM32L wins within one dir; configured dir wins over game dir.
      final roms = findMt32Roms(
          configuredDir: configured.path, gameDirectory: game.path);
      expect(roms?.label, 'CM32L');
      expect(roms?.controlPath.startsWith(configured.path), isTrue);
      final alone = findMt32Roms(configuredDir: '', gameDirectory: game.path);
      expect(alone?.label, 'MT32');
      final empty = withFiles('mt32_roms_empty_', {});
      // Env MT32EMU_ROM_DIR, if exported at a dev's shell, would be
      // scanned too; in CI it is unset. Accept either null or the env
      // hit, but never a hit from these two dirs.
      final miss = findMt32Roms(configuredDir: empty.path);
      expect(
          miss == null ||
              (!miss.controlPath.startsWith(empty.path) &&
                  !miss.controlPath.startsWith(game.path)),
          isTrue);
    });
  });
}
