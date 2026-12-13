// Copyright (C) 2003, 2004, 2005, 2006, 2008, 2009 Dean Beeler, Jerome Fisher
// Copyright (C) 2011-2022 Dean Beeler, Jerome Fisher, Sergey V. Mikayev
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
// Pure-Dart port of Analog.h and Analog.cpp from munt libmt32emu
// 2.8.4. Tests for lib/src/analog.dart.

import 'dart:typed_data';

import 'package:mt32emu_dart/src/analog.dart';
import 'package:mt32emu_dart/src/enumerations.dart';
import 'package:test/test.dart';

/// Upstream formula (Analog.cpp:202-204, 198-200, 256-257, 190-192):
/// int gain = trunc(min(gain,256)*256); reverb gain uses gain*0.68
/// outside MT-32 compatibility mode; mixed = (nonReverb+dry)*synthGain
/// + wet*reverbGain; normalised = mixed >> 8; then clip.
int _expectedChannel(int nonReverb, int dry, int wet, bool compat) {
  int gainOf(double g) => ((256.0 < g ? 256.0 : g) * 256.0).toInt();
  final synthGain = gainOf(1.0);
  final reverbGain = gainOf(compat ? 1.0 : 1.0 * 0.68);
  final mixed = (nonReverb + dry) * synthGain + wet * reverbGain;
  final norm = mixed >> 8;
  return norm.clamp(-32768, 32767);
}

void _fill(Int16List list, List<int> values) {
  for (var i = 0; i < values.length; i++) {
    list[i] = values[i];
  }
}

void main() {
  group('tap tables', () {
    // Values copied from Analog.cpp with line citations.
    test('coarse float taps (Analog.cpp:35-43)', () {
      expect(coarseLpfFloatTapsMt32, hasLength(9));
      expect(coarseLpfFloatTapsMt32.first, closeTo(1.272473681, 1e-9));
      expect(coarseLpfFloatTapsMt32.last, closeTo(-0.006935698, 1e-9));
      expect(coarseLpfFloatTapsCm32l, hasLength(9));
      expect(coarseLpfFloatTapsCm32l.first, closeTo(1.340615635, 1e-9));
      expect(coarseLpfFloatTapsCm32l.last, closeTo(-0.012421368, 1e-9));
    });

    test('coarse int taps (Analog.cpp:48-54)', () {
      expect(coarseLpfIntTapsMt32, hasLength(9));
      expect(coarseLpfIntTapsMt32.first, 20848);
      expect(coarseLpfIntTapsMt32.last, -114);
      expect(coarseLpfIntTapsCm32l, hasLength(9));
      expect(coarseLpfIntTapsCm32l.first, 21965);
      expect(coarseLpfIntTapsCm32l.last, -204);
    });

    test('accurate taps (Analog.cpp:67-86)', () {
      expect(accurateLpfTapsMt32, hasLength(49));
      expect(accurateLpfTapsMt32.first, closeTo(0.003429281, 1e-9));
      expect(accurateLpfTapsMt32.last, closeTo(1.73041e-05, 1e-12));
      expect(accurateLpfTapsCm32l, hasLength(49));
      expect(accurateLpfTapsCm32l.first, closeTo(0.003917452, 1e-9));
      expect(accurateLpfTapsCm32l.last, closeTo(2.86721e-06, 1e-12));
      // Mid-array spot values: Analog.cpp:69 index 7, and :79 index 6.
      expect(accurateLpfTapsMt32[7], closeTo(-0.014504962, 1e-9));
      expect(accurateLpfTapsCm32l[6], closeTo(0.183255659, 1e-9));
    });

    test('accurate deltas (Analog.cpp:101-102)', () {
      expect(accurateLpfDeltasRegular, [
        [0, 0, 0],
        [1, 1, 0],
        [1, 2, 1],
      ]);
      expect(accurateLpfDeltasOversampled, [
        [0, 0, 0],
        [1, 0, 0],
        [1, 0, 1],
      ]);
    });
  });

  group('digitalOnly int process', () {
    for (final compat in [true, false]) {
      test('matches manual gain math, compatMode=$compat', () {
        final analog = Analog.create(
          AnalogOutputMode.digitalOnly,
          false,
          RendererType.bit16s,
        );
        analog.setSynthOutputGain(1.0);
        analog.setReverbOutputGain(1.0, compat);
        const frames = 4;
        final nonRevL = Int16List(frames)..[0] = 1000;
        final nonRevR = Int16List(frames)..[0] = -2000;
        final dryL = Int16List(frames)..[0] = 500;
        final dryR = Int16List(frames)..[0] = 250;
        final wetL = Int16List(frames)..[0] = 3000;
        final wetR = Int16List(frames)..[0] = -1000;
        // Distinct nonzero values in frame 1 too.
        nonRevL[1] = 12345;
        dryL[1] = -678;
        wetL[1] = 999;
        nonRevR[1] = -2222;
        dryR[1] = 333;
        wetR[1] = 4444;
        final out = Int16List(frames * 2);
        expect(
          analog.processInt(
            out,
            nonRevL,
            nonRevR,
            dryL,
            dryR,
            wetL,
            wetR,
            frames,
          ),
          isTrue,
        );
        for (var i = 0; i < frames; i++) {
          expect(
            out[i * 2],
            _expectedChannel(nonRevL[i], dryL[i], wetL[i], compat),
          );
          expect(
            out[i * 2 + 1],
            _expectedChannel(nonRevR[i], dryR[i], wetR[i], compat),
          );
        }
      });
    }
  });

  group('coarse mode', () {
    test('impulse response decays and differs from digitalOnly', () {
      Int16List run(AnalogOutputMode mode) {
        final analog = Analog.create(mode, true, RendererType.bit16s);
        analog.setSynthOutputGain(1.0);
        analog.setReverbOutputGain(1.0, true);
        const frames = 32;
        final nonRevL = Int16List(frames)..[0] = 10000;
        final nonRevR = Int16List(frames)..[0] = 10000;
        final zeros = Int16List(frames);
        final out = Int16List(frames * 2);
        analog.processInt(
          out,
          nonRevL,
          nonRevR,
          zeros,
          zeros,
          zeros,
          zeros,
          frames,
        );
        return out;
      }

      final coarse = run(AnalogOutputMode.coarse);
      final digital = run(AnalogOutputMode.digitalOnly);
      expect(coarse.sublist(0, 18), isNot(equals(digital.sublist(0, 18))));
      // Coarse FIR has 9 taps: frame 0 boosted, tail exactly zero
      // from frame 9 on (ring buffer holds only the impulse).
      expect(coarse[0], greaterThan(10000)); // 12724 for MT-32 taps
      for (var i = 18; i < coarse.length; i++) {
        expect(coarse[i], 0);
      }
      var peakTail = 0;
      for (var i = 2; i < 18; i += 2) {
        if (coarse[i].abs() > peakTail) peakTail = coarse[i].abs();
      }
      expect(peakTail, lessThan(coarse[0].abs()));
    });
  });

  group('rates and DAC lengths', () {
    test('accurate 48000, oversampled 96000, others 32000', () {
      expect(
        Analog.create(
          AnalogOutputMode.accurate,
          false,
          RendererType.bit16s,
        ).getOutputSampleRate(),
        48000,
      );
      expect(
        Analog.create(
          AnalogOutputMode.oversampled,
          false,
          RendererType.bit16s,
        ).getOutputSampleRate(),
        96000,
      );
      expect(
        Analog.create(
          AnalogOutputMode.coarse,
          false,
          RendererType.bit16s,
        ).getOutputSampleRate(),
        32000,
      );
      expect(
        Analog.create(
          AnalogOutputMode.digitalOnly,
          false,
          RendererType.bit16s,
        ).getOutputSampleRate(),
        32000,
      );
    });

    test('getDACStreamsLength(480) for accurate = 320', () {
      // Fresh filter phase=0 (Analog.cpp:416-420): cycleCount =
      // 480~/3 = 160, remainder 0, estimate = 160*2 + deltas[0][0]
      // = 320 + 0 = 320. Oversampled: 160*1 + 0 = 160.
      final accurate = Analog.create(
        AnalogOutputMode.accurate,
        false,
        RendererType.bit16s,
      );
      expect(accurate.getDACStreamsLength(480), 320);
      final oversampled = Analog.create(
        AnalogOutputMode.oversampled,
        false,
        RendererType.bit16s,
      );
      expect(oversampled.getDACStreamsLength(480), 160);
      final coarse = Analog.create(
        AnalogOutputMode.coarse,
        false,
        RendererType.bit16s,
      );
      expect(coarse.getDACStreamsLength(480), 480);
    });
  });

  group('renderer mismatch', () {
    test('processFloat on int impl returns false and vice versa', () {
      final intAnalog = Analog.create(
        AnalogOutputMode.digitalOnly,
        false,
        RendererType.bit16s,
      );
      final fOut = Float32List(2);
      final fIn = Float32List(1);
      expect(
        intAnalog.processFloat(fOut, fIn, fIn, fIn, fIn, fIn, fIn, 1),
        isFalse,
      );
      final floatAnalog = Analog.create(
        AnalogOutputMode.digitalOnly,
        false,
        RendererType.float,
      );
      final iOut = Int16List(2);
      final iIn = Int16List(1);
      expect(
        floatAnalog.processInt(iOut, iIn, iIn, iIn, iIn, iIn, iIn, 1),
        isFalse,
      );
    });

    test('float digitalOnly mixes in Int16 scale', () {
      final analog = Analog.create(
        AnalogOutputMode.digitalOnly,
        false,
        RendererType.float,
      );
      analog.setSynthOutputGain(1.0);
      analog.setReverbOutputGain(1.0, true);
      final nonRevL = Float32List.fromList([1000.0]);
      final zeros = Float32List(1);
      final wetL = Float32List.fromList([500.0]);
      final out = Float32List(2);
      expect(
        analog.processFloat(out, nonRevL, zeros, zeros, zeros, wetL, zeros, 1),
        isTrue,
      );
      expect(out[0], closeTo(1500.0, 0.01));
      expect(out[1], closeTo(0.0, 0.01));
    });
  });

  group('null output advances accurate phase', () {
    test('processInt(null,...) returns true and shifts phase', () {
      final analog = Analog.create(
        AnalogOutputMode.accurate,
        false,
        RendererType.bit16s,
      );
      analog.setSynthOutputGain(1.0);
      analog.setReverbOutputGain(1.0, true);
      expect(
        analog.processInt(null, null, null, null, null, null, null, 1),
        isTrue,
      );
      // Phase advanced by 1*2 mod 3 = 2. estimate(481): cycles=160,
      // rem=1 -> 160*2 + deltasRegular[1][2]=0 -> 320.
      // Fresh phase 0 would give 320 + deltasRegular[1][0]=1 -> 321.
      expect(analog.getDACStreamsLength(481), 320);
    });
  });

  // Golden impulse windows from a C++ probe compiled from upstream
  // Analog.cpp (BIT16S renderer, stub Synth.h with clip/mute only,
  // synthGain=reverbGain=1.0 compat=true, 10000 impulse on
  // nonReverb L+R at frame 0, process outLength=48; accurate modes
  // consume getDACStreamsLength(48) input frames). Left channel.
  // Coarse/digitalOnly are integer-exact; accurate int goes through
  // upstream float taps, so Dart double math is gated with a small
  // tolerance (last-bits float difference per port header note).
  group('golden impulse windows (C++ probe)', () {
    Int16List runImpulse(AnalogOutputMode mode, bool oldLpf) {
      final analog = Analog.create(mode, oldLpf, RendererType.bit16s);
      analog.setSynthOutputGain(1.0);
      analog.setReverbOutputGain(1.0, true);
      const outFrames = 48;
      final inFrames = analog.getDACStreamsLength(outFrames);
      final nonRevL = Int16List(inFrames);
      final nonRevR = Int16List(inFrames);
      if (inFrames > 0) {
        nonRevL[0] = 10000;
        nonRevR[0] = 10000;
      }
      final zeros = Int16List(inFrames);
      final out = Int16List(outFrames * 2);
      expect(
        analog.processInt(
          out,
          nonRevL,
          nonRevR,
          zeros,
          zeros,
          zeros,
          zeros,
          outFrames,
        ),
        isTrue,
      );
      return out;
    }

    List<int> leftChannel(Int16List interleaved) => [
      for (var i = 0; i < interleaved.length; i += 2) interleaved[i],
    ];

    test('digitalOnly', () {
      expect(leftChannel(runImpulse(AnalogOutputMode.digitalOnly, false)), [
        10000,
        ...List.filled(47, 0),
      ]);
    });

    test('coarse MT32 exact', () {
      expect(
        leftChannel(runImpulse(AnalogOutputMode.coarse, true)).sublist(0, 12),
        [12724, -2203, -1581, 1796, -1116, 541, -235, 109, -70, 0, 0, 0],
      );
    });

    test('coarse CM32L exact', () {
      expect(
        leftChannel(runImpulse(AnalogOutputMode.coarse, false)).sublist(0, 12),
        [13406, -4034, 360, 661, -698, 495, -312, 191, -125, 0, 0, 0],
      );
    });

    test('accurate MT32 within float tolerance', () {
      const golden = [
        102,
        2897,
        11172,
        7919,
        -7121,
        -3103,
        3736,
        417,
        -1387,
        37,
        537,
        -153,
        -124,
        47,
        56,
        -43,
        1,
        4,
        5,
        -7,
        2,
        0,
      ];
      final actual = leftChannel(runImpulse(AnalogOutputMode.accurate, true));
      for (var i = 0; i < golden.length; i++) {
        expect(actual[i], closeTo(golden[i], 3), reason: 'frame $i');
      }
    });

    test('accurate CM32L within float tolerance', () {
      const golden = [
        117,
        3492,
        12965,
        5497,
        -10627,
        2167,
        3250,
        -2254,
        174,
        184,
        261,
        -388,
        202,
        -65,
        55,
        -69,
        54,
        -29,
        14,
        -10,
        7,
        -3,
        1,
        0,
      ];
      final actual = leftChannel(runImpulse(AnalogOutputMode.accurate, false));
      for (var i = 0; i < golden.length; i++) {
        expect(actual[i], closeTo(golden[i], 3), reason: 'frame $i');
      }
    });

    test('oversampled CM32L within float tolerance', () {
      const golden = [
        117,
        920,
        3492,
        8253,
        12965,
        12937,
        5497,
        -5248,
        -10627,
        -6372,
        2167,
        6139,
        3250,
        -1172,
        -2254,
        -787,
        174,
        91,
        184,
        510,
        261,
        -330,
        -388,
        34,
        202,
        14,
        -65,
        46,
        55,
        -59,
        -69,
        29,
        54,
        -7,
        -29,
        4,
        14,
        -6,
        -10,
        4,
        7,
        -1,
        -3,
        0,
        1,
        0,
        0,
        0,
      ];
      final actual = leftChannel(
        runImpulse(AnalogOutputMode.oversampled, false),
      );
      for (var i = 0; i < golden.length; i++) {
        expect(actual[i], closeTo(golden[i], 3), reason: 'frame $i');
      }
    });
  });

  // Silence in -> silence out for every mode (sanity, no goldens).
  test('zero input stays zero in all modes', () {
    for (final mode in AnalogOutputMode.values) {
      final analog = Analog.create(mode, false, RendererType.bit16s);
      analog.setSynthOutputGain(1.0);
      analog.setReverbOutputGain(1.0, false);
      const outFrames = 48;
      final inFrames = analog.getDACStreamsLength(outFrames);
      final zeros = Int16List(inFrames);
      final out = Int16List(outFrames * 2);
      _fill(out, List.filled(outFrames * 2, 1234));
      analog.processInt(
        out,
        zeros,
        zeros,
        zeros,
        zeros,
        zeros,
        zeros,
        outFrames,
      );
      expect(out, everyElement(0), reason: '$mode');
    }
  });
}
