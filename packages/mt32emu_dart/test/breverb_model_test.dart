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
// Pure-Dart port of BReverbModel.h and BReverbModel.cpp from munt
// libmt32emu 2.8.4. Tests for lib/src/breverb_model.dart.

import 'dart:typed_data';

import 'package:mt32emu_dart/src/breverb_model.dart';
import 'package:mt32emu_dart/src/enumerations.dart';
import 'package:test/test.dart';

/// Runs one impulse (30000 on both channels at frame 0) through a
/// freshly opened model with the given parameters.
({Int16List outL, Int16List outR}) _impulseRun(
  ReverbMode mode, {
  required int time,
  required int level,
  int frames = 4096,
  bool mt32Compatible = false,
}) {
  final model = BReverbModel.createBReverbModel(mode, mt32Compatible);
  model.open();
  model.setParameters(time, level);
  final inL = Int16List(frames)..[0] = 30000;
  final inR = Int16List(frames)..[0] = 30000;
  final outL = Int16List(frames);
  final outR = Int16List(frames);
  expect(model.process(inL, inR, outL, outR, frames), isTrue);
  return (outL: outL, outR: outR);
}

int _peak(Int16List samples, int start, int end) {
  var peak = 0;
  for (var i = start; i < end; i++) {
    final v = samples[i].abs();
    if (v > peak) peak = v;
  }
  return peak;
}

/// Runs one impulse (30000.0 on both channels at frame 0) through a
/// freshly opened float model with the given parameters.
({Float32List outL, Float32List outR}) _impulseRunFloat(
  ReverbMode mode, {
  required int time,
  required int level,
  int frames = 4096,
  bool mt32Compatible = false,
}) {
  final model = BReverbModel.createBReverbModelFloat(mode, mt32Compatible);
  model.open();
  model.setParameters(time, level);
  final inL = Float32List(frames)..[0] = 30000.0;
  final inR = Float32List(frames)..[0] = 30000.0;
  final outL = Float32List(frames);
  final outR = Float32List(frames);
  expect(model.processFloat(inL, inR, outL, outR, frames), isTrue);
  return (outL: outL, outR: outR);
}

double _peakFloat(Float32List samples, int start, int end) {
  var peak = 0.0;
  for (var i = start; i < end; i++) {
    final v = samples[i].abs();
    if (v > peak) peak = v;
  }
  return peak;
}

// Golden impulse-response data captured from a C++ probe compiled
// from upstream BReverbModel.cpp (non-precise mode, BIT16S renderer,
// stub Synth.h providing only clipSampleEx/muteSampleBuffer, mt32
// compatible model = false, setParameters(5, 5), single 30000
// impulse on both channels, 4096 frames). The first 32 frames are
// silent in every mode because of the entrance/allpass/comb delays,
// so the probe also recorded the 32 frames starting at the first
// nonzero output frame per mode; both are asserted here.
final _goldenFirst32 = <ReverbMode, List<int>>{
  for (final mode in ReverbMode.values) mode: List<int>.filled(32, 0),
};

const _goldenWindows =
    <ReverbMode, ({int start, List<int> left, List<int> right})>{
      ReverbMode.room: (
        start: 847,
        left: [
          -544,
          -333,
          -155,
          -66,
          -27,
          -11,
          -5,
          -3,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
        ],
        right: [
          0,
          0,
          0,
          0,
          -363,
          -222,
          -103,
          -44,
          -18,
          -7,
          -3,
          -2,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
        ],
      ),
      ReverbMode.hall: (
        start: 2262,
        left: [
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
        ],
        right: [
          -544,
          -306,
          -133,
          -54,
          -21,
          -9,
          -4,
          -3,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
          -2,
        ],
      ),
      ReverbMode.plate: (
        start: 118,
        left: [
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
        ],
        right: [
          -483,
          -61,
          -9,
          -2,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
        ],
      ),
      ReverbMode.tapDelay: (
        start: 3474,
        left: [
          -4688,
          -1905,
          -774,
          -315,
          -128,
          -52,
          -22,
          -9,
          -4,
          -2,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
          -1,
        ],
        right: [
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
        ],
      ),
    };

// Golden impulse-response data captured from a C++ probe compiled
// from upstream BReverbModel.cpp (non-precise mode, FLOAT renderer,
// stub Synth.h providing only clipSampleEx/muteSampleBuffer, mt32
// compatible model = false, setParameters(5, 5), single 30000.0
// impulse on both channels, 4096 frames). The 32 frames starting at
// the first nonzero output frame per mode are recorded; the first
// nonzero frames coincide with the IntSample probe. Asserted here
// with 0.05 absolute tolerance (Dart double vs C++ float).
const _goldenWindowsFloat =
    <ReverbMode, ({int start, List<double> left, List<double> right})>{
      ReverbMode.room: (
        start: 847,
        left: [
          -543.823242,
          -331.392273,
          -154.145203,
          -64.8059616,
          -25.9432125,
          -10.113308,
          -3.88263202,
          -1.47711396,
          -0.558869362,
          -0.210736558,
          -0.0792982131,
          -0.029800579,
          -0.0111901592,
          -0.00419981172,
          -0.00157575007,
          -0.00059109868,
          -0.000221707101,
          -8.31507277e-05,
          -3.11839976e-05,
          -1.16945794e-05,
          -4.38560301e-06,
          -1.64463302e-06,
          -6.16744842e-07,
          -2.31281064e-07,
          -8.67308074e-08,
          -3.25241487e-08,
          -1.2196578e-08,
          -4.57372229e-09,
          -1.71514714e-09,
          -6.43180509e-10,
          -2.4119276e-10,
          -9.04472955e-11,
        ],
        right: [
          0,
          0,
          0,
          0,
          -362.548828,
          -220.928192,
          -102.763474,
          -43.2039757,
          -17.295475,
          -6.74220562,
          -2.58842134,
          -0.984742641,
          -0.372579575,
          -0.140491039,
          -0.0528654754,
          -0.0198670533,
          -0.00746010616,
          -0.0027998744,
          -0.00105050008,
          -0.000394065806,
          -0.000147804734,
          -5.54338185e-05,
          -2.07893318e-05,
          -7.79638594e-06,
          -2.92373534e-06,
          -1.09642201e-06,
          -4.11163228e-07,
          -1.54187376e-07,
          -5.78205359e-08,
          -2.16827658e-08,
          -8.13105228e-09,
          -3.04914827e-09,
        ],
      ),
      ReverbMode.hall: (
        start: 2262,
        left: [
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
        ],
        right: [
          -543.823242,
          -305.900574,
          -133.831497,
          -53.7715874,
          -20.8364906,
          -7.93971062,
          -3.00102139,
          -1.12981367,
          -0.424510896,
          -0.159347355,
          -0.0597844645,
          -0.0224246494,
          -0.00841027033,
          -0.00315404381,
          -0.0011828026,
          -0.000443557743,
          -0.000166335434,
          -6.23760207e-05,
          -2.33910541e-05,
          -8.77165348e-06,
          -3.28937176e-06,
          -1.23351469e-06,
          -4.62568039e-07,
          -1.73463036e-07,
          -6.50486385e-08,
          -2.43932394e-08,
          -9.14746501e-09,
          -3.43029938e-09,
          -1.28636224e-09,
          -4.82385853e-10,
          -1.80894688e-10,
          -6.7835508e-11,
        ],
      ),
      ReverbMode.plate: (
        start: 118,
        left: [
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
        ],
        right: [
          -483.398438,
          -60.4248047,
          -7.55310059,
          -0.944137573,
          -0.118017197,
          -0.0147521496,
          -0.0018440187,
          -0.000230502337,
          -2.88127922e-05,
          -3.60159902e-06,
          -4.50199877e-07,
          -5.62749847e-08,
          -7.03437308e-09,
          -8.79296636e-10,
          -1.09912079e-10,
          -1.37390099e-11,
          -1.71737624e-12,
          -2.1467203e-13,
          -2.68340038e-14,
          -3.35425089e-15,
          -4.19281679e-16,
          -5.24105309e-17,
          -6.55163855e-18,
          -8.19277109e-19,
          -1.02731897e-19,
          -1.31637531e-20,
          -1.96773484e-21,
          -5.68232489e-22,
          -3.93294695e-22,
          -3.71427471e-22,
          -3.68694049e-22,
          -3.68352402e-22,
        ],
      ),
      ReverbMode.tapDelay: (
        start: 3474,
        left: [
          -4687.5,
          -1904.29688,
          -773.620605,
          -314.283386,
          -127.677628,
          -51.8690376,
          -21.0717964,
          -8.56041718,
          -3.47766948,
          -1.41280317,
          -0.573951304,
          -0.233167723,
          -0.0947243869,
          -0.0384817831,
          -0.0156332236,
          -0.0063509969,
          -0.00258009252,
          -0.00104816258,
          -0.000425816048,
          -0.000172987769,
          -7.02762845e-05,
          -2.85497408e-05,
          -1.15983321e-05,
          -4.71182238e-06,
          -1.9141778e-06,
          -7.77634739e-07,
          -3.15914122e-07,
          -1.28340105e-07,
          -5.21381693e-08,
          -2.11811315e-08,
          -8.60483507e-09,
          -3.49571416e-09,
        ],
        right: [
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
        ],
      ),
    };

void main() {
  group('silence', () {
    for (final mode in ReverbMode.values) {
      test('silence in -> silence out in $mode, inactive after mute', () {
        final model = BReverbModel.createBReverbModel(mode, false);
        expect(model.isOpen(), isFalse);
        model.open();
        expect(model.isOpen(), isTrue);
        model.setParameters(5, 5);
        final silence = Int16List(256);
        final outL = Int16List(256)..fillRange(0, 256, 12345);
        final outR = Int16List(256)..fillRange(0, 256, -12345);
        expect(model.process(silence, silence, outL, outR, 256), isTrue);
        expect(outL.every((s) => s == 0), isTrue);
        expect(outR.every((s) => s == 0), isTrue);
        expect(model.isActive(), isFalse);

        // Feed an impulse so the buffers hold a tail, then mute.
        final inL = Int16List(256)..[0] = 30000;
        final inR = Int16List(256)..[0] = 30000;
        model.process(inL, inR, outL, outR, 256);
        model.mute();
        expect(model.isActive(), isFalse);
        model.process(silence, silence, outL, outR, 256);
        expect(outL.every((s) => s == 0), isTrue);
        expect(outR.every((s) => s == 0), isTrue);
        model.close();
        expect(model.isOpen(), isFalse);
        // process while closed mutes the outputs and returns true.
        outL.fillRange(0, 256, 777);
        outR.fillRange(0, 256, 777);
        expect(model.process(inL, inR, outL, outR, 256), isTrue);
        expect(outL.every((s) => s == 0), isTrue);
        expect(outR.every((s) => s == 0), isTrue);
      });
    }
  });

  group('impulse response', () {
    for (final mode in ReverbMode.values) {
      test('nonzero decaying tail and deterministic repeat in $mode', () {
        // 16384 frames: at 4096 frames upstream's second-half peak is
        // legitimately higher (late comb taps have not fired yet in
        // some modes, verified against the C++ probe), so the
        // half-vs-half decay check uses the longer horizon.
        final run = _impulseRun(mode, time: 5, level: 5, frames: 16384);
        final peakFirst = _peak(run.outL, 0, 8192) > _peak(run.outR, 0, 8192)
            ? _peak(run.outL, 0, 8192)
            : _peak(run.outR, 0, 8192);
        final peakSecond =
            _peak(run.outL, 8192, 16384) > _peak(run.outR, 8192, 16384)
            ? _peak(run.outL, 8192, 16384)
            : _peak(run.outR, 8192, 16384);
        expect(peakFirst, greaterThan(0), reason: 'nonzero first half');
        expect(
          peakSecond,
          lessThan(peakFirst),
          reason: 'decaying envelope: $peakSecond < $peakFirst',
        );

        final repeat = _impulseRun(mode, time: 5, level: 5, frames: 16384);
        expect(repeat.outL, orderedEquals(run.outL));
        expect(repeat.outR, orderedEquals(run.outR));
      });

      test('C++ golden first 32 samples and first tap window in $mode', () {
        final run = _impulseRun(mode, time: 5, level: 5, frames: 4096);
        // First 32 frames are all zero in every mode (upstream probe).
        expect(
          List<int>.generate(32, (i) => run.outL[i]),
          orderedEquals(_goldenFirst32[mode]!),
          reason: 'left first 32',
        );
        expect(
          List<int>.generate(32, (i) => run.outR[i]),
          orderedEquals(_goldenFirst32[mode]!),
          reason: 'right first 32',
        );
        final window = _goldenWindows[mode]!;
        final start = window.start;
        expect(
          List<int>.generate(32, (i) => run.outL[start + i]),
          orderedEquals(window.left),
          reason: 'left window at $start',
        );
        expect(
          List<int>.generate(32, (i) => run.outR[start + i]),
          orderedEquals(window.right),
          reason: 'right window at $start',
        );
      });
    }
  });

  group('parameter extremes', () {
    for (final mode in ReverbMode.values) {
      for (final mt32Compatible in [false, true]) {
        test('bounded output in $mode (mt32=$mt32Compatible) at extremes', () {
          for (final (time, level) in [
            (0, 0),
            (0, 7),
            (7, 0),
            (7, 7),
            (1, 1),
          ]) {
            final model = BReverbModel.createBReverbModel(mode, mt32Compatible);
            model.open();
            model.setParameters(time, level);
            const frames = 1024;
            final inL = Int16List(frames);
            final inR = Int16List(frames);
            for (var i = 0; i < frames; i++) {
              inL[i] = i.isEven ? 32767 : -32768;
              inR[i] = i.isEven ? -32768 : 32767;
            }
            final outL = Int16List(frames);
            final outR = Int16List(frames);
            expect(model.process(inL, inR, outL, outR, frames), isTrue);
            for (final s in outL) {
              expect(s.abs(), lessThanOrEqualTo(32767));
            }
            for (final s in outR) {
              expect(s.abs(), lessThanOrEqualTo(32767));
            }
            model.close();
          }
        });
      }
    }
  });

  test('isMT32Compatible distinguishes the settings tables', () {
    final mt32Model = BReverbModel.createBReverbModel(ReverbMode.room, true);
    final cm32lModel = BReverbModel.createBReverbModel(ReverbMode.room, false);
    expect(mt32Model.isMT32Compatible(ReverbMode.room), isTrue);
    expect(cm32lModel.isMT32Compatible(ReverbMode.room), isFalse);
    // Identity is against the same mode's MT-32 settings entry.
    expect(mt32Model.isMT32Compatible(ReverbMode.hall), isFalse);
  });

  test('sublist views process at the provided offset', () {
    final mode = ReverbMode.hall;
    final run = _impulseRun(mode, time: 5, level: 5, frames: 4096);
    final model = BReverbModel.createBReverbModel(mode, false);
    model.open();
    model.setParameters(5, 5);
    const frames = 4096;
    final backingInL = Int16List(frames + 16);
    final backingInR = Int16List(frames + 16);
    backingInL[16] = 30000;
    backingInR[16] = 30000;
    final backingOutL = Int16List(frames + 16)..fillRange(0, 32, 999);
    final backingOutR = Int16List(frames + 16)..fillRange(0, 32, 999);
    final inL = Int16List.sublistView(backingInL, 16);
    final inR = Int16List.sublistView(backingInR, 16);
    final outL = Int16List.sublistView(backingOutL, 16);
    final outR = Int16List.sublistView(backingOutR, 16);
    model.process(inL, inR, outL, outR, frames);
    expect(Int16List.sublistView(backingOutL, 16), orderedEquals(run.outL));
    expect(Int16List.sublistView(backingOutR, 16), orderedEquals(run.outR));
  });
  group('float silence', () {
    for (final mode in ReverbMode.values) {
      test('silence in -> near-silence out in $mode, inactive', () {
        final model = BReverbModel.createBReverbModelFloat(mode, false);
        expect(model.isOpen(), isFalse);
        model.open();
        expect(model.isOpen(), isTrue);
        model.setParameters(5, 5);
        final silence = Float32List(256);
        final outL = Float32List(256)..fillRange(0, 256, 12345.0);
        final outR = Float32List(256)..fillRange(0, 256, -12345.0);
        expect(model.processFloat(silence, silence, outL, outR, 256), isTrue);
        // Upstream float addDCBias leaks ~1e-20-scale values (plate
        // reaches ~1e-21 through its early tap), so silence is
        // asserted against the 0.001 sampleValueThreshold, not 0.
        for (final s in outL) {
          expect(s.abs(), lessThanOrEqualTo(0.001));
        }
        for (final s in outR) {
          expect(s.abs(), lessThanOrEqualTo(0.001));
        }
        expect(model.isActive(), isFalse);

        // Feed an impulse so the buffers hold a tail, then mute.
        final inL = Float32List(256)..[0] = 30000.0;
        final inR = Float32List(256)..[0] = 30000.0;
        model.processFloat(inL, inR, outL, outR, 256);
        model.mute();
        expect(model.isActive(), isFalse);
        model.processFloat(silence, silence, outL, outR, 256);
        for (final s in outL) {
          expect(s.abs(), lessThanOrEqualTo(0.001));
        }
        for (final s in outR) {
          expect(s.abs(), lessThanOrEqualTo(0.001));
        }
        model.close();
        expect(model.isOpen(), isFalse);
        // processFloat while closed mutes the outputs and returns true.
        outL.fillRange(0, 256, 777.0);
        outR.fillRange(0, 256, 777.0);
        expect(model.processFloat(inL, inR, outL, outR, 256), isTrue);
        expect(outL.every((s) => s == 0.0), isTrue);
        expect(outR.every((s) => s == 0.0), isTrue);
      });
    }
  });

  group('float impulse response', () {
    for (final mode in ReverbMode.values) {
      test('nonzero decaying tail and deterministic repeat in $mode', () {
        final run = _impulseRunFloat(mode, time: 5, level: 5, frames: 16384);
        final peakFirst =
            _peakFloat(run.outL, 0, 8192) > _peakFloat(run.outR, 0, 8192)
            ? _peakFloat(run.outL, 0, 8192)
            : _peakFloat(run.outR, 0, 8192);
        final peakSecond =
            _peakFloat(run.outL, 8192, 16384) >
                _peakFloat(run.outR, 8192, 16384)
            ? _peakFloat(run.outL, 8192, 16384)
            : _peakFloat(run.outR, 8192, 16384);
        expect(peakFirst, greaterThan(0), reason: 'nonzero first half');
        expect(
          peakSecond,
          lessThan(peakFirst),
          reason: 'decaying envelope: $peakSecond < $peakFirst',
        );

        final repeat = _impulseRunFloat(mode, time: 5, level: 5, frames: 16384);
        expect(repeat.outL, orderedEquals(run.outL));
        expect(repeat.outR, orderedEquals(run.outR));
      });

      test('C++ golden first tap window within 0.05 in $mode', () {
        final run = _impulseRunFloat(mode, time: 5, level: 5, frames: 4096);
        final window = _goldenWindowsFloat[mode]!;
        final start = window.start;
        for (var i = 0; i < 32; i++) {
          expect(
            (run.outL[start + i] - window.left[i]).abs(),
            lessThanOrEqualTo(0.05),
            reason: 'left window at $start offset $i',
          );
          expect(
            (run.outR[start + i] - window.right[i]).abs(),
            lessThanOrEqualTo(0.05),
            reason: 'right window at $start offset $i',
          );
        }
      });
    }
  });

  group('float parameter extremes', () {
    for (final mode in ReverbMode.values) {
      for (final mt32Compatible in [false, true]) {
        test('bounded output in $mode (mt32=$mt32Compatible) at extremes', () {
          for (final (time, level) in [
            (0, 0),
            (0, 7),
            (7, 0),
            (7, 7),
            (1, 1),
          ]) {
            final model = BReverbModel.createBReverbModelFloat(
              mode,
              mt32Compatible,
            );
            model.open();
            model.setParameters(time, level);
            const frames = 1024;
            final inL = Float32List(frames);
            final inR = Float32List(frames);
            for (var i = 0; i < frames; i++) {
              inL[i] = i.isEven ? 32767.0 : -32768.0;
              inR[i] = i.isEven ? -32768.0 : 32767.0;
            }
            final outL = Float32List(frames);
            final outR = Float32List(frames);
            expect(model.processFloat(inL, inR, outL, outR, frames), isTrue);
            for (final s in outL) {
              expect(s.isFinite, isTrue);
              // Upstream float reverb never clips; assert only a
              // sane finite envelope (no runaway feedback).
              expect(s.abs(), lessThan(500000));
            }
            for (final s in outR) {
              expect(s.isFinite, isTrue);
              expect(s.abs(), lessThan(500000));
            }
            model.close();
          }
        });
      }
    }
  });

  test('mismatched-renderer overloads return false', () {
    final floatModel = BReverbModel.createBReverbModelFloat(
      ReverbMode.room,
      false,
    );
    floatModel.open();
    expect(
      floatModel.process(
        Int16List(4),
        Int16List(4),
        Int16List(4),
        Int16List(4),
        4,
      ),
      isFalse,
    );
    final intModel = BReverbModel.createBReverbModel(ReverbMode.room, false);
    intModel.open();
    expect(
      intModel.processFloat(
        Float32List(4),
        Float32List(4),
        Float32List(4),
        Float32List(4),
        4,
      ),
      isFalse,
    );
  });

  test('float sublist views process at the provided offset', () {
    final mode = ReverbMode.hall;
    final run = _impulseRunFloat(mode, time: 5, level: 5, frames: 4096);
    final model = BReverbModel.createBReverbModelFloat(mode, false);
    model.open();
    model.setParameters(5, 5);
    const frames = 4096;
    final backingInL = Float32List(frames + 16);
    final backingInR = Float32List(frames + 16);
    backingInL[16] = 30000.0;
    backingInR[16] = 30000.0;
    final backingOutL = Float32List(frames + 16)..fillRange(0, 32, 999.0);
    final backingOutR = Float32List(frames + 16)..fillRange(0, 32, 999.0);
    final inL = Float32List.sublistView(backingInL, 16);
    final inR = Float32List.sublistView(backingInR, 16);
    final outL = Float32List.sublistView(backingOutL, 16);
    final outR = Float32List.sublistView(backingOutR, 16);
    model.processFloat(inL, inR, outL, outR, frames);
    expect(Float32List.sublistView(backingOutL, 16), orderedEquals(run.outL));
    expect(Float32List.sublistView(backingOutR, 16), orderedEquals(run.outR));
  });
}
