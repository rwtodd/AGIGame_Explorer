// Copyright (C) 2003, 2004, 2005, 2006, 2008, 2009 Dean Beeler, Jerome Fisher
// Copyright (C) 2011-2022 Dean Beeler, Jerome Fisher, Sergey V. Mikayev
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
// Pure-Dart port of MidiEventQueue.h and the MidiEventQueue /
// SysexDataStorage implementations in Synth.cpp from munt libmt32emu 2.8.4.
//
// Thread safety: upstream allowed one reader thread plus one writer
// thread. Dart isolates share no mutable memory, so that contract has
// no direct counterpart here; a single isolate is assumed.
//
// Dart deviations from the C++ lifetime rules (GC makes the manual
// rules moot):
// - Upstream [dispose] frees a dynamically allocated SysEx buffer when
//   its ring slot is reused, and a failed pushSysex leaves a dangling
//   pointer it then double-deletes (undefined behaviour). Here the
//   buffer is simply dropped and garbage-collected; no double-free is
//   possible.
// - In buffered mode a peeked event's sysexData is a Uint8List view
//   into the storage ring, exactly like the upstream raw pointer into
//   the preallocated buffer: once that space is reclaimed and reused,
//   the bytes visible through an old reference change. GC keeps the
//   backing buffer alive but does not snapshot the bytes.
// - Upstream reset() only zeroes the ring positions; it does not
//   reclaim SysEx storage or reset the buffered storage positions.
//   That observable behaviour is preserved.
// - Upstream requires a power-of-two ring size and otherwise simply
//   runs with mask = size - 1 (aliasing positions). That is preserved:
//   no rounding or validation is added. A size of 0 makes the upstream
//   constructor loop over the full 32-bit mask (crash/hang); here it
//   allocates an empty ring and the first push throws a RangeError.

import 'dart:typed_data';

/// A single queued MIDI event; port of the upstream `MidiEvent` struct.
///
/// Upstream overlays `sysexLength` and `shortMessageData` in a union.
/// Both getters mirror that: for a SysEx event [shortMessageData]
/// returns the SysEx length, and for a short message [sysexLength]
/// returns the short message data.
final class MidiEvent {
  /// SysEx payload, or null for a short message. In buffered mode this
  /// is a view into the queue's single storage buffer (see the file
  /// header for the lifetime consequence); in dynamic mode it is a
  /// private copy owned by this event.
  final Uint8List? sysexData;

  /// Offset of [sysexData] inside the buffered storage buffer, or
  /// null for short messages (0, unused, in dynamic mode). This plays the
  /// role of the upstream raw pointer into the storage buffer;
  /// Dart's ByteBuffer wrapper identity is not stable across
  /// accesses, so the offset is tracked explicitly.
  final int? sysexStorageOffset;

  final int _shortMessageData;

  /// Event timestamp, masked to 32 bits as upstream `Bit32u`.
  final int timestamp;

  MidiEvent.short(int shortMessageData, this.timestamp)
    : sysexData = null,
      sysexStorageOffset = null,
      // Dart int is 64-bit; mask where upstream Bit32u wraps.
      _shortMessageData = shortMessageData & 0xFFFFFFFF;

  MidiEvent.sysex(this.sysexData, this.timestamp, {this.sysexStorageOffset})
    : _shortMessageData = 0;

  /// True when this event carries SysEx data (upstream checks
  /// `sysexData != NULL`).
  bool get isSysex => sysexData != null;

  /// Union member: the short message data for a short event, or the
  /// SysEx length for a SysEx event.
  int get shortMessageData =>
      sysexData != null ? sysexData!.length : _shortMessageData;

  /// Union member: the SysEx length for a SysEx event, or the short
  /// message data for a short event.
  int get sysexLength =>
      sysexData != null ? sysexData!.length : _shortMessageData;

  @override
  String toString() => isSysex
      ? 'MidiEvent.sysex(len: ${sysexData!.length}, ts: $timestamp)'
      : 'MidiEvent.short(0x${_shortMessageData.toRadixString(16)}, ts: $timestamp)';
}

/// Result of a SysEx allocation: the writable bytes plus, in buffered
/// mode, their offset inside the single storage buffer (the upstream
/// raw pointer into that buffer). Offset is 0 in dynamic mode.
typedef SysexAllocation = ({Uint8List data, int offset});

/// Maintains storage of variable-sized SysEx message data; port of the
/// upstream `MidiEventQueue::SysexDataStorage` interface.
abstract class SysexDataStorage {
  /// Allocates space for [sysexLength] bytes and returns a writable
  /// list of exactly that length, or null when no space is available
  /// (upstream returns NULL).
  SysexAllocation? allocate(int sysexLength);

  /// Reclaims the space of a dropped event, if it is at the head of
  /// the buffered storage (upstream [reclaimUnused]). [storageOffset]
  /// is null for short messages.
  void reclaimUnused(int? storageOffset, int sysexLength);

  /// Releases a slot's previous contents before reuse (upstream
  /// [dispose]). A no-op in Dart: the GC reclaims the memory.
  void dispose(Uint8List? sysexData, int sysexLength);

  /// Upstream factory: buffered storage when [storageBufferSize] > 0,
  /// dynamic storage otherwise. Sizes wrap as upstream `Bit32u`.
  static SysexDataStorage create(int storageBufferSize) {
    final size = storageBufferSize & 0xFFFFFFFF;
    if (size > 0) {
      return BufferedSysexDataStorage(size);
    } else {
      return DynamicSysexDataStorage();
    }
  }
}

/// Storage space for SysEx data is allocated dynamically on demand and
/// disposed lazily; port of `DynamicSysexDataStorage`.
final class DynamicSysexDataStorage implements SysexDataStorage {
  @override
  SysexAllocation? allocate(int sysexLength) {
    // Upstream: new Bit8u[sysexLength]; zero length still yields a
    // non-null pointer, so zero-length SysEx stays recognisable.
    return (data: Uint8List((sysexLength & 0xFFFFFFFF).toInt()), offset: 0);
  }

  @override
  void reclaimUnused(int? storageOffset, int sysexLength) {}

  @override
  void dispose(Uint8List? sysexData, int sysexLength) {}
}

/// SysEx data is stored in a preallocated buffer; port of
/// `BufferedSysexDataStorage`. The buffer is linear, not circular:
/// a message that does not fit before the end is placed at the
/// beginning (never split), leaving the tail as wasted space until
/// the head space is reclaimed.
final class BufferedSysexDataStorage implements SysexDataStorage {
  BufferedSysexDataStorage(int useStorageBufferSize)
    : storageBufferSize = useStorageBufferSize & 0xFFFFFFFF,
      storageBuffer = Uint8List(useStorageBufferSize & 0xFFFFFFFF);

  /// The single preallocated storage ring.
  final Uint8List storageBuffer;
  final int storageBufferSize;

  int _startPosition = 0;
  int _endPosition = 0;

  /// Current storage head (diagnostic mirror of upstream state).
  int get startPosition => _startPosition;

  /// Current storage tail (diagnostic mirror of upstream state).
  int get endPosition => _endPosition;

  @override
  SysexAllocation? allocate(int sysexLength) {
    // Dart int is 64-bit; mask where upstream Bit32u wraps.
    sysexLength &= 0xFFFFFFFF;
    var myStartPosition = _startPosition;
    var myEndPosition = _endPosition;

    // When the free space isn't contiguous, the data is allocated
    // either right after the end position or at the buffer beginning,
    // wherever it fits.
    if (myStartPosition > myEndPosition) {
      if (myStartPosition - myEndPosition <= sysexLength) return null;
    } else if (storageBufferSize - myEndPosition < sysexLength) {
      // There's not enough free space at the end to place the data block.
      if (myStartPosition == myEndPosition) {
        // The buffer is empty -> reset positions to the buffer beginning.
        if (storageBufferSize <= sysexLength) return null;
        if (myStartPosition != 0) {
          myStartPosition = 0;
          // It's OK to write startPosition here non-atomically. We
          // don't expect any concurrent reads, as there must be no
          // SysEx messages in the queue.
          _startPosition = myStartPosition;
        }
      } else if (myStartPosition <= sysexLength) {
        return null;
      }
      myEndPosition = 0;
    }
    _endPosition = myEndPosition + sysexLength;
    return (
      data: Uint8List.view(storageBuffer.buffer, myEndPosition, sysexLength),
      offset: myEndPosition,
    );
  }

  @override
  void reclaimUnused(int? storageOffset, int sysexLength) {
    if (storageOffset == null) return;
    // Dart int is 64-bit; mask where upstream Bit32u wraps.
    sysexLength &= 0xFFFFFFFF;
    final allocatedPosition = _startPosition;
    if (storageOffset == allocatedPosition) {
      _startPosition = allocatedPosition + sysexLength;
    } else if (storageOffset == 0) {
      // Buffer wrapped around.
      _startPosition = sysexLength;
    }
  }

  @override
  void dispose(Uint8List? sysexData, int sysexLength) {}
}

/// Simple queue implementation using a ring buffer to store incoming
/// MIDI events before the synth actually processes them; port of
/// `MidiEventQueue`.
///
/// The effective capacity of a power-of-two ring of size N is N - 1:
/// upstream reports "full" when advancing the end position would land
/// on the start position, so one slot is always kept empty to
/// distinguish full from empty.
final class MidiEventQueue {
  /// Creates a queue whose ring has [ringBufferSize] slots (upstream
  /// requires a power of two but never checks; see the file header)
  /// and whose SysEx storage strategy is chosen by [storageBufferSize]
  /// (0 = dynamic per-event buffers, > 0 = one preallocated buffer).
  MidiEventQueue(int ringBufferSize, int storageBufferSize)
    : sysexDataStorage = SysexDataStorage.create(storageBufferSize),
      // Dart int is 64-bit; mask where upstream Bit32u wraps.
      ringBufferMask = (ringBufferSize & 0xFFFFFFFF) - 1 & 0xFFFFFFFF,
      ringBuffer = List<MidiEvent?>.filled(ringBufferSize & 0xFFFFFFFF, null);

  /// SysEx storage strategy (dynamic or buffered).
  final SysexDataStorage sysexDataStorage;

  final List<MidiEvent?> ringBuffer;
  final int ringBufferMask;

  int _startPosition = 0;
  int _endPosition = 0;

  /// Empties the queue. Upstream only zeroes the ring positions; it
  /// does not dispose queued SysEx buffers nor reset buffered storage
  /// positions (preserved here; see the file header).
  void reset() {
    _startPosition = 0;
    _endPosition = 0;
  }

  /// Enqueues a short message; returns false when the ring is full.
  bool pushShortMessage(int shortMessageData, int timestamp) {
    // Dart int is 64-bit; mask where upstream Bit32u wraps.
    final newEndPosition = (_endPosition + 1) & ringBufferMask & 0xFFFFFFFF;
    // If ring buffer is full, bail out.
    if (_startPosition == newEndPosition) return false;
    final oldEvent = ringBuffer[_endPosition];
    sysexDataStorage.dispose(oldEvent?.sysexData, oldEvent?.sysexLength ?? 0);
    ringBuffer[_endPosition] = MidiEvent.short(
      shortMessageData & 0xFFFFFFFF,
      timestamp & 0xFFFFFFFF,
    );
    _endPosition = newEndPosition;
    return true;
  }

  /// Copies [sysexData] (exactly [sysexLength] leading bytes) into the
  /// queue; returns false when the ring is full or when the SysEx
  /// storage cannot provide a contiguous block (buffered mode only).
  bool pushSysex(Uint8List sysexData, int sysexLength, int timestamp) {
    // Dart int is 64-bit; mask where upstream Bit32u wraps.
    sysexLength &= 0xFFFFFFFF;
    final newEndPosition = (_endPosition + 1) & ringBufferMask & 0xFFFFFFFF;
    // If ring buffer is full, bail out.
    if (_startPosition == newEndPosition) return false;
    final oldEvent = ringBuffer[_endPosition];
    sysexDataStorage.dispose(oldEvent?.sysexData, oldEvent?.sysexLength ?? 0);
    final allocation = sysexDataStorage.allocate(sysexLength);
    if (allocation == null) return false;
    // memcpy: copy exactly sysexLength bytes from the source head.
    allocation.data.setRange(0, sysexLength, sysexData);
    ringBuffer[_endPosition] = MidiEvent.sysex(
      allocation.data,
      timestamp & 0xFFFFFFFF,
      sysexStorageOffset: allocation.offset,
    );
    _endPosition = newEndPosition;
    return true;
  }

  /// The head event without consuming it, or null when empty.
  MidiEvent? peekMidiEvent() {
    return isEmpty ? null : ringBuffer[_startPosition];
  }

  /// Consumes the head event (no-op when empty), reclaiming its SysEx
  /// storage space in buffered mode.
  void dropMidiEvent() {
    if (isEmpty) return;
    final unusedEvent = ringBuffer[_startPosition];
    sysexDataStorage.reclaimUnused(
      unusedEvent?.sysexStorageOffset,
      unusedEvent?.sysexLength ?? 0,
    );
    // Dart int is 64-bit; mask where upstream Bit32u wraps.
    _startPosition = (_startPosition + 1) & ringBufferMask & 0xFFFFFFFF;
  }

  bool get isEmpty => _startPosition == _endPosition;
}
