import 'dart:io';
import 'dart:typed_data';

import 'package:mt32emu_dart/src/enumerations.dart';
import 'package:mt32emu_dart/src/mt32_synth.dart';
import 'package:test/test.dart';

/// ROMs are user-supplied and gitignored, so ROM-dependent tests skip
/// (never fail) when MT32EMU_ROM_DIR is unset or holds no usable pair.
/// CM32L pair first, then MT32, file names case-insensitive — the same
/// convention as tool/oracle_compare.dart.
({Uint8List control, Uint8List pcm})? _loadRomPair() {
  final romDir = Platform.environment['MT32EMU_ROM_DIR'];
  if (romDir == null || romDir.isEmpty) return null;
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
      return (
        control: File(control).readAsBytesSync(),
        pcm: File(pcm).readAsBytesSync(),
      );
    }
  }
  return null;
}

/// Roland DT1 builder (same checksum scheme as tool/mt32_script.dart).
Uint8List _dt1(int address24, List<int> data) {
  final a1 = (address24 >> 16) & 0xFF;
  final a2 = (address24 >> 8) & 0xFF;
  final a3 = address24 & 0xFF;
  var sum = a1 + a2 + a3;
  for (final b in data) {
    sum += b & 0xFF;
  }
  return Uint8List.fromList([
    0xF0,
    0x41,
    0x10,
    0x16,
    0x12,
    a1,
    a2,
    a3,
    ...data,
    (-sum) & 0x7F,
    0xF7,
  ]);
}

/// Session init writes every real driver performs: partial reserve
/// and master volume (system area 0x100004 / 0x100016). Notes are
/// played on MIDI channel 2 (status 0x91), the first factory-assigned
/// part channel the oracle scripts use; channel 1 has no part on a
/// factory CM-32L/MT-32, so a note there stays silent.
void _syntheticInit(Mt32Synth synth) {
  synth.sendSysExNow(_dt1(0x100004, const [8, 8, 8, 8, 0, 0, 0, 0, 0]));
  synth.sendSysExNow(_dt1(0x100016, const [100]));
}

int _peakAbs(Int16List pcm) {
  var peak = 0;
  for (final s in pcm) {
    final a = s < 0 ? -s : s;
    if (a > peak) peak = a;
  }
  return peak;
}

double _peakFloatAbs(Float32List pcm) {
  var peak = 0.0;
  for (final s in pcm) {
    expect(s.isFinite, isTrue, reason: 'non-finite float sample');
    final a = s < 0 ? -s : s;
    if (a > peak) peak = a;
  }
  return peak;
}

void main() {
  group('argument validation (no ROMs needed)', () {
    test('synthetic bad control ROM bytes throw ArgumentError', () {
      expect(
        () => Mt32Synth.fromRomBytes(
          controlRomBytes: Uint8List.fromList([1, 2, 3, 4]),
          pcmRomBytes: Uint8List.fromList([5, 6, 7, 8]),
        ),
        throwsArgumentError,
      );
    });

    test('synthetic bad PCM ROM bytes throw ArgumentError', () {
      // Right-sized garbage for a known control ROM size still fails
      // identification (SHA1 mismatch), as does a bad second half.
      expect(
        () => Mt32Synth.fromRomBytes(
          controlRomBytes: Uint8List(65536),
          pcmRomBytes: Uint8List.fromList([9, 9, 9]),
          pcmRomPart2: Uint8List.fromList([8, 8]),
        ),
        throwsArgumentError,
      );
    });

    test('empty ROM bytes throw ArgumentError', () {
      expect(
        () => Mt32Synth.fromRomBytes(
          controlRomBytes: Uint8List(0),
          pcmRomBytes: Uint8List(0),
        ),
        throwsArgumentError,
      );
    });
  });

  final roms = _loadRomPair();
  final skipReason = roms == null
      ? 'MT-32 ROMs unavailable (set MT32EMU_ROM_DIR to a directory '
            'holding CM32L_*.ROM or MT32_*.ROM)'
      : false;

  group('ROM-gated session', () {
    Mt32Synth openSynth({
      AnalogOutputMode analogOutputMode = AnalogOutputMode.digitalOnly,
      bool floatRenderer = false,
      double outputSampleRate = 0,
    }) => Mt32Synth.fromRomBytes(
      controlRomBytes: roms!.control,
      pcmRomBytes: roms.pcm,
      analogOutputMode: analogOutputMode,
      floatRenderer: floatRenderer,
      outputSampleRate: outputSampleRate,
    );

    test('opens from file bytes at native 32000 Hz, no drops yet', () {
      final synth = openSynth();
      addTearDown(synth.dispose);
      expect(synth.nativeSampleRate, 32000);
      expect(synth.droppedMessageCount, 0);
      expect(synth.renderedSampleCount, 0);
      expect(synth.isDisposed, isFalse);
      expect(synth.controlRomInfo.shortName, startsWith('ctrl_'));
      expect(synth.pcmRomInfo.shortName, startsWith('pcm_'));
      expect(synth.partialStates, hasLength(32));
      expect(synth.activePartialCount, 0);
    });

    test('program change + note renders non-silent audio', () {
      final synth = openSynth();
      addTearDown(synth.dispose);
      _syntheticInit(synth);
      synth.sendShort(0xC1, 0); // program change, channel 1
      synth.sendShort(0x91, 60, 100); // note on C4
      final out = Int16List(4096 * 2);
      synth.render(out, 4096);
      expect(_peakAbs(out), greaterThan(50));
      expect(synth.renderedSampleCount, 4096);
      expect(synth.activePartialCount, greaterThan(0));
      expect(
        synth.partialStates.where((s) => s != PartialState.inactive),
        isNotEmpty,
      );
      synth.sendShort(0x81, 60, 0); // note off
    });

    test('packed short message entry point renders the same note', () {
      final synth = openSynth();
      addTearDown(synth.dispose);
      _syntheticInit(synth);
      synth.sendShortMessage(0xC1 | (0 << 8));
      synth.sendShortMessage(0x91 | (60 << 8) | (100 << 16));
      final out = Int16List(4096 * 2);
      synth.render(out, 4096);
      expect(_peakAbs(out), greaterThan(50));
    });

    test('two fresh instances render byte-identical PCM', () {
      Int16List renderOnce() {
        final synth = openSynth();
        addTearDown(synth.dispose);
        _syntheticInit(synth);
        synth.sendShort(0xC1, 0);
        synth.sendShort(0x91, 60, 100);
        final out = Int16List(4096 * 2);
        synth.render(out, 4096);
        synth.sendShort(0x81, 60, 0);
        return out;
      }

      final a = renderOnce();
      final b = renderOnce();
      expect(_peakAbs(a), greaterThan(50));
      expect(b, a);
    });

    test('render validates the output buffer size', () {
      final synth = openSynth();
      addTearDown(synth.dispose);
      expect(() => synth.render(Int16List(10), 4096), throwsArgumentError);
      expect(() => synth.render(Int16List(8192), -1), throwsArgumentError);
    });

    test('use after dispose throws StateError; dispose is idempotent', () {
      final synth = openSynth();
      synth.dispose();
      expect(synth.isDisposed, isTrue);
      expect(() => synth.sendShort(0x90, 60, 100), throwsStateError);
      expect(() => synth.sendShortMessage(0x90), throwsStateError);
      expect(() => synth.render(Int16List(8192), 4096), throwsStateError);
      expect(() => synth.nativeSampleRate, throwsStateError);
      expect(
        () => synth.sendSysExNow(Uint8List.fromList([0xF0, 0xF7])),
        throwsStateError,
      );
      synth.dispose(); // second call: no-op, must not throw
      expect(synth.isDisposed, isTrue);
    });

    test('output gain / reverb setters accept values', () {
      final synth = openSynth();
      addTearDown(synth.dispose);
      synth.outputGain = 0.5;
      synth.reverbEnabled = false;
      synth.setReverbOutputGain(0.75);
      synth.reverbEnabled = true;
      synth.sendSysExNow(
        Uint8List.fromList([
          0xF0,
          0x41,
          0x10,
          0x16,
          0x12,
          0x10,
          0x00,
          0x16,
          0x64,
          0x25,
          0xF7,
        ]),
      );
      final out = Int16List(512 * 2);
      synth.render(out, 512);
    });

    test('defaults keep native rate and actual output rate at 32000', () {
      final synth = openSynth();
      addTearDown(synth.dispose);
      expect(synth.nativeSampleRate, 32000);
      expect(synth.actualOutputSampleRate, 32000);
      expect(synth.analogOutputMode, AnalogOutputMode.digitalOnly);
      expect(synth.floatRenderer, isFalse);
      expect(synth.outputSampleRate, 0);
    });

    test('floatRenderer renderFloat renders non-silent audio', () {
      final synth = openSynth(floatRenderer: true);
      addTearDown(synth.dispose);
      expect(synth.floatRenderer, isTrue);
      expect(synth.nativeSampleRate, 32000);
      expect(synth.actualOutputSampleRate, 32000);
      _syntheticInit(synth);
      synth.sendShort(0xC1, 0);
      synth.sendShort(0x91, 60, 100); // note on C4
      final out = Float32List(4096 * 2);
      synth.renderFloat(out, 4096);
      expect(_peakFloatAbs(out), greaterThan(0.001));
      expect(synth.renderedSampleCount, 4096);
      synth.sendShort(0x81, 60, 0); // note off
    });

    test('analogOutputMode accurate reports native rate 48000', () {
      final synth = openSynth(analogOutputMode: AnalogOutputMode.accurate);
      addTearDown(synth.dispose);
      expect(synth.analogOutputMode, AnalogOutputMode.accurate);
      expect(synth.nativeSampleRate, 48000);
      // No output-rate conversion requested: actual == native.
      expect(synth.actualOutputSampleRate, 48000);
    });

    test('outputSampleRate 44100 renders the requested frame count '
        'at the output rate, non-silent', () {
      final synth = openSynth(floatRenderer: true, outputSampleRate: 44100);
      addTearDown(synth.dispose);
      expect(synth.nativeSampleRate, 32000);
      expect(synth.actualOutputSampleRate, 44100);
      _syntheticInit(synth);
      synth.sendShort(0xC1, 0);
      synth.sendShort(0x91, 60, 100); // note on C4
      const frames = 44100; // exactly one output second
      final out = Int16List(frames * 2);
      synth.render(out, frames);
      expect(_peakAbs(out), greaterThan(50));
      // One output second consumes about 32000 synth frames.
      expect(synth.renderedSampleCount, closeTo(32000, 0.05 * 32000));

      final floatOut = Float32List(4410 * 2);
      synth.renderFloat(floatOut, 4410);
      expect(_peakFloatAbs(floatOut), greaterThan(0.001));
      synth.sendShort(0x81, 60, 0); // note off
    });

    test('renderFloat validates the output buffer size', () {
      final synth = openSynth(floatRenderer: true);
      addTearDown(synth.dispose);
      expect(
        () => synth.renderFloat(Float32List(10), 4096),
        throwsArgumentError,
      );
      expect(
        () => synth.renderFloat(Float32List(8192), -1),
        throwsArgumentError,
      );
    });
  }, skip: skipReason);
}
