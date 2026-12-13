// Offline MT-32 renderer test over a fake synth session: the fake
// records SysEx/short messages and fills rendered frames with a
// constant nonzero value, so frame math, the patch dump, and the
// no-dispose ownership rule can all be asserted without ROMs.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/midi/mt32_synth_session.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_renderer.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';

/// Fake synth: records every message, renders a constant level.
class _FakeSynth implements Mt32SynthSession {
  final List<Uint8List> sysExMessages = [];
  final List<(int, int, int)> shortMessages = [];
  bool disposed = false;

  @override
  int get nativeSampleRate => 44100;

  @override
  int get droppedMessageCount => 0;

  @override
  void sendShortMessage(int status, int data1, int data2) {
    shortMessages.add((status, data1, data2));
  }

  @override
  void sendSysEx(Uint8List bytes) {
    sysExMessages.add(Uint8List.fromList(bytes));
  }

  @override
  void sendSysExNow(Uint8List bytes) => sendSysEx(bytes);

  @override
  void renderInt16(Int16List out, int frames) {
    for (var i = 0; i < frames * 2; i++) {
      out[i] = 1234;
    }
  }

  @override
  void dispose() {
    disposed = true;
  }
}

/// Minimal 2-timbre patch in the streaming-test builder shape
/// (492 + 2*246 bytes; volume 42, reverb index 3).
Uint8List patch001Bytes() {
  const timbres = 2;
  final size = kSciMt32HeaderSize + kSciMt32TimbreRecordSize * timbres;
  final buf = Uint8List(size);
  buf[60] = 42;
  buf[61] = 0;
  buf[62] = 3;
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
  assert(SciMt32Patch.classify(buf) == SciMt32PatchKind.mt32);
  return buf;
}

/// Short late-header track: MT-32 channel 1 (mask 0x01), program 0,
/// note on at tick 30, off at tick 60, end-of-track at 60.
SciMidiTrack _track() {
  final channels = <SciMidiChannelInit>[
    for (var i = 0; i < 16; i++)
      SciMidiChannelInit(
        channel: i,
        rawBytes: [0, i == 1 ? 0x01 : 0x00],
        requestedVoices: 0,
        playMask: i == 1 ? 0x01 : 0x00,
      ),
  ];
  return SciMidiTrack(
    variant: SciMidiHeaderVariant.late,
    headerSize: 33,
    flagsByte: 0,
    hasDigitalSample: false,
    sampleFlagSetButNoData: false,
    sample: null,
    channels: channels,
    events: const [
      SciMidiEvent(
        tick: 0,
        kind: SciMidiEventKind.programChange,
        channel: 1,
        status: 0xC1,
        data1: 0,
      ),
      SciMidiEvent(
        tick: 30,
        kind: SciMidiEventKind.noteOn,
        channel: 1,
        status: 0x91,
        data1: 60,
        data2: 100,
      ),
      SciMidiEvent(
        tick: 60,
        kind: SciMidiEventKind.noteOff,
        channel: 1,
        status: 0x81,
        data1: 60,
        data2: 0,
      ),
      SciMidiEvent(
        tick: 60,
        kind: SciMidiEventKind.endOfTrack,
        channel: -1,
        status: 0xFC,
      ),
    ],
    cues: const [],
    loopTick: null,
    totalTicks: 60,
    hasEndOfTrack: true,
    isTruncated: false,
    truncatedTail: Uint8List(0),
  );
}

void main() {
  group('sciMt32RenderTrack', () {
    test('renders source frames, dumps patch, does not dispose synth', () {
      final synth = _FakeSynth();
      final patch = SciMt32Patch.parse(patch001Bytes());
      final result = sciMt32RenderTrack(_track(), patch, synth);

      // (60 ticks + 30 tail) at 60 Hz -> 90 * 44100 / 60 = 66150 frames.
      expect(result.sampleRate, 44100);
      expect(result.totalFrames, 66150);
      expect(result.pcm.length, result.totalFrames * 2);
      expect(result.peakAbs, greaterThan(0));

      // The patch dump went out as SysEx via driver.open()...
      expect(synth.sysExMessages, isNotEmpty);
      // ...and the synth session is caller-owned: never disposed.
      expect(synth.disposed, isFalse);
      expect(synth.shortMessages, isNotEmpty);
    });

    test('maxSeconds caps the rendered frames', () {
      final synth = _FakeSynth();
      final patch = SciMt32Patch.parse(patch001Bytes());
      final result = sciMt32RenderTrack(_track(), patch, synth, maxSeconds: 1);

      expect(result.totalFrames, 44100);
      expect(result.pcm.length, 44100 * 2);
      expect(result.peakAbs, greaterThan(0));
      expect(synth.disposed, isFalse);
    });

    test('sciMt32RenderToWav encodes a stereo WAV', () {
      final synth = _FakeSynth();
      final patch = SciMt32Patch.parse(patch001Bytes());
      final result = sciMt32RenderTrack(_track(), patch, synth, maxSeconds: 1);
      final wav = sciMt32RenderToWav(result);
      expect(wav.length, 44 + result.pcm.length * 2);
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
    });
  });
}
