// Copyright (C) 2026 Richard Todd
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Lesser General Public License as published by
// the Free Software Foundation, either version 2.1 of the License, or
// (at your option) any later version.
//
// Deterministic synthetic MIDI/SysEx scripts for the oracle harness.
// All event data is generated here (no game bytes), stamped with
// absolute sample frames at the native 32 kHz rate, and dispatched
// by sample position exactly as the app's PcmSources do. Tool code
// only; not part of the package API.

import 'dart:typed_data';

import 'mt32_renderer.dart';

/// One scripted event at an absolute frame.
sealed class Mt32ScriptEvent {
  final int frame;
  const Mt32ScriptEvent(this.frame);
}

/// Packed short message (`status | data1<<8 | data2<<16`).
final class ShortEvent extends Mt32ScriptEvent {
  final int packed;
  const ShortEvent(super.frame, this.packed);
}

/// Complete F0..F7 SysEx buffer; [now] bypasses the event queue.
final class SysexEvent extends Mt32ScriptEvent {
  final Uint8List bytes;
  final bool now;
  SysexEvent(super.frame, this.bytes, {this.now = false});
}

/// A renderable script: events sorted by frame plus a total length.
final class Mt32Script {
  final List<Mt32ScriptEvent> events;
  final int totalFrames;

  Mt32Script(List<Mt32ScriptEvent> events, this.totalFrames)
    : events = List.unmodifiable(
        [...events]..sort((a, b) => a.frame.compareTo(b.frame)),
      );

  /// Renders the whole script, splitting at event frames so queued
  /// messages take effect at exact sample positions.
  Int16List renderWith(Mt32Renderer renderer) {
    final out = Int16List(totalFrames * 2);
    var generated = 0;
    var next = 0;
    while (generated < totalFrames) {
      while (next < events.length && events[next].frame <= generated) {
        final e = events[next++];
        switch (e) {
          case ShortEvent(:final packed):
            renderer.sendShortMessage(packed);
          case SysexEvent(:final bytes, :final now):
            if (now) {
              renderer.sendSysExNow(bytes);
            } else {
              renderer.sendSysEx(bytes);
            }
        }
      }
      var limit = totalFrames;
      if (next < events.length && events[next].frame < limit) {
        limit = events[next].frame;
      }
      if (limit > generated) {
        renderer.renderInto(
          Int16List.sublistView(out, generated * 2),
          limit - generated,
        );
        generated = limit;
      }
    }
    return out;
  }
}

/// Packs a channel short message.
int packShort(int status, int data1, [int data2 = 0]) =>
    (status & 0xFF) | ((data1 & 0x7F) << 8) | ((data2 & 0x7F) << 16);

/// Builds one Roland DT1 message: `F0 41 10 16 12 a1 a2 a3 data...
/// checksum F7` with checksum `(-sum) & 0x7F` (same scheme as the
/// app's SCI builder; addresses below match it).
Uint8List rolandDt1(int address24, List<int> data) {
  final a1 = (address24 >> 16) & 0xFF;
  final a2 = (address24 >> 8) & 0xFF;
  final a3 = address24 & 0xFF;
  var sum = a1 + a2 + a3;
  for (final b in data) {
    sum += b & 0xFF;
  }
  return Uint8List.fromList([
    0xF0,
    0x41,
    0x10,
    0x16,
    0x12,
    a1,
    a2,
    a3,
    ...data.map((b) => b & 0xFF),
    (-sum) & 0x7F,
    0xF7,
  ]);
}

/// Well-known MT-32 system addresses used by the synthetic script.
const int kAddrMasterVolume = 0x100016;
const int kAddrReverb = 0x100001;
const int kAddrPartialReserve = 0x100004;
const int kAddrLcd = 0x200000;

const int _rate = 32000;
int _ms(int ms) => (ms * _rate) ~/ 1000;

/// Init writes any Sierra-style session performs, with synthetic
/// payloads: partial reserve, reverb, master volume, LCD text.
List<Mt32ScriptEvent> syntheticInit() {
  final lcd = 'ORACLE HARNESS      '.codeUnits.take(20).toList();
  return [
    SysexEvent(
      0,
      rolandDt1(kAddrPartialReserve, const [8, 8, 8, 8, 0, 0, 0, 0, 0]),
      now: true,
    ),
    SysexEvent(0, rolandDt1(kAddrReverb, const [1, 5, 5]), now: true),
    SysexEvent(0, rolandDt1(kAddrMasterVolume, const [100]), now: true),
    SysexEvent(0, rolandDt1(kAddrLcd, lcd), now: true),
  ];
}

/// One held note on one channel: program change, note on for
/// [holdMs], note off, then [tailMs] of release/reverb tail.
Mt32Script singleNoteScript({
  int channel = 1,
  int program = 0,
  int note = 60,
  int velocity = 100,
  int holdMs = 600,
  int tailMs = 900,
}) {
  final ch = channel & 0x0F;
  final events = <Mt32ScriptEvent>[
    ...syntheticInit(),
    ShortEvent(0, packShort(0xC0 | ch, program)),
    ShortEvent(_ms(50), packShort(0x90 | ch, note, velocity)),
    ShortEvent(_ms(50 + holdMs), packShort(0x80 | ch, note, 0)),
  ];
  return Mt32Script(events, _ms(50 + holdMs + tailMs));
}

/// Combined stress script: notes across channels 1–9 (factory part
/// channels) with varied programs/velocities, pitch bend, volume CC,
/// sustain, a queued LCD SysEx mid-stream, and a long tail.
Mt32Script combinedScript() {
  final events = <Mt32ScriptEvent>[...syntheticInit()];
  var t = 50;
  const programs = [0, 5, 11, 24, 33, 45, 60, 88, 120];
  for (var ch = 1; ch <= 9; ch++) {
    final c = ch & 0x0F;
    events.add(ShortEvent(_ms(t), packShort(0xC0 | c, programs[ch - 1])));
    events.add(ShortEvent(_ms(t), packShort(0xB0 | c, 7, 80 + ch * 4)));
    final base = 48 + ch * 2;
    for (var n = 0; n < 3; n++) {
      final note = base + n * 4;
      events.add(
        ShortEvent(_ms(t + n * 180), packShort(0x90 | c, note, 70 + n * 20)),
      );
      events.add(
        ShortEvent(_ms(t + n * 180 + 150), packShort(0x80 | c, note, 0)),
      );
    }
    // Pitch bend sweep on the third note's channel.
    events.add(ShortEvent(_ms(t + 380), packShort(0xE0 | c, 0, 96)));
    events.add(ShortEvent(_ms(t + 460), packShort(0xE0 | c, 0, 64)));
    t += 550;
  }
  // Queued (not immediate) SysEx reporting mid-stream.
  events.add(
    SysexEvent(
      _ms(t),
      rolandDt1(kAddrLcd, 'MID-STREAM SYSEX    '.codeUnits.take(20).toList()),
    ),
  );
  // Sustain-held chord on channel 1, then release.
  events.add(ShortEvent(_ms(t), packShort(0xB0 | 1, 64, 127)));
  for (final note in [60, 64, 67, 72]) {
    events.add(ShortEvent(_ms(t + 20), packShort(0x90 | 1, note, 96)));
    events.add(ShortEvent(_ms(t + 300), packShort(0x80 | 1, note, 0)));
  }
  events.add(ShortEvent(_ms(t + 700), packShort(0xB0 | 1, 64, 0)));
  events.add(ShortEvent(_ms(t + 720), packShort(0xB0 | 1, 123, 0)));
  return Mt32Script(events, _ms(t + 2200));
}
