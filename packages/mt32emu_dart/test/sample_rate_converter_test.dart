// Tests for the upstream-shaped Synth-bound SampleRateConverter
// (lib/src/sample_rate_converter.dart) and its interaction with a
// real Synth. Pure tests cover the timestamp math and static
// helpers; ROM-dependent tests skip (never fail) when
// MT32EMU_ROM_DIR is unset or holds no usable pair, following the
// convention in test/mt32_synth_test.dart.

import 'dart:io';
import 'dart:typed_data';

import 'package:mt32emu_dart/src/enumerations.dart';
import 'package:mt32emu_dart/src/rom_info.dart';
import 'package:mt32emu_dart/src/sample_rate_converter.dart';
import 'package:mt32emu_dart/src/synth.dart';
import 'package:test/test.dart';

/// ROMs are user-supplied and gitignored, so ROM-dependent tests
/// skip (never fail) when MT32EMU_ROM_DIR is unset or holds no
/// usable pair. CM32L pair first, then MT32, names case-insensitive.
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

/// Roland DT1 builder (same checksum scheme as
/// test/mt32_synth_test.dart).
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
/// and master volume (system area 0x100004 / 0x100016).
void _syntheticInit(Synth synth) {
  synth.playSysexNow(_dt1(0x100004, const [8, 8, 8, 8, 0, 0, 0, 0, 0]));
  synth.playSysexNow(_dt1(0x100016, const [100]));
}

/// The same short-message script on every fresh synth: program
/// change + note on C4 on channel 1 (status 0x91).
void _playScript(Synth synth) {
  _syntheticInit(synth);
  synth.playMsgNow(0xC1);
  synth.playMsgNow(0x91 | (60 << 8) | (100 << 16));
}

double _peakFloat(Float32List out) {
  var peak = 0.0;
  for (final s in out) {
    expect(s.isFinite, isTrue, reason: 'non-finite float sample');
    final a = s < 0 ? -s : s;
    if (a > peak) peak = a;
  }
  return peak;
}

int _peakInt(Int16List pcm) {
  var peak = 0;
  for (final s in pcm) {
    final a = s < 0 ? -s : s;
    if (a > peak) peak = a;
  }
  return peak;
}

void main() {
  group('timestamp conversion (pure)', () {
    test('32000 internal <-> 48000 output round trip', () {
      final synth = Synth();
      final converter = SampleRateConverter(
        synth,
        48000,
        SamplerateConversionQuality.good,
      );
      // Upstream ratio: SAMPLE_RATE (32000) / target (48000).
      expect(converter.convertOutputToSynthTimestamp(48000), 32000);
      expect(converter.convertSynthToOutputTimestamp(32000), 48000);
      expect(converter.convertOutputToSynthTimestamp(0), 0);
      expect(converter.convertSynthToOutputTimestamp(0), 0);
      for (final t in [1.0, 12345.5, 96000.0]) {
        final synthTs = converter.convertOutputToSynthTimestamp(t);
        expect(
          converter.convertSynthToOutputTimestamp(synthTs),
          closeTo(t, 1e-9),
        );
        final outTs = converter.convertSynthToOutputTimestamp(t);
        expect(
          converter.convertOutputToSynthTimestamp(outTs),
          closeTo(t, 1e-9),
        );
      }
    });

    test('identity rate ratio is 1', () {
      final converter = SampleRateConverter(
        Synth(),
        32000,
        SamplerateConversionQuality.good,
      );
      expect(converter.useSynthDelegate, isTrue);
      expect(converter.convertOutputToSynthTimestamp(4096), 4096);
      expect(converter.convertSynthToOutputTimestamp(4096), 4096);
    });

    test('non-positive target rate throws ArgumentError', () {
      // SYNTH stereo rate is 32000, so 0/-1 are also non-delegate;
      // the factory must reject them before building a model.
      expect(
        () => SampleRateConverter(Synth(), 0, SamplerateConversionQuality.good),
        throwsArgumentError,
      );
      expect(
        () => SampleRateConverter(
          Synth(),
          -44100,
          SamplerateConversionQuality.good,
        ),
        throwsArgumentError,
      );
    });
  });

  group('static helpers (pure)', () {
    test('getBestAnalogOutputMode follows the upstream table', () {
      // Upstream: accurate (48000) < target -> oversampled; else
      // coarse (32000) < target -> accurate; else coarse.
      expect(
        SampleRateConverter.getBestAnalogOutputMode(32000),
        AnalogOutputMode.coarse,
      );
      expect(
        SampleRateConverter.getBestAnalogOutputMode(22050),
        AnalogOutputMode.coarse,
      );
      expect(
        SampleRateConverter.getBestAnalogOutputMode(44100),
        AnalogOutputMode.accurate,
      );
      expect(
        SampleRateConverter.getBestAnalogOutputMode(48000),
        AnalogOutputMode.accurate,
      );
      expect(
        SampleRateConverter.getBestAnalogOutputMode(48001),
        AnalogOutputMode.oversampled,
      );
      expect(
        SampleRateConverter.getBestAnalogOutputMode(96000),
        AnalogOutputMode.oversampled,
      );
    });

    test('getSupportedOutputSampleRate echoes positive rates, 0 else', () {
      expect(SampleRateConverter.getSupportedOutputSampleRate(44100), 44100);
      expect(SampleRateConverter.getSupportedOutputSampleRate(48000), 48000);
      expect(SampleRateConverter.getSupportedOutputSampleRate(0), 0);
      expect(SampleRateConverter.getSupportedOutputSampleRate(-1), 0);
    });
  });

  final roms = _loadRomPair();
  final skipReason = roms == null
      ? 'MT-32 ROMs unavailable (set MT32EMU_ROM_DIR to a directory '
            'holding CM32L_*.ROM or MT32_*.ROM)'
      : false;

  group('ROM-gated converter with a real Synth', () {
    Synth openSynth() {
      final synth = Synth();
      synth.selectRendererType(RendererType.float);
      synth.setMIDIEventQueueSize(8192);
      final opened = synth.open(
        RomImage.fromBytes(roms!.control),
        RomImage.fromBytes(roms.pcm),
        usePartialCount: 32,
        analogOutputMode: AnalogOutputMode.digitalOnly,
      );
      expect(opened, isTrue);
      addTearDown(synth.close);
      return synth;
    }

    test('same-rate converter delegates: output equals direct '
        'renderFloat for the same script on fresh instances', () {
      const frames = 4096;

      final directSynth = openSynth();
      _playScript(directSynth);
      final direct = Float32List(frames * 2);
      directSynth.renderFloat(direct, frames);
      expect(_peakFloat(direct), greaterThan(0.001));

      final convSynth = openSynth();
      _playScript(convSynth);
      final converter = SampleRateConverter(
        convSynth,
        convSynth.getStereoOutputSampleRate().toDouble(),
        SamplerateConversionQuality.good,
      );
      expect(converter.useSynthDelegate, isTrue);
      final viaConverter = Float32List(frames * 2);
      converter.getOutputSamples(viaConverter, frames);

      expect(viaConverter, direct);
    });

    test('same-rate int converter delegates: output equals direct '
        'render for the same script', () {
      const frames = 4096;

      final directSynth = openSynth();
      _playScript(directSynth);
      final direct = Int16List(frames * 2);
      directSynth.render(direct, frames);
      expect(_peakInt(direct), greaterThan(50));

      final convSynth = openSynth();
      _playScript(convSynth);
      final converter = SampleRateConverter(
        convSynth,
        convSynth.getStereoOutputSampleRate().toDouble(),
        SamplerateConversionQuality.good,
      );
      final viaConverter = Int16List(frames * 2);
      converter.getOutputSamplesInt(viaConverter, frames);

      expect(viaConverter, direct);
    });

    test('48 kHz output from a digitalOnly synth: non-silent, and '
        'synth renders about 32000 frames per output second', () {
      final synth = openSynth();
      _playScript(synth);
      final converter = SampleRateConverter(
        synth,
        48000,
        SamplerateConversionQuality.good,
      );
      expect(converter.useSynthDelegate, isFalse);
      expect(converter.targetSampleRate, 48000);

      final before = synth.getInternalRenderedSampleCount();
      final out = Float32List(48000 * 2);
      converter.getOutputSamples(out, 48000);
      final rendered = synth.getInternalRenderedSampleCount() - before;

      expect(_peakFloat(out), greaterThan(0.001));
      // One output second at 48 kHz consumes ~32000 synth frames;
      // allow 5% for resampler priming/estimation slack.
      expect(rendered, closeTo(32000, 0.05 * 32000));
    });

    test('48 kHz int output is non-silent and finite', () {
      final synth = openSynth();
      _playScript(synth);
      final converter = SampleRateConverter(
        synth,
        48000,
        SamplerateConversionQuality.good,
      );
      final out = Int16List(48000 * 2);
      converter.getOutputSamplesInt(out, 48000);
      expect(_peakInt(out), greaterThan(50));
    });
  }, skip: skipReason);
}
