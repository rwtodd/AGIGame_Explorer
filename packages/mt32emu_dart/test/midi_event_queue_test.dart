import 'dart:typed_data';

import 'package:mt32emu_dart/src/midi_event_queue.dart';
import 'package:test/test.dart';

Uint8List bytes(List<int> values) => Uint8List.fromList(values);

MidiEvent drain(MidiEventQueue q) {
  final event = q.peekMidiEvent()!;
  q.dropMidiEvent();
  return event;
}

void main() {
  group('short messages', () {
    test('FIFO order is preserved', () {
      final q = MidiEventQueue(8, 0);
      for (var i = 0; i < 5; i++) {
        expect(q.pushShortMessage(0x90 + i, 100 + i), isTrue);
      }
      for (var i = 0; i < 5; i++) {
        final event = drain(q);
        expect(event.isSysex, isFalse);
        expect(event.sysexData, isNull);
        expect(event.shortMessageData, 0x90 + i);
        expect(event.timestamp, 100 + i);
      }
      expect(q.isEmpty, isTrue);
      expect(q.peekMidiEvent(), isNull);
    });

    test('effective capacity is ringBufferSize - 1', () {
      // Upstream reports full when (end + 1) & mask == start, so a
      // power-of-two ring of 8 holds 7 events, not 8.
      final q = MidiEventQueue(8, 0);
      for (var i = 0; i < 7; i++) {
        expect(q.pushShortMessage(i, i), isTrue, reason: 'push $i');
      }
      expect(q.pushShortMessage(7, 7), isFalse);
      // One drop frees exactly one slot.
      q.dropMidiEvent();
      expect(q.pushShortMessage(7, 7), isTrue);
      expect(q.pushShortMessage(8, 8), isFalse);
    });

    test('ring of 1 holds nothing', () {
      final q = MidiEventQueue(1, 0);
      expect(q.pushShortMessage(0x90, 0), isFalse);
      expect(q.pushSysex(bytes([0xF0]), 1, 0), isFalse);
      expect(q.isEmpty, isTrue);
    });

    test('peek does not consume', () {
      final q = MidiEventQueue(4, 0);
      q.pushShortMessage(0x80, 42);
      expect(q.peekMidiEvent()!.shortMessageData, 0x80);
      expect(identical(q.peekMidiEvent(), q.peekMidiEvent()), isTrue);
      expect(q.isEmpty, isFalse);
      q.dropMidiEvent();
      expect(q.isEmpty, isTrue);
    });

    test('drop on empty is a no-op', () {
      final q = MidiEventQueue(4, 0);
      q.dropMidiEvent();
      expect(q.isEmpty, isTrue);
      expect(q.peekMidiEvent(), isNull);
    });

    test('short message data and timestamp wrap at 32 bits', () {
      final q = MidiEventQueue(4, 0);
      q.pushShortMessage(0x1_0000_0090, 0x1_0000_002A);
      final event = drain(q);
      expect(event.shortMessageData, 0x90);
      expect(event.timestamp, 0x2A);
    });

    test('union: sysexLength of a short event is its data', () {
      final q = MidiEventQueue(4, 0);
      q.pushShortMessage(0x90, 0);
      expect(drain(q).sysexLength, 0x90);
    });
  });

  group('reset', () {
    test('empties the queue and allows reuse', () {
      final q = MidiEventQueue(8, 0);
      q.pushShortMessage(0x90, 1);
      q.pushSysex(bytes([0xF0, 0x7D, 0xF7]), 3, 2);
      q.reset();
      expect(q.isEmpty, isTrue);
      expect(q.peekMidiEvent(), isNull);
      expect(q.pushShortMessage(0x80, 3), isTrue);
      expect(drain(q).shortMessageData, 0x80);
    });

    test('reset on an empty queue is a no-op', () {
      final q = MidiEventQueue(4, 0);
      q.reset();
      expect(q.isEmpty, isTrue);
    });
  });

  group('dynamic SysEx storage (storageBufferSize == 0)', () {
    test('round-trip preserves bytes, length and timestamp', () {
      final q = MidiEventQueue(8, 0);
      final payload = bytes([0xF0, 0x41, 0x10, 0x42, 0x12, 0xF7]);
      expect(q.pushSysex(payload, payload.length, 777), isTrue);
      final event = drain(q);
      expect(event.isSysex, isTrue);
      expect(event.sysexData, payload);
      expect(event.sysexLength, payload.length);
      // Union alias: shortMessageData reads back as the length.
      expect(event.shortMessageData, payload.length);
      expect(event.timestamp, 777);
    });

    test('bytes are copied on push', () {
      final q = MidiEventQueue(8, 0);
      final payload = bytes([1, 2, 3]);
      q.pushSysex(payload, 3, 0);
      payload[0] = 99;
      expect(drain(q).sysexData, bytes([1, 2, 3]));
    });

    test('only sysexLength leading bytes are copied', () {
      final q = MidiEventQueue(8, 0);
      q.pushSysex(bytes([1, 2, 3, 4]), 2, 0);
      expect(drain(q).sysexData, bytes([1, 2]));
    });

    test('zero-length SysEx is still a SysEx event', () {
      final q = MidiEventQueue(8, 0);
      expect(q.pushSysex(bytes([]), 0, 5), isTrue);
      final event = drain(q);
      expect(event.isSysex, isTrue);
      expect(event.sysexData, isNotNull);
      expect(event.sysexLength, 0);
    });

    test('no size limit beyond the ring capacity', () {
      final q = MidiEventQueue(4, 0);
      final big = Uint8List(4096)..fillRange(0, 4096, 0xAB);
      expect(q.pushSysex(big, big.length, 0), isTrue);
      expect(drain(q).sysexData!.length, 4096);
    });
  });

  group('buffered SysEx storage (storageBufferSize > 0)', () {
    test('round-trip preserves bytes', () {
      final q = MidiEventQueue(8, 16);
      expect(q.pushSysex(bytes([0xF0, 1, 2, 0xF7]), 4, 9), isTrue);
      final event = drain(q);
      expect(event.isSysex, isTrue);
      expect(event.sysexData, bytes([0xF0, 1, 2, 0xF7]));
      expect(event.timestamp, 9);
    });

    test('wrap-around: message placed at start once head is reclaimed', () {
      // Storage layout (16 bytes): A at 0..9, B at 10..14. Dropping A
      // frees 0..9; C (5 bytes) no longer fits before the end
      // (16 - 15 = 1 byte left), so upstream places it at 0..4.
      final q = MidiEventQueue(8, 16);
      expect(q.pushSysex(bytes(List.filled(10, 0xA)), 10, 1), isTrue);
      expect(q.pushSysex(bytes(List.filled(5, 0xB)), 5, 2), isTrue);
      expect(drain(q).sysexData, bytes(List.filled(10, 0xA)));
      expect(q.pushSysex(bytes(List.filled(5, 0xC)), 5, 3), isTrue);
      // B keeps its original bytes (not split across the wrap).
      expect(drain(q).sysexData, bytes(List.filled(5, 0xB)));
      expect(drain(q).sysexData, bytes(List.filled(5, 0xC)));
      expect(q.isEmpty, isTrue);
    });

    test('reclaimed space is reusable after draining', () {
      final q = MidiEventQueue(8, 16);
      // Fill near the end, drain everything, then a message that only
      // fits at the buffer start must succeed (empty-buffer reset).
      q.pushSysex(bytes(List.filled(10, 0xA)), 10, 1);
      drain(q);
      expect(q.pushSysex(bytes(List.filled(15, 0xD)), 15, 2), isTrue);
      expect(drain(q).sysexData, bytes(List.filled(15, 0xD)));
    });

    test('full-buffer SysEx rejected on the empty-reset path', () {
      // After A (offset 0, len 10) is drained the storage is empty but
      // its positions sit at 10; a 16-byte message needs the empty
      // reset path, where upstream rejects storageBufferSize <= len.
      // A 15-byte message takes that path successfully instead.
      final q = MidiEventQueue(8, 16);
      q.pushSysex(bytes(List.filled(10, 0xA)), 10, 1);
      drain(q);
      expect(q.pushSysex(bytes(List.filled(16, 0xE)), 16, 2), isFalse);
      expect(q.pushSysex(bytes(List.filled(15, 0xE)), 15, 2), isTrue);
      expect(drain(q).sysexData, bytes(List.filled(15, 0xE)));
    });

    test('SysEx larger than storage is rejected', () {
      final q = MidiEventQueue(8, 16);
      expect(q.pushSysex(bytes(List.filled(17, 0xE)), 17, 0), isFalse);
      expect(q.isEmpty, isTrue);
    });

    test('SysEx that fits nowhere contiguous is rejected, queue intact', () {
      // A at 0..9, B at 10..14; dropping A frees a 10-byte head gap but
      // C needs 11 contiguous bytes: upstream requires the free gap
      // (start - end when wrapped, here the tail is exhausted and
      // start(10) <= 11) so it fails without disturbing B.
      final q = MidiEventQueue(8, 16);
      q.pushSysex(bytes(List.filled(10, 0xA)), 10, 1);
      q.pushSysex(bytes(List.filled(5, 0xB)), 5, 2);
      drain(q); // drop A; head gap is now 10 bytes, tail has 1
      expect(q.pushSysex(bytes(List.filled(11, 0xC)), 11, 3), isFalse);
      // A size within the head gap wraps successfully.
      expect(q.pushSysex(bytes(List.filled(9, 0xC)), 9, 3), isTrue);
      expect(drain(q).sysexData, bytes(List.filled(5, 0xB)));
      expect(drain(q).sysexData, bytes(List.filled(9, 0xC)));
    });

    test('failed push leaves end position unchanged', () {
      final q = MidiEventQueue(8, 16);
      expect(q.pushSysex(bytes(List.filled(17, 0xE)), 17, 0), isFalse);
      expect(q.pushShortMessage(0x90, 1), isTrue);
      expect(drain(q).shortMessageData, 0x90);
    });
  });

  group('interleaved shorts and SysEx', () {
    test('global FIFO order and timestamps preserved (dynamic)', () {
      final q = MidiEventQueue(16, 0);
      q.pushShortMessage(0x90, 10);
      q.pushSysex(bytes([0xF0, 0xF7]), 2, 11);
      q.pushShortMessage(0x80, 12);
      q.pushShortMessage(0xB0, 13);
      q.pushSysex(bytes([0xF0, 1, 2, 3, 0xF7]), 5, 14);

      var event = drain(q);
      expect(event.isSysex, isFalse);
      expect(event.shortMessageData, 0x90);
      expect(event.timestamp, 10);

      event = drain(q);
      expect(event.isSysex, isTrue);
      expect(event.sysexData, bytes([0xF0, 0xF7]));
      expect(event.timestamp, 11);

      event = drain(q);
      expect(event.shortMessageData, 0x80);
      expect(event.timestamp, 12);

      event = drain(q);
      expect(event.shortMessageData, 0xB0);
      expect(event.timestamp, 13);

      event = drain(q);
      expect(event.sysexData, bytes([0xF0, 1, 2, 3, 0xF7]));
      expect(event.timestamp, 14);
      expect(q.isEmpty, isTrue);
    });

    test('interleaving works in buffered mode too', () {
      final q = MidiEventQueue(16, 64);
      q.pushSysex(bytes([0xF0, 0xF7]), 2, 1);
      q.pushShortMessage(0x90, 2);
      q.pushSysex(bytes([0xF0, 9, 0xF7]), 3, 3);

      expect(drain(q).sysexData, bytes([0xF0, 0xF7]));
      final short = drain(q);
      expect(short.isSysex, isFalse);
      expect(short.shortMessageData, 0x90);
      expect(drain(q).sysexData, bytes([0xF0, 9, 0xF7]));
    });

    test('ring slots wrap around over many cycles', () {
      final q = MidiEventQueue(4, 0);
      for (var cycle = 0; cycle < 10; cycle++) {
        for (var i = 0; i < 3; i++) {
          expect(q.pushShortMessage(cycle * 3 + i, cycle * 3 + i), isTrue);
        }
        expect(q.pushShortMessage(99, 99), isFalse);
        for (var i = 0; i < 3; i++) {
          expect(drain(q).shortMessageData, cycle * 3 + i);
        }
      }
    });
  });

  group('non-power-of-two ring size', () {
    test('mask is size - 1, exactly as upstream (no rounding)', () {
      expect(MidiEventQueue(3, 0).ringBufferMask, 2);
      expect(MidiEventQueue(6, 0).ringBufferMask, 5);
      expect(MidiEventQueue(8, 0).ringBufferMask, 7);
    });
  });
}
