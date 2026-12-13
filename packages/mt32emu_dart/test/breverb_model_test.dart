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
}
