import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';

/// One audible note interval derived from [SciMidiTrack] events.
class SciNoteSpan {
  final int channel;
  final int pitch;
  final int startTick;
  final int endTick;
  final int velocity;

  const SciNoteSpan({
    required this.channel,
    required this.pitch,
    required this.startTick,
    required this.endTick,
    required this.velocity,
  });

  @override
  String toString() =>
      'SciNoteSpan(ch=$channel pitch=$pitch @$startTick..$endTick vel=$velocity)';
}

/// Pairs note-on/note-off events in [track] into spans.
///
/// FIFO pairing per (channel, pitch): a note-on with data2 > 0 opens a
/// span, a note-off or a velocity-0 note-on closes the earliest open span
/// for that key. Unclosed notes end at [SciMidiTrack.totalTicks];
/// zero/negative-length spans are clamped to one tick. The result is
/// sorted by (startTick, channel, pitch).
List<SciNoteSpan> sciNoteSpans(SciMidiTrack track) {
  final open = <(int, int), List<SciNoteSpan>>{};
  final spans = <SciNoteSpan>[];

  void closeEarliest(int channel, int pitch, int endTick) {
    final queue = open[(channel, pitch)];
    if (queue == null || queue.isEmpty) return;
    final started = queue.removeAt(0);
    spans.add(
      SciNoteSpan(
        channel: started.channel,
        pitch: started.pitch,
        startTick: started.startTick,
        endTick: endTick > started.startTick ? endTick : started.startTick + 1,
        velocity: started.velocity,
      ),
    );
  }

  for (final event in track.events) {
    switch (event.kind) {
      case SciMidiEventKind.noteOn:
        if (event.data2 > 0) {
          final span = SciNoteSpan(
            channel: event.channel,
            pitch: event.data1,
            startTick: event.tick,
            endTick: event.tick,
            velocity: event.data2,
          );
          open.putIfAbsent((event.channel, event.data1), () => []).add(span);
        } else {
          closeEarliest(event.channel, event.data1, event.tick);
        }
      case SciMidiEventKind.noteOff:
        closeEarliest(event.channel, event.data1, event.tick);
      default:
        break;
    }
  }

  for (final queue in open.values) {
    for (final started in queue) {
      final end = track.totalTicks;
      spans.add(
        SciNoteSpan(
          channel: started.channel,
          pitch: started.pitch,
          startTick: started.startTick,
          endTick: end > started.startTick ? end : started.startTick + 1,
          velocity: started.velocity,
        ),
      );
    }
  }

  spans.sort((a, b) {
    final byStart = a.startTick.compareTo(b.startTick);
    if (byStart != 0) return byStart;
    final byChannel = a.channel.compareTo(b.channel);
    if (byChannel != 0) return byChannel;
    return a.pitch.compareTo(b.pitch);
  });
  return spans;
}
