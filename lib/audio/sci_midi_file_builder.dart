// Standard MIDI File (SMF) builder for a lossless [SciMidiTrack].
//
// Writes a format-0, single-track SMF at 480 PPQ. SCI ticks run at
// 60 Hz, so each event tick is scaled by 8 (480 / 60); an initial
// tempo meta of 1000000 microseconds per quarter note
// (FF 51 03 0F 42 40) then makes playback timing exact (one SCI
// tick = 1/60 s = 8 * (1e6 us / 480) ... ). Channel-15 cues become
// marker metas. No running-status compression: every channel
// event writes its status byte, for simplicity and validity.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';

/// PPQ division of the generated SMF.
const int kSciMidiFileDivision = 480;

/// SCI tick rate (Hz); the tick-to-SMF scale is 480 / 60 = 8.
const int kSciMidiTicksPerSecond = 60;

class _PendingEvent {
  final int tick;
  final int seq;
  final List<int> bytes;
  const _PendingEvent(this.tick, this.seq, this.bytes);
}

/// Encodes [value] as a MIDI variable-length quantity.
List<int> _encodeVlq(int value) {
  if (value < 0) {
    throw ArgumentError('VLQ value must be >= 0: $value');
  }
  final bytes = <int>[value & 0x7F];
  var rest = value >> 7;
  while (rest > 0) {
    bytes.add(0x80 | (rest & 0x7F));
    rest >>= 7;
  }
  return bytes.reversed.toList();
}

List<int> _meta(int type, List<int> data) => [
  0xFF,
  type,
  ..._encodeVlq(data.length),
  ...data,
];

/// Builds a Standard MIDI File (format 0, one track, 480 PPQ) for
/// [track].
///
/// Events are emitted in stable tick order (ties keep track
/// order). Channel voice events write their status byte, data1,
/// and data2 only when data2 >= 0. SysEx events are emitted as SMF
/// F0 events (see [SciMidiEvent.sysExBytes] for the framing). Each
/// cue becomes a marker meta (FF 06) with ASCII text
/// `"cue <signal>"` at the cue tick. System events are skipped.
/// Exactly one final end-of-track meta (FF 2F 00) is emitted: at
/// the track's end-of-track tick when present, otherwise at
/// [SciMidiTrack.totalTicks].
Uint8List buildSciMidiFile(SciMidiTrack track, {int? soundNumber}) {
  final pending = <_PendingEvent>[];
  var seq = 0;

  // Initial tempo: 1000000 us per quarter note (0x0F4240).
  pending.add(_PendingEvent(0, seq++, _meta(0x51, const [0x0F, 0x42, 0x40])));

  if (soundNumber != null) {
    pending.add(
      _PendingEvent(
        0,
        seq++,
        _meta(0x03, ascii.encode('SCI sound $soundNumber')),
      ),
    );
  }

  int? endOfTrackTick;
  for (final event in track.events) {
    switch (event.kind) {
      case SciMidiEventKind.system:
        break;
      case SciMidiEventKind.endOfTrack:
        endOfTrackTick ??= event.tick;
        break;
      case SciMidiEventKind.sysEx:
        pending.add(
          _PendingEvent(event.tick, seq++, _sysExEventBytes(event.sysExBytes)),
        );
        break;
      case SciMidiEventKind.noteOn:
      case SciMidiEventKind.noteOff:
      case SciMidiEventKind.polyPressure:
      case SciMidiEventKind.controlChange:
      case SciMidiEventKind.programChange:
      case SciMidiEventKind.channelPressure:
      case SciMidiEventKind.pitchBend:
        pending.add(
          _PendingEvent(event.tick, seq++, [
            event.status,
            if (event.data1 >= 0) event.data1,
            if (event.data2 >= 0) event.data2,
          ]),
        );
        break;
    }
  }

  for (final cue in track.cues) {
    pending.add(
      _PendingEvent(
        cue.tick,
        seq++,
        _meta(0x06, ascii.encode('cue ${cue.signal}')),
      ),
    );
  }

  // Exactly one final end-of-track: at the end-of-track event tick
  // when present, else at totalTicks; never before another event.
  var eotTick = endOfTrackTick ?? track.totalTicks;
  for (final p in pending) {
    if (p.tick > eotTick) eotTick = p.tick;
  }
  if (endOfTrackTick == null && track.totalTicks > eotTick) {
    eotTick = track.totalTicks;
  }
  pending.add(_PendingEvent(eotTick, seq++, _meta(0x2F, const [])));

  // Stable tick order: ties keep insertion sequence.
  final order = List<int>.generate(pending.length, (i) => i);
  order.sort((a, b) {
    final byTick = pending[a].tick.compareTo(pending[b].tick);
    return byTick != 0 ? byTick : a.compareTo(b);
  });

  final trackBytes = BytesBuilder();
  var prevScaledTick = 0;
  for (final i in order) {
    final event = pending[i];
    final scaledTick = event.tick * 8; // 480 PPQ / 60 Hz.
    trackBytes.add(_encodeVlq(scaledTick - prevScaledTick));
    prevScaledTick = scaledTick;
    trackBytes.add(event.bytes);
  }
  final trackData = trackBytes.takeBytes();

  final out = BytesBuilder();
  out.add(ascii.encode('MThd'));
  out.add([0, 0, 0, 6, 0, 0, 0, 1, 0x01, 0xE0]); // len 6, fmt 0, 1 track, 480.
  out.add(ascii.encode('MTrk'));
  final lengthBytes = Uint8List(4);
  ByteData.view(lengthBytes.buffer).setUint32(0, trackData.length);
  out.add(lengthBytes);
  out.add(trackData);
  return out.takeBytes();
}

/// SMF SysEx event bytes for [sysExBytes].
///
/// [SciMidiEvent.sysExBytes] is a complete F0..F7 buffer. An SMF
/// F0 event carries a VLQ length of the bytes that follow it (the
/// leading F0 excluded, the trailing F7 included), then those
/// bytes. A missing terminator is supplied so the output is valid.
List<int> _sysExEventBytes(List<int> sysExBytes) {
  final payload = <int>[
    for (var i = 0; i < sysExBytes.length; i++)
      if (i > 0 || sysExBytes[i] != 0xF0) sysExBytes[i] & 0xFF,
  ];
  if (payload.isEmpty || payload.last != 0xF7) {
    payload.add(0xF7);
  }
  return [0xF0, ..._encodeVlq(payload.length), ...payload];
}
