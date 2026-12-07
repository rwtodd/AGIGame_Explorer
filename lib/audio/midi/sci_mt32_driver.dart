// Sierra MT-32 MIDI driver (Stage M1: plumbing over an injected sink).
//
// Implements the frozen [SierraMidiDevice] contract against any
// [SciMt32MessageSink] (in tests, a recording fake; in M2, the Munt FFI
// adapter exposing `playMsg`/`playSysex`). No synthesis and no FFI live
// here: the driver only turns the SCI0 event stream and the parsed
// [SciMt32Patch] into short MIDI messages and SysEx bytes.
//
// Reference behavior (ScummVM's SCI MT-32 driver) was used as a format /
// behavior oracle only — never transliterated. Every mirrored quirk is
// documented where it occurs:
//
// - CC 0x4B (Sierra voice-mapping) is swallowed, never forwarded.
// - CC 0x07 (channel volume) is stored per channel and forwarded scaled
//   by master volume: `value * master; if (value != 0) { value ~/= 15;
//   if (value == 0) value = 1; }`. Quirk: a nonzero channel volume never
//   scales to exactly 0 unless master volume itself is 0.
// - The reference `setVolume` re-sends CC7 for parts channels 1..9 whose
//   stored volume is known.
// - `initTrack`'s early-variant part assignment increments writePos even
//   for a rhythm port (bounding melodic slots), mirrored exactly.
// - Master volume application happens exactly once at the driver level
//   here; the kernel keeps its own gain for the legacy path (M3).

import 'dart:typed_data';

import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_sysex.dart';
import 'package:flutter_agigame/audio/midi/sierra_midi_device.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';

/// Address of the 9-byte rhythm-integrated part assignment.
const int kSciMt32AddrPartAssignment = 0x10000D;

/// MT-32 part value meaning "no part assigned".
const int kSciMt32PartUnassigned = 0x10;

/// CC swallowed by the driver (Sierra voice mapping; meaningless to the
/// MT-32 and handled entirely inside the reference driver).
const int kSciMt32CcVoiceMapping = 0x4B;

/// Sierra SetReverb controller (SCI1 per-sound reverb): value is a
/// reverb config index 0..10, or 127 meaning "the patch default".
/// Consumed by the driver (turned into a reverb SysEx), never
/// forwarded as a raw CC — the MT-32 would ignore CC 80 anyway.
const int kSciMt32CcSetReverb = 0x50;

/// CC for channel volume. The driver stores the raw value per channel
/// and forwards it scaled by master volume (see [_scaleVolume]).
const int kSciMt32CcChannelVolume = 0x07;

/// All-notes-off CC.
const int kSciMt32CcAllNotesOff = 0x7B;

/// Sustain-pedal CC (sent alongside all-notes-off).
const int kSciMt32CcSustainPedal = 0x40;

/// Sentinel for "channel volume not yet seen" (mirrors the reference
/// 0xFF unknown state).
const int kSciMt32VolumeUnknown = -1;

/// Sink for MT-32 MIDI messages.
///
/// This is the ONLY surface the M2 FFI layer implements:
/// - [sendShortMessage] maps to Munt `playMsg` (a status byte plus one
///   or two 7-bit data bytes; MIDI 1.0 packed-short convention).
/// - [sendSysEx] maps to Munt `playSysex` (a complete F0..F7 buffer),
///   queued behind short messages in emulated-MIDI time.
/// - [sendSysExNow] maps to Munt `playSysexNow` (the same buffer,
///   applied immediately, bypassing the queue).
abstract class SciMt32MessageSink {
  /// Sends one short (channel) message.
  ///
  /// [status] is the full status byte (e.g. `0x90 | channel`).
  /// [data1] is the first data byte; [data2] is the second data byte,
  /// or -1 for one-data-byte messages (program change, channel
  /// pressure). The status byte itself carries the message type, so no
  /// running-status compression is needed on this boundary.
  void sendShortMessage(int status, int data1, int data2);

  /// Sends one complete SysEx message as a full F0..F7 buffer
  /// (Munt `playSysex` takes exactly this shape).
  void sendSysEx(Uint8List bytes);

  /// Sends one complete SysEx message immediately ("now").
  ///
  /// Now = immediate config writes that must not queue behind note
  /// traffic (patch dumps). The default implementation forwards to
  /// [sendSysEx]; backends with an immediate path override it.
  void sendSysExNow(Uint8List bytes) => sendSysEx(bytes);
}

/// MT-32 driver over an injected [SciMt32MessageSink].
///
/// Program text numbers are native MT-32 patch numbers; there is no
/// General-MIDI mapping anywhere (the GM patch shape is rejected at
/// parse time in M0, never translated here).
///
/// SysEx flow-through: in-stream SysEx events (none exist in the SCI0
/// corpus) are forwarded verbatim. The parser guarantees
/// [SciMidiEvent.sysExBytes] is a complete F0..F7 buffer, so the sink
/// always receives a fully framed message.
final class SciMt32Driver implements SierraMidiDevice {
  /// The parsed MT-32 patch (timing/setup source).
  final SciMt32Patch patch;

  /// Where short messages and SysEx bytes go (fake in tests, FFI in M2).
  final SciMt32MessageSink sink;

  int _masterVolume = 15;
  int _currentReverbIndex = -1;

  /// Per-channel stored CC7 value, or [kSciMt32VolumeUnknown].
  final List<int> _channelVolumes =
      List<int>.filled(16, kSciMt32VolumeUnknown);

  /// Per-channel last program change, or -1 when unknown. Tracked for
  /// completeness (open() resets it); the MT-32 needs no program cache
  /// to receive messages, so it is never consulted on output.
  final List<int> _channelPrograms = List<int>.filled(16, -1);

  SciMt32Driver({required this.patch, required this.sink});

  /// MT-32 capabilities: the MT-32 channel filter, 32 polyphony (this
  /// reports the device's 32 partials, NOT Sierra SCI voices), and a
  /// required patch bank (the MT-32 patch itself).
  @override
  SierraMidiDeviceCapabilities get capabilities =>
      const SierraMidiDeviceCapabilities(
        channelFilterDevice: SciMidiDevice.mt32,
        polyphony: 32, // MT-32 partials, not SCI voices.
        requiresPatchBank: true,
      );

  @override
  int get masterVolume => _masterVolume;

  /// The reverb config currently loaded on the device, or -1 when none
  /// (or unknown) has been sent.
  int get currentReverbIndex => _currentReverbIndex;

  /// Sends reverb config [index] (0..10) when it differs from the
  /// current one and the patch carries a reverb table.
  ///
  /// Range checking matches the M0 builder (throws [ArgumentError]
  /// outside 0..10). No-op when the patch has no reverb table.
  void setReverb(int index) {
    if (!_patchHasReverb) return;
    if (index < 0 || index >= kSciMt32ReverbConfigCount) {
      throw ArgumentError.value(
        index,
        'index',
        'reverb config index must be in 0..${kSciMt32ReverbConfigCount - 1}',
      );
    }
    if (index == _currentReverbIndex) return;
    final message = sciMt32ReverbMessage(patch, index);
    if (message == null) return;
    sink.sendSysEx(message.toBytes());
    _currentReverbIndex = index;
  }

  bool get _patchHasReverb => patch.hasReverb;

  /// Power-on: sends the full init sequence for [patch] (one SysEx per
  /// [SciMt32SysExMessage]), then the default reverb when the patch
  /// defines one, and resets per-channel tracked state.
  ///
  /// The dump goes via [SciMt32MessageSink.sendSysExNow] (immediate,
  /// bypassing the MIDI event queue): it is session config, not
  /// stream-ordered note traffic, and a queued dump into a busy queue
  /// can overflow it (MT32EMU_RC_QUEUE_FULL). Part-assignment
  /// ([initTrack]) and in-stream SysEx stay on the queued path.
  ///
  /// Idempotent-shaped: calling it again performs a full re-init.
  /// Master volume is preserved across re-init (it is a driver-level
  /// setting, not device state).
  @override
  void open() {
    for (final message in sciMt32InitSequence(patch)) {
      sink.sendSysExNow(message.toBytes());
    }
    final defaultReverb = patch.defaultReverbIndex;
    if (_patchHasReverb && defaultReverb >= 0 &&
        defaultReverb < kSciMt32ReverbConfigCount) {
      final message = sciMt32ReverbMessage(patch, defaultReverb);
      if (message != null) {
        sink.sendSysExNow(message.toBytes());
        _currentReverbIndex = defaultReverb;
      }
    } else {
      _currentReverbIndex = -1;
    }
    _channelVolumes.fillRange(0, 16, kSciMt32VolumeUnknown);
    _channelPrograms.fillRange(0, 16, -1);
  }

  /// Applies header channel init before any event.
  ///
  /// SCI1 tracks are a complete no-op (even the reverb reset is
  /// skipped): the SCI1 rendition is already device-specific (the
  /// parser selects the native type-0x0C MT-32 track), so no part
  /// assignment is needed, and the reference MIDI driver likewise
  /// returns immediately for versions above SCI0-late. SCI1 channel
  /// data therefore flows through with the session's default part
  /// assignment and default reverb.
  ///
  /// For SCI0, order mirrors the reference: reverb reset first, then
  /// the caps gate, then the part assignment.
  @override
  void initTrack(SciMidiTrack track) {
    if (track.soundFormat != SciMidiSoundFormat.sci0) return;

    // (a) Reverb reset to the patch default when one is defined.
    final defaultReverb = patch.defaultReverbIndex;
    if (defaultReverb >= 0) {
      setReverb(defaultReverb);
    }

    // (b) Caps gate: a sample-flagged header (flagsByte != 0) assigns
    // no channels unless the device claims the early rhythm marker
    // (flagsByte == 2) or the header is early.
    if (track.flagsByte != 0 &&
        (track.variant == SciMidiHeaderVariant.early ||
            track.flagsByte != 2)) {
      return;
    }

    // (c) 9-byte part assignment to address 0x10000D.
    final assignment = track.variant == SciMidiHeaderVariant.late
        ? _partAssignmentLate(track)
        : _partAssignmentEarly(track);
    sink.sendSysEx(
        SciMt32SysExMessage(kSciMt32AddrPartAssignment, assignment).toBytes());
  }

  /// Late-variant assignment: melodic channels 1..8 take their own part
  /// when the MT-32 play bit (0x01) is set, else unassigned (0x10);
  /// byte 8 takes the rhythm part (9) when channel 9 carries the
  /// rhythm-enable bit, else unassigned. The rhythm-enable bit is
  /// 0x80 of channel 9's VOICES byte (`rawBytes[0]`, header offset
  /// 19 — the reference reads it right after the channels 1..8 mask
  /// bytes), NOT of its play-mask byte, which is typically 0 on the
  /// rhythm channel (PQ2 sound 1: ch9 raw [128, 0]).
  Uint8List _partAssignmentLate(SciMidiTrack track) {
    final byChannel = _channelsByNumber(track);
    final msg = Uint8List(9);
    for (var ch = 1; ch <= 8; ch++) {
      final init = byChannel[ch];
      msg[ch - 1] =
          (init != null && (init.playMask & 0x01) != 0) ? ch : kSciMt32PartUnassigned;
    }
    final ch9 = byChannel[9];
    msg[8] = (ch9 != null &&
            ch9.rawBytes.isNotEmpty &&
            (ch9.rawBytes[0] & 0x80) != 0)
        ? 9
        : kSciMt32PartUnassigned;
    return msg;
  }

  /// Early-variant assignment.
  ///
  /// Reference quirk preserved: for a rhythm port (control flag set +
  /// bit 0 set) the write position IS incremented (when the channel is
  /// below 11), bounding melodic slots. The reference asserts
  /// writePos < 9; here anything beyond 8 is clamped/ignored instead
  /// of throwing.
  ///
  /// Bit tests use the low nibble of the raw header byte
  /// (`rawBytes[0] & 0x0F`), mirroring the reference's `flags & 8` /
  /// `flags & 1` tests. Field equivalence with [SciMidiChannelInit]:
  /// bit 3 of the raw byte is [SciMidiChannelInit.hasControlFlag] and
  /// the low nibble is [SciMidiChannelInit.playMask], so `flags & 8`
  /// is exactly `hasControlFlag` and `flags & 1` is
  /// `(playMask & 0x01) != 0`.
  Uint8List _partAssignmentEarly(SciMidiTrack track) {
    final msg = Uint8List.fromList(List.filled(9, kSciMt32PartUnassigned));
    var writePos = 0;
    final byChannel = _channelsByNumber(track);
    for (var ch = 0; ch <= 15; ch++) {
      final init = byChannel[ch];
      if (init == null || init.rawBytes.isEmpty) continue;
      final flags = init.rawBytes[0] & 0x0F;
      if ((flags & 8) != 0) {
        // Control-flagged channel.
        if ((flags & 1) != 0 && ch < 11) {
          // Rhythm port: occupies the rhythm slot AND consumes a
          // melodic write position (reference quirk, mirrored).
          msg[8] = ch;
          writePos++;
        }
        // Otherwise: a pure control channel, skipped entirely.
      } else if ((flags & 1) != 0 && ch < 11) {
        if (writePos < 9) {
          msg[writePos++] = ch;
        }
      }
    }
    return msg;
  }

  /// Lookup of header records by channel number. The parser emits
  /// channel order, but this is robust to any list order.
  Map<int, SciMidiChannelInit> _channelsByNumber(SciMidiTrack track) {
    final byChannel = <int, SciMidiChannelInit>{};
    for (final init in track.channels) {
      byChannel[init.channel] = init;
    }
    return byChannel;
  }

  /// Entry point for sequencer events in tick order.
  ///
  /// Short messages are forwarded with [SciMidiEvent.status] (the
  /// parser has already expanded running status, and velocity-0
  /// note-ons arrive normalized as note-offs). SysEx events are
  /// forwarded whole. End-of-track and system events are ignored, as
  /// are channel-less events other than SysEx.
  @override
  void handleEvent(SciMidiEvent event) {
    switch (event.kind) {
      case SciMidiEventKind.sysEx:
        if (event.sysExBytes.isNotEmpty) {
          sink.sendSysEx(Uint8List.fromList(event.sysExBytes));
        }
        return;
      case SciMidiEventKind.endOfTrack:
      case SciMidiEventKind.system:
        return;
      case SciMidiEventKind.noteOn:
      case SciMidiEventKind.noteOff:
      case SciMidiEventKind.polyPressure:
      case SciMidiEventKind.controlChange:
      case SciMidiEventKind.programChange:
      case SciMidiEventKind.channelPressure:
      case SciMidiEventKind.pitchBend:
        break;
    }

    if (event.channel < 0 || event.channel > 15) return;

    switch (event.kind) {
      case SciMidiEventKind.noteOn:
      case SciMidiEventKind.noteOff:
      case SciMidiEventKind.polyPressure:
        sink.sendShortMessage(event.status, event.data1, event.data2);
      case SciMidiEventKind.programChange:
        sink.sendShortMessage(event.status, event.data1, -1);
        _channelPrograms[event.channel] = event.data1;
      case SciMidiEventKind.channelPressure:
        sink.sendShortMessage(event.status, event.data1, -1);
      case SciMidiEventKind.pitchBend:
        sink.sendShortMessage(
          event.status,
          event.pitchBendValue & 0x7F,
          (event.pitchBendValue >> 7) & 0x7F,
        );
      case SciMidiEventKind.controlChange:
        _handleControlChange(event.channel, event.data1, event.data2);
      case SciMidiEventKind.sysEx:
      case SciMidiEventKind.endOfTrack:
      case SciMidiEventKind.system:
        break;
    }
  }

  void _handleControlChange(int channel, int controller, int value) {
    if (controller == kSciMt32CcSetReverb) {
      // SCI1 per-sound reverb (reference: any channel, value 127
      // selects the global/patch default). Out-of-range values are
      // ignored rather than throwing into the sequencer.
      final index = value == 127 ? patch.defaultReverbIndex : value;
      if (index >= 0 && index < kSciMt32ReverbConfigCount) {
        setReverb(index);
      }
      return;
    }
    if (controller == kSciMt32CcVoiceMapping) {
      // Sierra voice mapping: swallowed, never forwarded.
      return;
    }
    if (controller == kSciMt32CcChannelVolume) {
      _channelVolumes[channel] = value;
      sink.sendShortMessage(
        0xB0 | channel,
        controller,
        _scaleVolume(value),
      );
      return;
    }
    // All other controllers are forwarded as-is.
    sink.sendShortMessage(0xB0 | channel, controller, value);
  }

  /// Scales a stored channel volume (0..127) by master volume (0..15)
  /// with the reference quirk: `value *= master; if (value != 0) {
  /// value ~/= 15; if (value == 0) value = 1; }`. A nonzero channel
  /// volume therefore never scales to exactly 0 unless master is 0.
  int _scaleVolume(int value) {
    var v = value * _masterVolume;
    if (v != 0) {
      v ~/= 15;
      if (v == 0) v = 1;
    }
    return v;
  }

  /// Sets master volume (0..15, clamped) and re-sends CC7 for parts
  /// channels 1..9 whose stored volume is known, with the new scaling.
  @override
  void setMasterVolume(int volume) {
    _masterVolume = volume.clamp(0, 15);
    for (var ch = 1; ch <= 9; ch++) {
      final stored = _channelVolumes[ch];
      if (stored != kSciMt32VolumeUnknown) {
        sink.sendShortMessage(0xB0 | ch, kSciMt32CcChannelVolume,
            _scaleVolume(stored));
      }
    }
  }

  /// Keys off every sounding voice: sends all-notes-off (CC 0x7B = 0)
  /// and sustain off (CC 0x40 = 0) on all 16 channels. Harmless on the
  /// MT-32 (it has no sustain pedal source for SCI0 music), and it
  /// guarantees no stuck voices through the frozen contract.
  @override
  void allNotesOff() {
    for (var ch = 0; ch <= 15; ch++) {
      sink.sendShortMessage(0xB0 | ch, kSciMt32CcAllNotesOff, 0);
      sink.sendShortMessage(0xB0 | ch, kSciMt32CcSustainPedal, 0);
    }
  }
}
