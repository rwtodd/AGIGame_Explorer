// Copyright (C) 2003, 2004, 2005, 2006, 2008, 2009 Dean Beeler, Jerome Fisher
// Copyright (C) 2011-2024 Dean Beeler, Jerome Fisher, Sergey V. Mikayev
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Lesser General Public License as published by
// the Free Software Foundation, either version 2.1 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU Lesser General Public License for more details.
//
// You should have received a copy of the GNU Lesser General Public License
// along with this program.  If not, see <http://www.gnu.org/licenses/>.
//
// Pure-Dart port of MidiStreamParser.h / MidiStreamParser.cpp from munt
// libmt32emu 2.8.4.
//
// Dart adaptations of the upstream API:
// - Upstream `MidiReceiver` is also exported as `MidiEventHandler`
//   (a typedef alias), per the Dart port's public API naming.
// - Upstream `handleSysex(const Bit8u stream[], Bit32u length)` becomes
//   `handleSysex(Uint8List stream)`; the list length replaces the
//   length parameter. The delivered list is a copy owned by the
//   receiver (upstream passes a pointer into the caller's stream or
//   into the parser's internal buffer, neither of which may be
//   retained safely); the Synth adapter copies it into the MIDI
//   queue immediately, exactly as upstream requires of receivers.
// - Upstream `parseStream(const Bit8u *stream, Bit32u length)` becomes
//   `parseStream(Uint8List stream)` covering the whole list.
// - Upstream `processStatusByte(Bit8u &status)` (reference parameter)
//   becomes a private method returning `(changed, status)`.
// - Upstream `SYSEX_BUFFER_SIZE` / `MAX_STREAM_BUFFER_SIZE` constants
//   become `sysexBufferSize` / `maxStreamBufferSize`.
// - `State` / `getState()` / `resetParser()` / `setLiveStreamMode()`
//   have no upstream counterpart in 2.8.4 (the upstream parser is the
//   buffer/running-status state machine below, with no mode flag).
//   They are Dart additions exposing that state machine: `getState()`
//   reports idle / mid-short-message / mid-SysEx from the pending
//   buffer, `resetParser()` clears the buffer and running status,
//   and `setLiveStreamMode()` records a host-side live/file flag
//   that deliberately does not alter parsing. Upstream forwards every
//   well-formed SysEx unchanged in either case (including tuning dump
//   requests); interpreting such messages is the Synth's job, via
//   `playSysexNow` / `playSysexWithoutHeader`, not the parser's.
// - `printDebug` bodies are omitted (monitor macros are 0): the
//   default reporter is a no-op, matching `ReportHandler`'s defaults
//   elsewhere in this port.
//
// Integer semantics: upstream `Bit8u` bytes are masked to 8 bits
// where a value could exceed them, and assembled short messages are
// masked to 32 bits, because Dart `int` is 64-bit. Each such site is
// commented.

import 'dart:typed_data';

import 'synth.dart';

/// Maximum size of a fragmented SysEx message the parser buffers
/// (upstream `MAX_STREAM_BUFFER_SIZE`).
const int maxStreamBufferSize = 32768;

/// Default initial stream buffer capacity (upstream
/// `SYSEX_BUFFER_SIZE`), enough for SysEx messages in common use.
const int sysexBufferSize = 1000;

/// Interface for a user-supplied class to receive parsed well-formed
/// MIDI messages; port of upstream `MidiReceiver`.
///
/// Short messages are delivered as one `int` packed little-endian
/// exactly as upstream packs `Bit32u`: status byte in bits 0..7,
/// first data byte in bits 8..15, second data byte in bits 16..23.
abstract class MidiReceiver {
  /// Invoked when a complete short MIDI message is parsed.
  void handleShortMessage(int message);

  /// Invoked when a complete well-formed System Exclusive message is
  /// parsed. [stream] holds the whole message, `0xF0` .. `0xF7`.
  void handleSysex(Uint8List stream);

  /// Invoked when a System Realtime message (`0xF8`..`0xFF`) is parsed.
  void handleSystemRealtimeMessage(int realtime);
}

/// Brief/API name for [MidiReceiver]; the handler the parser in this
/// file (and the Synth adapter) is written against.
typedef MidiEventHandler = MidiReceiver;

/// Interface for a user-supplied class to receive notifications of
/// input MIDI stream parse errors; port of upstream `MidiReporter`.
abstract class MidiReporter {
  /// Invoked when an error occurs during processing the stream.
  void printDebug(String debugMessage);
}

/// Coarse parser state, derived from the pending buffer. Dart
/// addition (see the file header); no upstream counterpart.
enum MidiStreamParserState {
  /// No partially received message is buffered.
  idle,

  /// A short message status byte (and possibly some data bytes) is
  /// buffered, waiting for the remaining data bytes.
  shortMessage,

  /// A fragmented SysEx message is buffered, waiting for `0xF7`.
  sysex,
}

/// Provides a context for parsing a stream of MIDI events coming from
/// a single source; port of upstream `MidiStreamParserImpl`.
///
/// There can be multiple MIDI sources feeding MIDI events to a single
/// Synth object, each with its own parser. SysEx messages may be
/// fragmented across several [parseStream] calls, and running status
/// is handled for short messages. The total length of a fragmented
/// SysEx message shall not exceed [maxStreamBufferSize] bytes.
///
/// When no receiver/reporter is supplied, this parser receives
/// through itself (its inherited no-op [MidiReceiver]/[MidiReporter]
/// methods), which is how [MidiStreamParser] subclasses hook in.
class MidiStreamParserImpl implements MidiReceiver, MidiReporter {
  /// [initialStreamBufferCapacity] is clamped to
  /// [[sysexBufferSize], [maxStreamBufferSize]] exactly as upstream
  /// clamps its `Bit32u` parameter (masked to 32 bits first, because
  /// Dart `int` is 64-bit).
  MidiStreamParserImpl([
    MidiReceiver? receiver,
    MidiReporter? reporter,
    int initialStreamBufferCapacity = sysexBufferSize,
  ]) : _receiverOverride = receiver,
       _reporterOverride = reporter {
    var capacity = initialStreamBufferCapacity & 0xFFFFFFFF;
    if (capacity < sysexBufferSize) capacity = sysexBufferSize;
    if (maxStreamBufferSize < capacity) capacity = maxStreamBufferSize;
    streamBufferCapacity = capacity;
    streamBuffer = Uint8List(streamBufferCapacity);
    streamBufferSize = 0;
    runningStatus = 0;
  }

  final MidiReceiver? _receiverOverride;
  final MidiReporter? _reporterOverride;

  MidiReceiver get midiReceiver => _receiverOverride ?? this;
  MidiReporter get midiReporter => _reporterOverride ?? this;

  // Bit8u upstream; masked to 8 bits on assignment.
  int runningStatus = 0;
  late Uint8List streamBuffer;
  int streamBufferCapacity = 0;
  int streamBufferSize = 0;

  bool _liveStreamMode = false;

  /// Whether the host flagged this stream as live (vs. file).
  /// Dart addition; passive — parsing is identical in both modes,
  /// as upstream forwards all well-formed messages unchanged.
  bool get liveStreamMode => _liveStreamMode;

  /// Records the host-side live/file flag (Dart addition, see the
  /// file header). Does not alter parsing behaviour.
  void setLiveStreamMode(bool useLiveStreamMode) {
    _liveStreamMode = useLiveStreamMode;
  }

  /// Current coarse state derived from the pending buffer (Dart
  /// addition, see the file header).
  MidiStreamParserState getState() {
    if (streamBufferSize == 0) return MidiStreamParserState.idle;
    return streamBuffer[0] == 0xF0
        ? MidiStreamParserState.sysex
        : MidiStreamParserState.shortMessage;
  }

  /// Discards any partially received message and the running status
  /// (Dart addition, see the file header).
  void resetParser() {
    streamBufferSize = 0;
    runningStatus = 0;
  }

  /// Length in bytes of the short message whose status byte is the
  /// low byte of [msg]. Port of upstream `Synth::getShortMessageLength`
  /// (repeated here because `synth.dart` is a sibling port; the
  /// Synth's own static remains the canonical upstream home).
  static int getShortMessageLength(int msg) {
    // Dart int is 64-bit; mask where upstream Bit32u operations wrap.
    msg &= 0xFFFFFFFF;
    if ((msg & 0xF0) == 0xF0) {
      switch (msg & 0xFF) {
        case 0xF1:
        case 0xF3:
          return 2;
        case 0xF2:
          return 3;
        default:
          return 1;
      }
    }
    // NOTE: This calculation isn't quite correct
    // as it doesn't consider the running status byte
    return ((msg & 0xE0) == 0xC0) ? 2 : 3;
  }

  // Default receiver behaviour when no separate receiver is supplied:
  // drop the message. Subclasses (MidiStreamParser) override these.
  @override
  void handleShortMessage(int message) {}

  @override
  void handleSysex(Uint8List stream) {}

  @override
  void handleSystemRealtimeMessage(int realtime) {}

  // Default reporter behaviour: no-op (printDebug bodies omitted).
  @override
  void printDebug(String debugMessage) {}

  /// Parses a block of raw MIDI bytes. All parsed messages are sent
  /// in sequence to the receiver. SysEx messages may be fragmented
  /// across several calls; running status is handled for short
  /// messages. Port of upstream `parseStream`.
  void parseStream(Uint8List stream) {
    var length = stream.length;
    var index = 0;
    while (length > 0) {
      var parsedMessageLength = 0;
      // Bit8u upstream (Uint8List elements are always 0..255).
      final firstByte = stream[index];
      if (0xF8 <= firstByte) {
        // Process System Realtime immediately and go on
        midiReceiver.handleSystemRealtimeMessage(firstByte);
        parsedMessageLength = 1;
        // No effect on the running status
      } else if (streamBufferSize > 0) {
        // Check if there is something in streamBuffer waiting for
        // being processed
        if (streamBuffer[0] == 0xF0) {
          parsedMessageLength = _parseSysexFragment(stream, index, length);
        } else {
          parsedMessageLength = _parseShortMessageDataBytes(
            stream,
            index,
            length,
          );
        }
      } else {
        if (firstByte == 0xF0) {
          runningStatus = 0; // SysEx clears the running status
          parsedMessageLength = _parseSysex(stream, index, length);
        } else {
          parsedMessageLength = _parseShortMessageStatus(stream, index);
        }
      }

      // Parsed successfully
      index += parsedMessageLength;
      length -= parsedMessageLength;
    }
  }

  /// Convenience method which accepts a `Bit32u`-encoded short MIDI
  /// message and sends it to the receiver. The message may contain
  /// no status byte; the running status is used in that case.
  /// Port of upstream `processShortMessage`.
  void processShortMessage(int message) {
    // Dart int is 64-bit; mask where upstream Bit32u/Bit8u wrap.
    message &= 0xFFFFFFFF;
    // Adds running status to the MIDI message if it doesn't contain one
    var status = message & 0xFF; // Bit8u
    if (0xF8 <= status) {
      midiReceiver.handleSystemRealtimeMessage(status);
      return;
    }
    final (changed, substitutedStatus) = _processStatusByte(status);
    status = substitutedStatus;
    if (changed) {
      midiReceiver.handleShortMessage(((message << 8) | status) & 0xFFFFFFFF);
    } else if (0x80 <= status) {
      // If no running status available yet, skip this message
      midiReceiver.handleShortMessage(message);
    }
  }

  // We deal with SysEx messages below 512 bytes long in most cases.
  // Nevertheless, it seems reasonable to support a possibility to
  // load bulk dumps using a single message. However, this is known to
  // fail with a real device due to limited input buffer size.
  // Checks whether there is available space in the buffer,
  // potentially reallocating it to the maximum capacity.
  // Returns true iff it's possible to add a new byte to the buffer.
  bool _checkStreamBufferCapacity(bool preserveContent) {
    if (streamBufferSize < streamBufferCapacity) return true;
    if (streamBufferSize < maxStreamBufferSize &&
        streamBufferCapacity < maxStreamBufferSize) {
      final oldStreamBuffer = streamBuffer;
      streamBufferCapacity = maxStreamBufferSize;
      streamBuffer = Uint8List(streamBufferCapacity);
      if (preserveContent) {
        streamBuffer.setRange(0, streamBufferSize, oldStreamBuffer);
      }
      return true;
    }
    return false;
  }

  // Checks input byte whether it is a status byte. If not, replaces
  // it with running status when available. Returns record
  // (changed, status): changed is true iff the input byte was
  // replaced by the running status. Dart adaptation of upstream
  // `processStatusByte(Bit8u &status)` (see the file header).
  (bool, int) _processStatusByte(int status) {
    // Bit8u upstream; masked to 8 bits.
    status &= 0xFF;
    if (status < 0x80) {
      // First byte isn't status, try running status
      if (runningStatus < 0x80) {
        // No running status available yet
        midiReporter.printDebug(
          'processStatusByte: No valid running status yet, MIDI message ignored',
        );
        return (false, status);
      }
      status = runningStatus;
      return (true, status);
    } else if (status < 0xF0) {
      // Store current status as running for a Voice message
      runningStatus = status;
    } else if (status < 0xF8) {
      // System Common clears running status
      runningStatus = 0;
    } // System Realtime doesn't affect running status
    return (false, status);
  }

  // Returns # of bytes parsed. [index] is where [stream] currently
  // points upstream; Dart adaptation keeps an explicit offset.
  int _parseShortMessageStatus(Uint8List stream, int index) {
    var status = stream[index]; // Bit8u
    final (changed, substitutedStatus) = _processStatusByte(status);
    status = substitutedStatus;
    final parsedLength = changed ? 0 : 1;
    if (0x80 <= status) {
      // If no running status available yet, skip one byte
      streamBuffer[0] = status; // Bit8u
      ++streamBufferSize;
    }
    return parsedLength;
  }

  // Returns # of bytes parsed
  int _parseShortMessageDataBytes(Uint8List stream, int index, int length) {
    final shortMessageLength = getShortMessageLength(streamBuffer[0]);
    var parsedLength = 0;

    // Append incoming bytes to streamBuffer
    var remaining = length;
    while ((streamBufferSize < shortMessageLength) && (remaining-- > 0)) {
      final dataByte = stream[index++]; // Bit8u
      if (dataByte < 0x80) {
        // Add data byte to streamBuffer
        streamBuffer[streamBufferSize++] = dataByte;
      } else if (dataByte < 0xF8) {
        // Discard invalid bytes and start over. The offending byte
        // is not consumed (upstream returns before ++parsedLength),
        // so parseStream reprocesses it as a status byte.
        midiReporter.printDebug(
          'parseShortMessageDataBytes: Invalid short message: status ${streamBuffer[0].toRadixString(16)}, expected length $shortMessageLength, actual $streamBufferSize -> ignored',
        );
        streamBufferSize = 0; // Clear streamBuffer
        return parsedLength;
      } else {
        // Bypass System Realtime message
        midiReceiver.handleSystemRealtimeMessage(dataByte);
      }
      ++parsedLength;
    }
    if (streamBufferSize < shortMessageLength) {
      return parsedLength; // Still lacks data bytes
    }

    // Assemble short message. Dart int is 64-bit; mask to 32 bits
    // where upstream Bit32u packing wraps.
    var shortMessage = streamBuffer[0];
    for (var i = 1; i < shortMessageLength; ++i) {
      shortMessage |= streamBuffer[i] << (i << 3);
    }
    midiReceiver.handleShortMessage(shortMessage & 0xFFFFFFFF);
    streamBufferSize = 0; // Clear streamBuffer
    return parsedLength;
  }

  // Returns # of bytes parsed
  int _parseSysex(Uint8List stream, int index, int length) {
    // Find SysEx length
    var sysexLength = 1;
    while (sysexLength < length) {
      final nextByte = stream[index + sysexLength++]; // Bit8u
      if (0x80 <= nextByte) {
        if (nextByte == 0xF7) {
          // End of SysEx. Dart adaptation: deliver a copy of the
          // message bytes (upstream passes stream + length).
          midiReceiver.handleSysex(
            Uint8List.fromList(stream.sublist(index, index + sysexLength)),
          );
          return sysexLength;
        }
        if (0xF8 <= nextByte) {
          // The System Realtime message must be processed right after
          // return but the SysEx is actually fragmented and to be
          // reconstructed in streamBuffer
          --sysexLength;
          break;
        }
        // Illegal status byte in SysEx message, aborting
        midiReporter.printDebug(
          'parseSysex: SysEx message lacks end-of-sysex (0xf7), ignored',
        );
        // Continue parsing from that point
        return sysexLength - 1;
      }
    }

    // Store incomplete SysEx message for further processing if it
    // fits into the allowed buffer size.
    streamBufferSize = sysexLength;
    if (_checkStreamBufferCapacity(false)) {
      // Better be paranoid about buffer overflows.
      final bytesToCopy = sysexLength < streamBufferCapacity
          ? sysexLength
          : streamBufferCapacity;
      streamBuffer.setRange(0, bytesToCopy, stream, index);
    } else {
      // Not enough buffer capacity. We don't have to care about the
      // real buffer content as the message is going to be discarded.
      // We just mark the buffer as containing a SysEx, and
      // streamBufferSize already indicates a buffer overrun.
      streamBuffer[0] = stream[index]; // Bit8u (0xF0)
    }
    return sysexLength;
  }

  // Returns # of bytes parsed
  int _parseSysexFragment(Uint8List stream, int index, int length) {
    var parsedLength = 0;
    while (parsedLength < length) {
      final nextByte = stream[index + parsedLength++]; // Bit8u
      if (nextByte < 0x80) {
        // Add SysEx data byte to streamBuffer
        if (_checkStreamBufferCapacity(true)) {
          streamBuffer[streamBufferSize++] = nextByte;
        }
        continue;
      }
      if (0xF8 <= nextByte) {
        // Bypass System Realtime message
        midiReceiver.handleSystemRealtimeMessage(nextByte);
        continue;
      }
      if (nextByte != 0xF7) {
        // Illegal status byte in SysEx message, aborting
        midiReporter.printDebug(
          'parseSysexFragment: SysEx message lacks end-of-sysex (0xf7), ignored',
        );
        // Clear streamBuffer and continue parsing from that point
        streamBufferSize = 0;
        --parsedLength;
        break;
      }
      // End of SysEx
      if (_checkStreamBufferCapacity(true)) {
        streamBuffer[streamBufferSize++] = nextByte;
        // Dart adaptation: deliver a copy up to streamBufferSize
        // (upstream passes streamBuffer + streamBufferSize).
        midiReceiver.handleSysex(
          Uint8List.fromList(streamBuffer.sublist(0, streamBufferSize)),
        );
        streamBufferSize = 0; // Clear streamBuffer
        break;
      }
      // Encountered streamBuffer overrun
      midiReporter.printDebug(
        'parseSysexFragment: streamBuffer overrun while receiving SysEx message, ignored. Max allowed size of fragmented SysEx is 32768 bytes.',
      );
      streamBufferSize = 0; // Clear streamBuffer
      break;
    }
    return parsedLength;
  }
} // class MidiStreamParserImpl

/// An abstract class that provides a context for parsing a stream of
/// MIDI events coming from a single source; port of upstream
/// `MidiStreamParser`.
///
/// Upstream inherits the receiver/reporter interfaces as protected
/// pure virtuals and passes `*this` for both. In Dart this class
/// receives through itself (see [MidiStreamParserImpl]): subclass
/// and override [handleShortMessage], [handleSysex] and
/// [handleSystemRealtimeMessage] to consume parsed messages. The
/// defaults here are no-ops, so a bare `MidiStreamParser` drops
/// messages instead of failing to compile; upstream's pure-virtual
/// enforcement has no Dart equivalent and is recorded as a deviation.
class MidiStreamParser extends MidiStreamParserImpl {
  /// The argument specifies the stream buffer initial capacity; see
  /// [MidiStreamParserImpl] for clamping. Default is
  /// [sysexBufferSize].
  MidiStreamParser([int initialStreamBufferCapacity = sysexBufferSize])
    : super(null, null, initialStreamBufferCapacity);

  @override
  void handleShortMessage(int message) {}

  @override
  void handleSysex(Uint8List stream) {}

  @override
  void handleSystemRealtimeMessage(int realtime) {}

  @override
  void printDebug(String debugMessage) {}
}

/// Feeds a parsed MIDI stream into a [Synth]; port of upstream
/// `DefaultMidiStreamParser`.
///
/// Mirrors upstream timestamp mode exactly: with no explicit
/// timestamp set via [setTimestamp], messages go through
/// `Synth.playMsg` / `Synth.playSysex`, which timestamp at the
/// synth's rendered sample count. With a timestamp set, the
/// `At`-suffixed overloads are used instead. On queue overflow the
/// enqueue is retried while `reportHandler.onMIDIQueueOverflow()`
/// returns true, exactly as upstream.
class DefaultMidiStreamParser extends MidiStreamParser {
  DefaultMidiStreamParser(
    this.synth, [
    int initialStreamBufferCapacity = sysexBufferSize,
  ]) : super(initialStreamBufferCapacity);

  final Synth synth;

  bool _timestampSet = false;
  // Bit32u upstream; masked to 32 bits in setTimestamp.
  int _timestamp = 0;

  bool get timestampSet => _timestampSet;
  int get timestamp => _timestamp;

  void setTimestamp(int useTimestamp) {
    _timestampSet = true;
    // Dart int is 64-bit; mask where upstream Bit32u wraps.
    _timestamp = useTimestamp & 0xFFFFFFFF;
  }

  void resetTimestamp() {
    _timestampSet = false;
  }

  @override
  void handleShortMessage(int message) {
    do {
      if (_timestampSet) {
        if (synth.playMsgAt(message, _timestamp)) return;
      } else {
        if (synth.playMsg(message)) return;
      }
    } while (synth.reportHandler.onMIDIQueueOverflow());
  }

  @override
  void handleSysex(Uint8List stream) {
    do {
      if (_timestampSet) {
        if (synth.playSysexAt(stream, _timestamp)) return;
      } else {
        if (synth.playSysex(stream)) return;
      }
    } while (synth.reportHandler.onMIDIQueueOverflow());
  }

  @override
  void handleSystemRealtimeMessage(int realtime) {
    // Bit8u upstream; masked to 8 bits.
    synth.reportHandler.onMIDISystemRealtime(realtime & 0xFF);
  }

  // Upstream printDebug forwards to Synth::printDebug; omitted here
  // (monitor macros are 0, and the Dart Synth exposes no printDebug).
}

/// Brief/API name for [DefaultMidiStreamParser]: the tiny adapter
/// that connects a [Synth] to the stream parser.
typedef SynthMidiEventHandler = DefaultMidiStreamParser;
