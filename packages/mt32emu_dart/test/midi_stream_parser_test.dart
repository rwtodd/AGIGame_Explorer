import 'dart:typed_data';

import 'package:mt32emu_dart/src/midi_stream_parser.dart';
import 'package:test/test.dart';

Uint8List bytes(List<int> values) => Uint8List.fromList(values);

/// Recording handler: exercises the MidiStreamParser self-receiving
/// design (subclass overrides instead of passing a MidiReceiver).
class RecordingParser extends MidiStreamParser {
  final List<String> events = [];
  final List<int> shortMessages = [];
  final List<Uint8List> sysexMessages = [];
  final List<int> realtimeMessages = [];

  @override
  void handleShortMessage(int message) {
    events.add('short');
    shortMessages.add(message);
  }

  @override
  void handleSysex(Uint8List stream) {
    events.add('sysex');
    sysexMessages.add(Uint8List.fromList(stream));
  }

  @override
  void handleSystemRealtimeMessage(int realtime) {
    events.add('realtime');
    realtimeMessages.add(realtime);
  }
}

class RecordingReceiver implements MidiReceiver {
  final List<int> shortMessages = [];
  final List<Uint8List> sysexMessages = [];
  final List<int> realtimeMessages = [];

  @override
  void handleShortMessage(int message) => shortMessages.add(message);

  @override
  void handleSysex(Uint8List stream) =>
      sysexMessages.add(Uint8List.fromList(stream));

  @override
  void handleSystemRealtimeMessage(int realtime) =>
      realtimeMessages.add(realtime);
}

class RecordingReporter implements MidiReporter {
  final List<String> messages = [];

  @override
  void printDebug(String debugMessage) => messages.add(debugMessage);
}

void main() {
  group('running status', () {
    test('data bytes reuse the last voice status', () {
      final parser = RecordingParser();
      parser.parseStream(bytes([0x90, 0x3C, 0x64, 0x3E, 0x60]));
      expect(parser.shortMessages, [0x00643C90, 0x00603E90]);
    });

    test('processShortMessage expands running status', () {
      final parser = RecordingParser();
      parser.processShortMessage(0x00643C90);
      // No status byte: data1 in the low byte, data2 above it; the
      // running status 0x90 is shifted in underneath by upstream.
      parser.processShortMessage(0x0000603E);
      expect(parser.shortMessages, [0x00643C90, 0x00603E90]);
    });

    test('processShortMessage without running status is skipped', () {
      final parser = RecordingParser();
      parser.processShortMessage(0x00003E60);
      expect(parser.shortMessages, isEmpty);
    });

    test('stray data bytes before any status are skipped', () {
      final parser = RecordingParser();
      parser.parseStream(bytes([0x3C, 0x90, 0x3C, 0x64]));
      expect(parser.shortMessages, [0x00643C90]);
    });

    test('System Common clears running status', () {
      final parser = RecordingParser();
      // NoteOn, then 0xF6 (tune request, delivered as a 1-byte short
      // message upstream), then data bytes with no running status.
      parser.parseStream(bytes([0x90, 0x3C, 0x64, 0xF6, 0x3E, 0x60]));
      expect(parser.shortMessages, [0x00643C90, 0xF6]);
    });

    test('SysEx clears running status', () {
      final parser = RecordingParser();
      parser.parseStream(
        bytes([0x90, 0x3C, 0x64, 0xF0, 0x41, 0xF7, 0x3E, 0x60]),
      );
      expect(parser.shortMessages, [0x00643C90]);
      expect(parser.sysexMessages, [
        bytes([0xF0, 0x41, 0xF7]),
      ]);
    });
  });

  group('system realtime interleave', () {
    test('realtime inside a complete SysEx is delivered first', () {
      final parser = RecordingParser();
      parser.parseStream(bytes([0xF0, 0x41, 0x10, 0xF8, 0x16, 0x12, 0xF7]));
      expect(parser.events, ['realtime', 'sysex']);
      expect(parser.realtimeMessages, [0xF8]);
      expect(parser.sysexMessages, [
        bytes([0xF0, 0x41, 0x10, 0x16, 0x12, 0xF7]),
      ]);
    });

    test('realtime inside short message data bytes', () {
      final parser = RecordingParser();
      parser.parseStream(bytes([0x90, 0x3C, 0xF8, 0x64]));
      expect(parser.events, ['realtime', 'short']);
      expect(parser.realtimeMessages, [0xF8]);
      expect(parser.shortMessages, [0x00643C90]);
    });

    test('realtime does not disturb running status', () {
      final parser = RecordingParser();
      parser.parseStream(bytes([0x90, 0x3C, 0x64, 0xF8, 0x3E, 0x60]));
      expect(parser.shortMessages, [0x00643C90, 0x00603E90]);
      expect(parser.realtimeMessages, [0xF8]);
    });

    test('processShortMessage routes realtime to the realtime handler', () {
      final parser = RecordingParser();
      parser.processShortMessage(0xF8);
      expect(parser.realtimeMessages, [0xF8]);
      expect(parser.shortMessages, isEmpty);
    });
  });

  group('fragmented messages', () {
    test('SysEx split across parseStream calls', () {
      final parser = RecordingParser();
      parser.parseStream(bytes([0xF0, 0x41, 0x10]));
      expect(parser.sysexMessages, isEmpty);
      parser.parseStream(bytes([0x16, 0x12]));
      parser.parseStream(bytes([0x01, 0xF7]));
      expect(parser.sysexMessages, [
        bytes([0xF0, 0x41, 0x10, 0x16, 0x12, 0x01, 0xF7]),
      ]);
    });

    test('realtime byte in a later fragment is bypassed', () {
      final parser = RecordingParser();
      parser.parseStream(bytes([0xF0, 0x41]));
      parser.parseStream(bytes([0xFA, 0x10, 0xF7]));
      expect(parser.events, ['realtime', 'sysex']);
      expect(parser.realtimeMessages, [0xFA]);
      expect(parser.sysexMessages, [
        bytes([0xF0, 0x41, 0x10, 0xF7]),
      ]);
    });

    test('short message split across parseStream calls', () {
      final parser = RecordingParser();
      parser.parseStream(bytes([0x90, 0x3C]));
      expect(parser.shortMessages, isEmpty);
      parser.parseStream(bytes([0x64]));
      expect(parser.shortMessages, [0x00643C90]);
    });

    test('two-byte program change', () {
      final parser = RecordingParser();
      parser.parseStream(bytes([0xC0, 0x05, 0x07]));
      expect(parser.shortMessages, [0x0005C0, 0x0007C0]);
    });
  });

  group('tuning dump request (live vs file mode)', () {
    // A Roland-style tuning dump request SysEx. Upstream 2.8.4 has
    // no live/file mode in MidiStreamParser: every well-formed SysEx
    // is forwarded unchanged, and any tuning-dump interpretation is
    // the Synth's job. The Dart liveStreamMode flag is passive, so
    // both modes must deliver the message verbatim.
    const tuningDumpRequest = [
      0xF0,
      0x41,
      0x10,
      0x16,
      0x12,
      0x7F,
      0x01,
      0x00,
      0x2C,
      0xF7,
    ];

    test('forwarded verbatim in live mode', () {
      final parser = RecordingParser()..setLiveStreamMode(true);
      expect(parser.liveStreamMode, isTrue);
      parser.parseStream(bytes(tuningDumpRequest));
      expect(parser.sysexMessages, [bytes(tuningDumpRequest)]);
      expect(parser.events, ['sysex']);
    });

    test('forwarded verbatim in file mode', () {
      final parser = RecordingParser()..setLiveStreamMode(false);
      expect(parser.liveStreamMode, isFalse);
      parser.parseStream(bytes(tuningDumpRequest));
      expect(parser.sysexMessages, [bytes(tuningDumpRequest)]);
      expect(parser.events, ['sysex']);
    });
  });

  group('malformed stream resync', () {
    test('status byte inside short data discards and reparses', () {
      final parser = RecordingParser();
      // 0x80 arrives where the NoteOn velocity belongs: the NoteOn
      // is discarded and 0x80 starts a fresh NoteOff.
      parser.parseStream(bytes([0x90, 0x3C, 0x80, 0x40, 0x64]));
      expect(parser.shortMessages, [0x00644080]);
    });

    test('status byte inside SysEx aborts it and reparses', () {
      final parser = RecordingParser();
      parser.parseStream(bytes([0xF0, 0x41, 0x90, 0x3C, 0x64]));
      expect(parser.sysexMessages, isEmpty);
      expect(parser.shortMessages, [0x00643C90]);
    });

    test('status byte inside fragmented SysEx aborts it', () {
      final parser = RecordingParser();
      parser.parseStream(bytes([0xF0, 0x41, 0x10]));
      parser.parseStream(bytes([0x90, 0x3C, 0x64]));
      expect(parser.sysexMessages, isEmpty);
      expect(parser.shortMessages, [0x00643C90]);
    });

    test('parse errors are reported to the reporter', () {
      final receiver = RecordingReceiver();
      final reporter = RecordingReporter();
      final parser = MidiStreamParserImpl(receiver, reporter);
      parser.parseStream(bytes([0x90, 0x3C, 0x80, 0x40, 0x64]));
      expect(receiver.shortMessages, [0x00644080]);
      expect(reporter.messages, hasLength(1));
      expect(reporter.messages.single, contains('parseShortMessageDataBytes'));
    });
  });

  group('state and reset (Dart additions)', () {
    test('getState tracks the pending buffer', () {
      final parser = RecordingParser();
      expect(parser.getState(), MidiStreamParserState.idle);
      parser.parseStream(bytes([0x90, 0x3C]));
      expect(parser.getState(), MidiStreamParserState.shortMessage);
      parser.parseStream(bytes([0x64]));
      expect(parser.getState(), MidiStreamParserState.idle);
      parser.parseStream(bytes([0xF0, 0x41]));
      expect(parser.getState(), MidiStreamParserState.sysex);
      parser.parseStream(bytes([0xF7]));
      expect(parser.getState(), MidiStreamParserState.idle);
    });

    test('resetParser drops a partial message and running status', () {
      final parser = RecordingParser();
      parser.parseStream(bytes([0x90, 0x3C]));
      parser.resetParser();
      expect(parser.getState(), MidiStreamParserState.idle);
      // Running status was cleared: bare data bytes are skipped.
      parser.parseStream(bytes([0x64, 0x90, 0x3C, 0x64]));
      expect(parser.shortMessages, [0x00643C90]);
    });

    test('resetParser drops a fragmented SysEx', () {
      final parser = RecordingParser();
      parser.parseStream(bytes([0xF0, 0x41, 0x10]));
      parser.resetParser();
      // 0x16 is stray data (skipped); 0xF7 is stored as a 1-byte
      // message and delivered on the next parse iteration, exactly
      // as upstream defers it until more input arrives.
      parser.parseStream(bytes([0x16, 0xF7, 0x90, 0x3C, 0x64]));
      expect(parser.sysexMessages, isEmpty);
      expect(parser.shortMessages, [0xF7, 0x00643C90]);
    });
  });

  group('buffer capacity', () {
    test('initial capacity is clamped to sysexBufferSize minimum', () {
      final parser = MidiStreamParserImpl(RecordingReceiver(), null, 8);
      expect(parser.streamBufferCapacity, sysexBufferSize);
    });

    test('initial capacity is clamped to maxStreamBufferSize', () {
      final parser = MidiStreamParserImpl(
        RecordingReceiver(),
        null,
        0x7FFFFFFF,
      );
      expect(parser.streamBufferCapacity, maxStreamBufferSize);
    });

    test('SysEx longer than initial capacity survives fragmentation', () {
      final receiver = RecordingReceiver();
      // Minimum capacity is sysexBufferSize (1000); a 1500-byte
      // fragmented SysEx forces one growth reallocation.
      final parser = MidiStreamParserImpl(receiver);
      final payload = List<int>.filled(1498, 0x01);
      parser.parseStream(bytes([0xF0, ...payload.take(700)]));
      parser.parseStream(bytes([...payload.skip(700), 0xF7]));
      expect(receiver.sysexMessages, hasLength(1));
      expect(receiver.sysexMessages.single.length, 1500);
      expect(receiver.sysexMessages.single.first, 0xF0);
      expect(receiver.sysexMessages.single.last, 0xF7);
    });
  });

  group('getShortMessageLength', () {
    test('voice messages', () {
      expect(MidiStreamParserImpl.getShortMessageLength(0x90), 3);
      expect(MidiStreamParserImpl.getShortMessageLength(0x80), 3);
      expect(MidiStreamParserImpl.getShortMessageLength(0xE0), 3);
      expect(MidiStreamParserImpl.getShortMessageLength(0xC0), 2);
      expect(MidiStreamParserImpl.getShortMessageLength(0xD0), 2);
    });

    test('system common and realtime', () {
      expect(MidiStreamParserImpl.getShortMessageLength(0xF1), 2);
      expect(MidiStreamParserImpl.getShortMessageLength(0xF3), 2);
      expect(MidiStreamParserImpl.getShortMessageLength(0xF2), 3);
      expect(MidiStreamParserImpl.getShortMessageLength(0xF6), 1);
      expect(MidiStreamParserImpl.getShortMessageLength(0xF8), 1);
    });
  });
}
