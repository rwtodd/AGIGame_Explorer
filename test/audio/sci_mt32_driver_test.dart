// Stage M1: SciMt32Driver conformance over a recording fake sink.
//
// All fixtures are synthetic (no Sierra bytes asserted). open() is
// compared against sciMt32InitSequence bytes, never pasted goldens;
// part-assignment vectors are hand-computed from the documented mapping.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_driver.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_sysex.dart';
import 'package:flutter_agigame/audio/midi/sierra_midi_device.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';

/// Recording fake [SciMt32MessageSink]. Queued ([sendSysEx]) vs
/// immediate ([sendSysExNow]) SysEx are recorded separately: the
/// patch dump must arrive via Now only.
final class FakeSink implements SciMt32MessageSink {
  final List<(int, int, int)> short = [];

  /// Queued SysEx (sendSysEx): part assignment, in-stream SysEx.
  final List<Uint8List> sysex = [];

  /// Immediate SysEx (sendSysExNow): the open() patch dump.
  final List<Uint8List> sysexNow = [];

  @override
  void sendShortMessage(int status, int data1, int data2) {
    short.add((status, data1, data2));
  }

  @override
  void sendSysEx(Uint8List bytes) {
    sysex.add(Uint8List.fromList(bytes));
  }

  @override
  void sendSysExNow(Uint8List bytes) {
    sysexNow.add(Uint8List.fromList(bytes));
  }

  void clear() {
    short.clear();
    sysex.clear();
    sysexNow.clear();
  }
}

/// Minimal patch fixture from the M0 test builder shape: 2 timbres,
/// no optional sections, reverb index 3, volume 42.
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

SciMidiTrack makeTrack({
  SciMidiHeaderVariant variant = SciMidiHeaderVariant.late,
  int flagsByte = 0,
  SciMidiSoundFormat soundFormat = SciMidiSoundFormat.sci0,
  Map<int, int> lateMasks = const {},
  Map<int, int> lateVoices = const {},
  Map<int, int> earlyRaw = const {},
}) {
  final channels = <SciMidiChannelInit>[];
  for (var i = 0; i < 16; i++) {
    if (variant == SciMidiHeaderVariant.late) {
      final mask = lateMasks[i] ?? 0;
      channels.add(SciMidiChannelInit(
        channel: i,
        rawBytes: [lateVoices[i] ?? 0, mask],
        requestedVoices: 0,
        playMask: mask,
      ));
    } else {
      final raw = earlyRaw[i] ?? 0;
      channels.add(SciMidiChannelInit(
        channel: i,
        rawBytes: [raw],
        requestedVoices: (raw >> 4) & 0x0F,
        playMask: raw & 0x0F,
        hasControlFlag: (raw & 8) != 0,
      ));
    }
  }
  return SciMidiTrack(
    variant: variant,
    headerSize: variant == SciMidiHeaderVariant.late ? 33 : 17,
    flagsByte: flagsByte,
    soundFormat: soundFormat,
    hasDigitalSample: false,
    sampleFlagSetButNoData: false,
    sample: null,
    channels: channels,
    events: const [],
    cues: const [],
    loopTick: null,
    totalTicks: 0,
    hasEndOfTrack: false,
    isTruncated: false,
    truncatedTail: Uint8List(0),
  );
}

SciMidiEvent cc(int channel, int controller, int value) => SciMidiEvent(
      tick: 0,
      kind: SciMidiEventKind.controlChange,
      channel: channel,
      status: 0xB0 | channel,
      data1: controller,
      data2: value,
    );

/// Extracts the 9 data bytes of the last SysEx addressed to 0x10000D.
Uint8List partAssignmentOf(FakeSink sink) {
  expect(sink.sysex, isNotEmpty);
  final bytes = sink.sysex.last;
  // F0 41 10 16 12 a1 a2 a3 data... checksum F7
  expect(bytes[0], 0xF0);
  expect(bytes[1], 0x41);
  expect(bytes[2], 0x10);
  expect(bytes[3], 0x16);
  expect(bytes[4], 0x12);
  final addr = (bytes[5] << 16) | (bytes[6] << 8) | bytes[7];
  expect(addr, 0x10000D);
  expect(bytes.last, 0xF7);
  return Uint8List.fromList(bytes.sublist(8, bytes.length - 2));
}

void main() {
  group('SciMt32Driver', () {
    test('open() emits init sequence in order plus default reverb', () {
      final patch = makePatch();
      final sink = FakeSink();
      SciMt32Driver(patch: patch, sink: sink).open();

      final expected = sciMt32InitSequence(patch).map((m) => m.toBytes()).toList();
      final reverb = sciMt32ReverbMessage(patch, 3)!.toBytes();
      // The dump bypasses the queue: all via sendSysExNow, nothing queued.
      expect(sink.sysex, isEmpty);
      expect(sink.sysexNow.length, expected.length + 1);
      for (var i = 0; i < expected.length; i++) {
        expect(sink.sysexNow[i], expected[i], reason: 'init message $i');
      }
      expect(sink.sysexNow.last, reverb);
    });

    test('open() is idempotent-shaped (full re-init on second call)', () {
      final patch = makePatch();
      final sink = FakeSink();
      final d = SciMt32Driver(patch: patch, sink: sink);
      d.open();
      final count = sink.sysexNow.length;
      d.open();
      expect(sink.sysexNow.length, count * 2);
      expect(sink.sysex, isEmpty);
    });

    test('initTrack part assignment stays on the queued path', () {
      final patch = makePatch();
      final sink = FakeSink();
      final d = SciMt32Driver(patch: patch, sink: sink);
      d.open();
      sink.clear();
      d.initTrack(makeTrack(lateMasks: {1: 0x01}));
      expect(sink.sysexNow, isEmpty);
      expect(sink.sysex, hasLength(1));
      expect(partAssignmentOf(sink), [
        1, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10,
      ]);
    });

    test('capabilities: mt32 filter, 32 partials, patch bank required', () {
      final d = SciMt32Driver(patch: makePatch(), sink: FakeSink());
      final caps = d.capabilities;
      expect(caps.channelFilterDevice, SciMidiDevice.mt32);
      expect(caps.polyphony, 32);
      expect(caps.requiresPatchBank, isTrue);
      final SierraMidiDevice asDevice = d;
      expect(asDevice.masterVolume, 15);
    });

    test('initTrack late assignment vector incl. rhythm bit', () {
      final sink = FakeSink();
      final d = SciMt32Driver(patch: makePatch(), sink: sink);
      d.open();
      sink.clear();

      // Channels 1,4 play (MT-32 bit 0x01); ch 3 has only other bits.
      // Channel 9 is the PQ2 shape: mask byte 0, rhythm-enable 0x80 in
      // the VOICES byte (regression: testing playMask here silently
      // unassigned the rhythm part).
      final track = makeTrack(
        lateMasks: {1: 0x01, 3: 0x04, 4: 0x81, 9: 0x00},
        lateVoices: {9: 0x80},
      );
      d.initTrack(track);

      expect(partAssignmentOf(sink), [
        1, 0x10, 0x10, 4, 0x10, 0x10, 0x10, 0x10, 9,
      ]);
    });

    test('initTrack caps gate (flagsByte 1 late): reverb reset, no assignment',
        () {
      final sink = FakeSink();
      final d = SciMt32Driver(patch: makePatch(), sink: sink);
      d.open();
      sink.clear();

      final track = makeTrack(flagsByte: 1);
      d.initTrack(track);

      // Reverb was already at default after open: only the assignment
      // would send; the gate suppresses it entirely.
      expect(sink.sysex, isEmpty);
      expect(d.currentReverbIndex, 3);
    });

    test('initTrack flagsByte 2 late: assignment sent', () {
      final sink = FakeSink();
      final d = SciMt32Driver(patch: makePatch(), sink: sink);
      d.open();
      sink.clear();

      final track = makeTrack(flagsByte: 2, lateMasks: {2: 0x01});
      d.initTrack(track);

      expect(sink.sysex, hasLength(1));
      expect(partAssignmentOf(sink), [
        0x10, 2, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10,
      ]);
    });

    test('initTrack reverb reset fires when current != default', () {
      final sink = FakeSink();
      final d = SciMt32Driver(patch: makePatch(), sink: sink);
      d.open();
      d.setReverb(5);
      sink.clear();

      d.initTrack(makeTrack());
      expect(sink.sysex, hasLength(2)); // reverb reset + assignment
      expect(d.currentReverbIndex, 3);
    });

    test('initTrack early vector: rhythm port consumes writePos', () {
      final sink = FakeSink();
      final d = SciMt32Driver(patch: makePatch(), sink: sink);
      d.open();
      sink.clear();

      // Ch 2 melodic (bit0), ch 5 rhythm port (bits 3+0), ch 7 pure
      // control (bit3 only), ch 3 no bits. Melodic slots: ch2 at 0,
      // then rhythm increments writePos to 2, leaving msg[1] = 0x10.
      final track = makeTrack(
        variant: SciMidiHeaderVariant.early,
        earlyRaw: {2: 0x21, 5: 0x29, 7: 0x28, 3: 0x00},
      );
      d.initTrack(track);

      expect(partAssignmentOf(sink), [
        2, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 5,
      ]);
    });

    test('initTrack early writePos bound: >9 melodic ignored, not a throw',
        () {
      final sink = FakeSink();
      final d = SciMt32Driver(patch: makePatch(), sink: sink);
      d.open();
      sink.clear();

      final raw = <int, int>{
        for (var i = 0; i < 9; i++) i: 0x21,
        10: 0x21, // 10th melodic: no slot left
      };
      final track = makeTrack(
        variant: SciMidiHeaderVariant.early,
        earlyRaw: raw,
      );
      d.initTrack(track);

      expect(partAssignmentOf(sink), [
        0, 1, 2, 3, 4, 5, 6, 7, 8,
      ]);
    });

    test('initTrack SCI1 is a complete no-op', () {
      final sink = FakeSink();
      final d = SciMt32Driver(patch: makePatch(), sink: sink);
      d.open();
      d.setReverb(5);
      sink.clear();

      d.initTrack(makeTrack(soundFormat: SciMidiSoundFormat.sci1MultiTrack));
      expect(sink.sysex, isEmpty);
      expect(d.currentReverbIndex, 5); // reverb reset also skipped
    });

    test('CC7 scaling: stored, scaled, never-to-zero quirk, master 0', () {
      final sink = FakeSink();
      final d = SciMt32Driver(patch: makePatch(), sink: sink);
      d.open();
      sink.clear();

      // Default master 15: value passes through.
      d.handleEvent(cc(2, 0x07, 100));
      expect(sink.short, [(0xB2, 0x07, 100)]);

      // Master 7: 100 * 7 = 700 ~/ 15 = 46.
      d.setMasterVolume(7);
      sink.clear();
      d.handleEvent(cc(2, 0x07, 100));
      expect(sink.short, [(0xB2, 0x07, 46)]);

      // Quirk: value 1, master 7 => 7 ~/ 15 = 0 => bumped to 1.
      sink.clear();
      d.handleEvent(cc(2, 0x07, 1));
      expect(sink.short, [(0xB2, 0x07, 1)]);

      // Master 0: scales to exactly 0.
      d.setMasterVolume(0);
      sink.clear();
      d.handleEvent(cc(2, 0x07, 100));
      expect(sink.short, [(0xB2, 0x07, 0)]);
    });

    test('setMasterVolume re-sends only known channels 1..9', () {
      final sink = FakeSink();
      final d = SciMt32Driver(patch: makePatch(), sink: sink);
      d.open();
      sink.clear();

      d.handleEvent(cc(2, 0x07, 90)); // known
      d.handleEvent(cc(11, 0x07, 90)); // known but outside 1..9
      sink.clear();

      d.setMasterVolume(15);
      expect(sink.short, [(0xB2, 0x07, 90)]);
      expect(d.masterVolume, 15);
    });

    test('CC 0x50 SetReverb: consumed, 127 selects patch default', () {
      final patch = makePatch(); // default reverb index 3
      final sink = FakeSink();
      final d = SciMt32Driver(patch: patch, sink: sink);
      d.open();
      sink.clear();
      expect(d.currentReverbIndex, 3);

      d.handleEvent(cc(15, 0x50, 8));
      expect(sink.short, isEmpty);
      expect(sink.sysex, [sciMt32ReverbMessage(patch, 8)!.toBytes()]);
      expect(d.currentReverbIndex, 8);

      sink.clear();
      d.handleEvent(cc(15, 0x50, 127));
      expect(sink.sysex, [sciMt32ReverbMessage(patch, 3)!.toBytes()]);
      expect(d.currentReverbIndex, 3);

      // Same value again: consumed, no duplicate SysEx.
      sink.clear();
      d.handleEvent(cc(15, 0x50, 127));
      expect(sink.sysex, isEmpty);
      // Out-of-range index ignored, never thrown into the sequencer.
      d.handleEvent(cc(15, 0x50, 42));
      expect(sink.sysex, isEmpty);
      expect(d.currentReverbIndex, 3);
    });

    test('CC 0x4B (voice mapping) is swallowed', () {
      final sink = FakeSink();
      final d = SciMt32Driver(patch: makePatch(), sink: sink);
      d.open();
      sink.clear();

      d.handleEvent(cc(3, 0x4B, 7));
      expect(sink.short, isEmpty);
    });

    test('other CCs pass through; program/pitch/note passthrough', () {
      final sink = FakeSink();
      final d = SciMt32Driver(patch: makePatch(), sink: sink);
      d.open();
      sink.clear();

      d.handleEvent(cc(0, 0x0A, 64)); // pan: as-is
      d.handleEvent(SciMidiEvent(
        tick: 0,
        kind: SciMidiEventKind.programChange,
        channel: 0,
        status: 0xC0,
        data1: 12,
      ));
      d.handleEvent(SciMidiEvent(
        tick: 0,
        kind: SciMidiEventKind.pitchBend,
        channel: 1,
        status: 0xE1,
        data1: 0x12,
        data2: 0x54,
      ));
      d.handleEvent(SciMidiEvent(
        tick: 0,
        kind: SciMidiEventKind.noteOn,
        channel: 1,
        status: 0x91,
        data1: 60,
        data2: 90,
      ));

      expect(sink.short, [
        (0xB0, 0x0A, 64),
        (0xC0, 12, -1),
        (0xE1, 0x12, 0x54),
        (0x91, 60, 90),
      ]);
    });

    test('sysEx event forwarded whole; endOfTrack/system ignored', () {
      final sink = FakeSink();
      final d = SciMt32Driver(patch: makePatch(), sink: sink);
      d.open();
      sink.clear();

      d.handleEvent(SciMidiEvent(
        tick: 0,
        kind: SciMidiEventKind.sysEx,
        channel: -1,
        status: 0xF0,
        sysExBytes: [0xF0, 0x43, 0x12, 0x00, 0xF7],
      ));
      d.handleEvent(SciMidiEvent(
        tick: 0,
        kind: SciMidiEventKind.endOfTrack,
        channel: -1,
        status: 0xFC,
      ));
      d.handleEvent(SciMidiEvent(
        tick: 0,
        kind: SciMidiEventKind.system,
        channel: -1,
        status: 0xF8,
      ));

      expect(sink.sysex, [
        [0xF0, 0x43, 0x12, 0x00, 0xF7],
      ]);
    });

    test('allNotesOff on all 16 channels (CC123 + sustain off)', () {
      final sink = FakeSink();
      final d = SciMt32Driver(patch: makePatch(), sink: sink);
      d.open();
      sink.clear();

      d.allNotesOff();
      expect(sink.short, hasLength(32));
      for (var ch = 0; ch < 16; ch++) {
        expect(sink.short[2 * ch], (0xB0 | ch, 0x7B, 0));
        expect(sink.short[2 * ch + 1], (0xB0 | ch, 0x40, 0));
      }
    });

    test('setReverb only sends when changed', () {
      final sink = FakeSink();
      final d = SciMt32Driver(patch: makePatch(), sink: sink);
      d.open();
      sink.clear();

      d.setReverb(3); // already current from open()
      expect(sink.sysex, isEmpty);
      d.setReverb(4);
      expect(sink.sysex, hasLength(1));
      expect(d.currentReverbIndex, 4);
    });
  });
}
