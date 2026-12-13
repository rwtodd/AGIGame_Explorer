// Pure-Dart port tests for Display (munt libmt32emu 2.8.4 Display.cpp).
//
// Display takes the concrete Synth, so instance-level behaviour (startup
// banner, program change, custom messages, LED timing against a running
// synth) needs a real opened Synth with ROM images and is deferred to
// synth_test; those tests are placeholders below, skipped until then.
// What runs here is the pure logic factored out of Display.cpp:
// copyNullTerminatedString, the wraparound timer comparison, and the
// public constants/enum.

import 'dart:typed_data';

import 'package:mt32emu_dart/src/display.dart';
import 'package:test/test.dart';

void main() {
  group('constants', () {
    test('lcdTextSize is 20 (upstream LCD_TEXT_SIZE)', () {
      expect(Display.lcdTextSize, 20);
    });

    test('DisplayMode values in upstream order', () {
      expect(DisplayMode.values, [
        DisplayMode.main,
        DisplayMode.startupMessage,
        DisplayMode.programChange,
        DisplayMode.customMessage,
        DisplayMode.errorMessage,
      ]);
    });
  });

  group('copyNullTerminatedString', () {
    test('copies up to the NUL terminator and leaves the rest untouched', () {
      final destination = Uint8List.fromList('....................'.codeUnits);
      final source = Uint8List.fromList(<int>[0x41, 0x42, 0x00, 0x43]);
      copyNullTerminatedString(destination, 0, source, 0, 20);
      expect(String.fromCharCodes(destination), 'AB..................');
    });

    test('respects the length limit', () {
      final destination = Uint8List.fromList('......'.codeUnits);
      final source = Uint8List.fromList('abcdef'.codeUnits);
      copyNullTerminatedString(destination, 0, source, 0, 3);
      expect(String.fromCharCodes(destination), 'abc...');
    });

    test('honours destination and source offsets', () {
      final destination = Uint8List.fromList('......'.codeUnits);
      final source = Uint8List.fromList(<int>[0x58, 0x59, 0x5a, 0x00]);
      copyNullTerminatedString(destination, 2, source, 1, 3);
      expect(String.fromCharCodes(destination), '..YZ..');
    });

    test('stops immediately on a leading NUL', () {
      final destination = Uint8List.fromList('......'.codeUnits);
      final source = Uint8List.fromList(<int>[0x00, 0x41]);
      copyNullTerminatedString(destination, 0, source, 0, 6);
      expect(String.fromCharCodes(destination), '......');
    });
  });

  group('shouldResetTimerAt', () {
    test('false while the scheduled time is in the future', () {
      expect(shouldResetTimerAt(100, 50), isFalse);
    });

    test('false at the exact scheduled frame (strict < 0 upstream)', () {
      expect(shouldResetTimerAt(100, 100), isFalse);
    });

    test('true once the scheduled time has passed', () {
      expect(shouldResetTimerAt(100, 101), isTrue);
    });

    test('wraps correctly across the Bit32u boundary (future)', () {
      // Scheduled 0x10, now just before the wrap: still in the future.
      expect(shouldResetTimerAt(0x10, 0xfffffff0), isFalse);
    });

    test('wraps correctly across the Bit32u boundary (past)', () {
      // Scheduled just before the wrap, now just after it: expired.
      expect(shouldResetTimerAt(0xfffffff0, 0x10), isTrue);
    });
  });

  group('Display with a real Synth', () {
    const reason =
        'needs an opened Synth with ROM images; deferred to synth_test '
        '(synth.dart pending at port time)';
    test('startup message, main mode, program change and custom messages', () {
      fail('requires a real opened Synth; see group skip reason');
    }, skip: reason);
    test('MIDI LED and rhythm blink timing', () {
      fail('requires a real opened Synth; see group skip reason');
    }, skip: reason);
  });
}
