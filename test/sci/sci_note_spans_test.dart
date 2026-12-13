import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';
import 'package:flutter_agigame/sci/engine/sci_note_spans.dart';

SciMidiTrack buildTrack(List<SciMidiEvent> events, {int totalTicks = 100}) {
  return SciMidiTrack(
    variant: SciMidiHeaderVariant.late,
    headerSize: 33,
    flagsByte: 0,
    hasDigitalSample: false,
    sampleFlagSetButNoData: false,
    sample: null,
    channels: const [],
    events: events,
    cues: const [],
    loopTick: null,
    totalTicks: totalTicks,
    hasEndOfTrack: true,
    isTruncated: false,
    truncatedTail: Uint8List(0),
  );
}

SciMidiEvent noteOn(int tick, int channel, int pitch, int velocity) =>
    SciMidiEvent(
      tick: tick,
      kind: SciMidiEventKind.noteOn,
      channel: channel,
      status: 0x90 | channel,
      data1: pitch,
      data2: velocity,
    );

SciMidiEvent noteOff(int tick, int channel, int pitch) => SciMidiEvent(
  tick: tick,
  kind: SciMidiEventKind.noteOff,
  channel: channel,
  status: 0x80 | channel,
  data1: pitch,
  data2: 0,
);

void main() {
  group('sciNoteSpans', () {
    test('pairs a basic note on/off', () {
      final spans = sciNoteSpans(
        buildTrack([noteOn(10, 0, 60, 100), noteOff(40, 0, 60)]),
      );
      expect(spans, hasLength(1));
      expect(spans.single.channel, 0);
      expect(spans.single.pitch, 60);
      expect(spans.single.startTick, 10);
      expect(spans.single.endTick, 40);
      expect(spans.single.velocity, 100);
    });

    test('velocity-0 note-on closes a span', () {
      final spans = sciNoteSpans(
        buildTrack([noteOn(0, 1, 64, 80), noteOn(30, 1, 64, 0)]),
      );
      expect(spans, hasLength(1));
      expect(spans.single.endTick, 30);
    });

    test('overlapping same-pitch notes pair FIFO', () {
      final spans = sciNoteSpans(
        buildTrack([
          noteOn(0, 0, 60, 100),
          noteOn(10, 0, 60, 70),
          noteOff(20, 0, 60),
          noteOff(50, 0, 60),
        ]),
      );
      expect(spans, hasLength(2));
      expect(spans[0].startTick, 0);
      expect(spans[0].endTick, 20);
      expect(spans[0].velocity, 100);
      expect(spans[1].startTick, 10);
      expect(spans[1].endTick, 50);
      expect(spans[1].velocity, 70);
    });

    test('unclosed notes end at totalTicks', () {
      final spans = sciNoteSpans(
        buildTrack([noteOn(90, 2, 72, 90)], totalTicks: 120),
      );
      expect(spans, hasLength(1));
      expect(spans.single.endTick, 120);
    });

    test('zero-length spans clamp to one tick', () {
      final spans = sciNoteSpans(
        buildTrack([noteOn(10, 0, 60, 100), noteOff(10, 0, 60)]),
      );
      expect(spans.single.endTick, 11);
    });

    test('ignores non-note events and stray note-offs', () {
      final spans = sciNoteSpans(
        buildTrack([
          const SciMidiEvent(
            tick: 0,
            kind: SciMidiEventKind.controlChange,
            channel: 0,
            status: 0xB0,
            data1: 7,
            data2: 127,
          ),
          noteOff(5, 0, 60),
          noteOn(10, 0, 60, 100),
          const SciMidiEvent(
            tick: 15,
            kind: SciMidiEventKind.programChange,
            channel: 0,
            status: 0xC0,
            data1: 3,
          ),
          noteOff(20, 0, 60),
        ]),
      );
      expect(spans, hasLength(1));
      expect(spans.single.startTick, 10);
      expect(spans.single.endTick, 20);
    });

    test('sorted by start tick, channel, pitch', () {
      final spans = sciNoteSpans(
        buildTrack([
          noteOn(10, 1, 60, 100),
          noteOn(10, 0, 65, 100),
          noteOn(0, 0, 60, 100),
          noteOff(20, 1, 60),
          noteOff(20, 0, 65),
          noteOff(20, 0, 60),
        ]),
      );
      expect(spans.map((s) => (s.startTick, s.channel, s.pitch)).toList(), [
        (0, 0, 60),
        (10, 0, 65),
        (10, 1, 60),
      ]);
    });
  });
}
