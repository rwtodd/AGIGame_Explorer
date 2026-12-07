// Regression: a track that never issues a program change must still
// sound. initTrack now loads the default patch (13) into every mapped
// voice; without that, _voiceOn's "patch unchanged" shortcut never
// programmed the operators and default-patch sounds rendered silent
// (QFG1/87, KQ1-SCI 62/69/105, Iceman/278).

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_patch.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_renderer.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';

Uint8List sineRecord() {
  final b = Uint8List(28);
  b[0] = 0; // kbScaleLevel
  b[1] = 1; // frequencyMult
  b[2] = 0; // feedback
  b[3] = 15; // attack
  b[4] = 0; // sustain
  b[5] = 1; // envelopeType
  b[6] = 8; // decay
  b[7] = 8; // release
  b[8] = 63; // modulator totalLevel (silent)
  b[9] = 0;
  b[10] = 0;
  b[11] = 0;
  b[12] = 0; // algorithm 0
  b[13] = 0; // carrier kbScaleLevel
  b[14] = 1; // carrier frequencyMult
  b[15] = 0;
  b[16] = 15; // carrier attack
  b[17] = 0; // carrier sustain
  b[18] = 1; // carrier envelopeType
  b[19] = 8; // carrier decay
  b[20] = 8; // carrier release
  b[21] = 0; // carrier totalLevel (loud)
  b[22] = 0;
  b[23] = 0;
  b[24] = 0;
  b[25] = 0;
  b[26] = 0; // waveform sine
  b[27] = 0;
  return b;
}

SciAdlibBank makeSineBank() {
  final data = Uint8List(1344);
  for (var i = 0; i < 48; i++) {
    data.setRange(28 * i, 28 * i + 28, sineRecord());
  }
  return SciAdlibBank.fromBytes(data);
}

int peakOf(Int16List pcm) {
  var peak = 0;
  for (final s in pcm) {
    final a = s.abs();
    if (a > peak) peak = a;
  }
  return peak;
}

void main() {
  test('default-patch track with no program change renders audibly',
      () {
    final channels = [
      for (var i = 0; i < 16; i++)
        SciMidiChannelInit(
          channel: i,
          rawBytes: [i == 0 ? 2 : 0, i == 0 ? 0x04 : 0],
          requestedVoices: i == 0 ? 2 : 0,
          playMask: i == 0 ? 0x04 : 0,
        ),
    ];
    final track = SciMidiTrack(
      variant: SciMidiHeaderVariant.late,
      headerSize: 33,
      flagsByte: 0,
      hasDigitalSample: false,
      sampleFlagSetButNoData: false,
      sample: null,
      channels: channels,
      events: [
        SciMidiEvent(
            tick: 0,
            kind: SciMidiEventKind.noteOn,
            channel: 0,
            status: 0x90,
            data1: 69,
            data2: 100),
        SciMidiEvent(
            tick: 60,
            kind: SciMidiEventKind.noteOff,
            channel: 0,
            status: 0x80,
            data1: 69,
            data2: 0),
        SciMidiEvent(
            tick: 60,
            kind: SciMidiEventKind.endOfTrack,
            channel: -1,
            status: 0xFC),
      ],
      cues: const [],
      loopTick: null,
      totalTicks: 60,
      hasEndOfTrack: true,
      isTruncated: false,
      truncatedTail: Uint8List(0),
    );
    final result = sciAdLibRenderTrack(track, makeSineBank());
    expect(peakOf(result.pcm), greaterThan(100));
  });
}
