// SMF builder test: builds a small synthetic SciMidiTrack, encodes
// it with buildSciMidiFile, and parses the bytes back by walking
// VLQ deltas, asserting header fields, event order, x8 tick
// scaling, tempo/track-name/cue markers, SysEx framing, and a
// single trailing end-of-track.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/sci_midi_file_builder.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';

SciMidiTrack _track({bool withEndOfTrack = true}) {
  final channels = <SciMidiChannelInit>[
    for (var i = 0; i < 16; i++)
      SciMidiChannelInit(
        channel: i,
        rawBytes: const [0, 0],
        requestedVoices: 0,
        playMask: 0,
      ),
  ];
  final events = <SciMidiEvent>[
    const SciMidiEvent(
      tick: 0,
      kind: SciMidiEventKind.programChange,
      channel: 0,
      status: 0xC0,
      data1: 5,
    ),
    const SciMidiEvent(
      tick: 5,
      kind: SciMidiEventKind.sysEx,
      channel: -1,
      status: 0xF0,
      sysExBytes: [0xF0, 0x41, 0x10, 0x42, 0x12, 0xF7],
    ),
    const SciMidiEvent(
      tick: 7,
      kind: SciMidiEventKind.system,
      channel: -1,
      status: 0xF8,
    ),
    const SciMidiEvent(
      tick: 10,
      kind: SciMidiEventKind.noteOn,
      channel: 0,
      status: 0x90,
      data1: 60,
      data2: 100,
    ),
    const SciMidiEvent(
      tick: 20,
      kind: SciMidiEventKind.noteOff,
      channel: 0,
      status: 0x80,
      data1: 60,
      data2: 0,
    ),
    if (withEndOfTrack)
      const SciMidiEvent(
        tick: 30,
        kind: SciMidiEventKind.endOfTrack,
        channel: -1,
        status: 0xFC,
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
    events: events,
    cues: const [SciMidiCue(tick: 10, signal: 7)],
    loopTick: null,
    totalTicks: 30,
    hasEndOfTrack: withEndOfTrack,
    isTruncated: false,
    truncatedTail: Uint8List(0),
  );
}

class _ParsedEvent {
  final int tick;
  final int status;
  final int metaType;
  final List<int> data;
  const _ParsedEvent(this.tick, this.status, this.metaType, this.data);
  @override
  String toString() =>
      'tick=$tick status=0x${status.toRadixString(16)} meta=$metaType data=$data';
}

(int, int) _readVlq(Uint8List bytes, int pos) {
  var value = 0;
  while (true) {
    final b = bytes[pos++];
    value = (value << 7) | (b & 0x7F);
    if ((b & 0x80) == 0) return (value, pos);
  }
}

/// Parses the SMF header fields and walks the single track's events.
({int format, int nTracks, int division, List<_ParsedEvent> events}) _parseSmf(
  Uint8List bytes,
) {
  expect(ascii.decode(bytes.sublist(0, 4)), 'MThd');
  final headerLen = ByteData.sublistView(bytes, 4, 8).getUint32(0);
  expect(headerLen, 6);
  final format = ByteData.sublistView(bytes, 8, 10).getUint16(0);
  final nTracks = ByteData.sublistView(bytes, 10, 12).getUint16(0);
  final division = ByteData.sublistView(bytes, 12, 14).getUint16(0);
  expect(ascii.decode(bytes.sublist(14, 18)), 'MTrk');
  final trackLen = ByteData.sublistView(bytes, 18, 22).getUint32(0);
  expect(14 + 8 + trackLen, bytes.length);

  final events = <_ParsedEvent>[];
  var pos = 22;
  final end = 22 + trackLen;
  var tick = 0;
  while (pos < end) {
    final (delta, afterDelta) = _readVlq(bytes, pos);
    pos = afterDelta;
    tick += delta;
    final status = bytes[pos++];
    if (status == 0xFF) {
      final metaType = bytes[pos++];
      final (len, afterLen) = _readVlq(bytes, pos);
      pos = afterLen;
      events.add(
        _ParsedEvent(tick, status, metaType, bytes.sublist(pos, pos + len)),
      );
      pos += len;
    } else if (status == 0xF0) {
      final (len, afterLen) = _readVlq(bytes, pos);
      pos = afterLen;
      events.add(_ParsedEvent(tick, status, -1, bytes.sublist(pos, pos + len)));
      pos += len;
    } else {
      final dataCount = (status & 0xF0) == 0xC0 || (status & 0xF0) == 0xD0
          ? 1
          : 2;
      events.add(
        _ParsedEvent(tick, status, -1, bytes.sublist(pos, pos + dataCount)),
      );
      pos += dataCount;
    }
  }
  expect(pos, end);
  return (format: format, nTracks: nTracks, division: division, events: events);
}

void main() {
  group('buildSciMidiFile', () {
    test('header, scaled ticks, tempo, program, notes, cue marker, EOT', () {
      final parsed = _parseSmf(buildSciMidiFile(_track(), soundNumber: 42));
      expect(parsed.format, 0);
      expect(parsed.nTracks, 1);
      expect(parsed.division, 480);

      final events = parsed.events;
      // Tick order is non-decreasing in scaled (x8) ticks.
      for (var i = 1; i < events.length; i++) {
        expect(
          events[i].tick,
          greaterThanOrEqualTo(events[i - 1].tick),
          reason: 'event $i out of order',
        );
      }

      // Initial tempo meta at tick 0 (1000000 us/quarter).
      final tempo = events.firstWhere((e) => e.metaType == 0x51);
      expect(tempo.tick, 0);
      expect(tempo.data, [0x0F, 0x42, 0x40]);

      // Track-name meta.
      final name = events.firstWhere((e) => e.metaType == 0x03);
      expect(name.tick, 0);
      expect(ascii.decode(name.data), 'SCI sound 42');

      // SysEx at tick 5 -> scaled 40; payload excludes F0, keeps F7.
      final sysex = events.firstWhere((e) => e.status == 0xF0);
      expect(sysex.tick, 40);
      expect(sysex.data, [0x41, 0x10, 0x42, 0x12, 0xF7]);

      // Program change at tick 0, then note on/off at x8 ticks.
      final program = events.firstWhere((e) => (e.status & 0xF0) == 0xC0);
      expect(program.tick, 0);
      expect(program.status, 0xC0);
      expect(program.data, [5]);
      final noteOn = events.firstWhere((e) => (e.status & 0xF0) == 0x90);
      expect(noteOn.tick, 80);
      expect(noteOn.data, [60, 100]);
      final noteOff = events.firstWhere((e) => (e.status & 0xF0) == 0x80);
      expect(noteOff.tick, 160);
      expect(noteOff.data, [60, 0]);

      // System events are skipped: no 0xF8 anywhere.
      expect(events.any((e) => e.status == 0xF8), isFalse);

      // Cue marker at tick 10 -> scaled 80, text "cue 7".
      final marker = events.firstWhere((e) => e.metaType == 0x06);
      expect(marker.tick, 80);
      expect(ascii.decode(marker.data), 'cue 7');

      // Exactly one end-of-track, single and trailing, at tick 30*8.
      final eots = events.where((e) => e.metaType == 0x2F).toList();
      expect(eots, hasLength(1));
      expect(eots.single.tick, 240);
      expect(eots.single.data, isEmpty);
      expect(events.last.metaType, 0x2F);
    });

    test('track without end-of-track gets one at totalTicks; no name meta', () {
      final parsed = _parseSmf(buildSciMidiFile(_track(withEndOfTrack: false)));
      expect(parsed.events.any((e) => e.metaType == 0x03), isFalse);
      final eots = parsed.events.where((e) => e.metaType == 0x2F).toList();
      expect(eots, hasLength(1));
      expect(eots.single.tick, 240);
      expect(parsed.events.last.metaType, 0x2F);
    });
  });
}
