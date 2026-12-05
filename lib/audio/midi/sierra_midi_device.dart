// Sierra MIDI device contract (Stage 10 frozen v1).
//
// This is the pure, chip-agnostic sequencing contract every SCI MIDI
// backend implements (currently [SciAdLibDriver]; MT-32 later). It has
// no OPL types and owns no audio output:
//
// - Devices are pull-rendered only through a PcmSource owned by the
//   caller/sequencer side; the device itself never owns a sink or timer.
// - open() resets all channel/voice state.
// - initTrack(track) applies header channel init before any event.
// - handleEvent(event) receives events in tick order INCLUDING complete
//   SysEx payloads (SciMidiEventKind.sysEx), which a device may ignore
//   only if documented on the implementation.
// - Master volume is the SCI 0..15 domain (setMasterVolume/masterVolume).
// - allNotesOff must leave no stuck voices.
// - Device switching takes effect at next sound start (kernel policy,
//   out of contract: implementations do not handle switching).
//
// Debug/inspector APIs (per-voice state, overrides, register traces)
// stay on concrete implementations, NOT in this contract.

import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';

/// Capability report for a [SierraMidiDevice] implementation.
class SierraMidiDeviceCapabilities {
  /// The mask device used with [SciMidiTrack.channelMaskFor] to pick
  /// this backend's channels out of a track header.
  final SciMidiDevice channelFilterDevice;

  /// Maximum simultaneously sounding voices.
  final int polyphony;

  /// Whether the device needs a patch bank (vs. fixed synthesis).
  final bool requiresPatchBank;

  const SierraMidiDeviceCapabilities({
    required this.channelFilterDevice,
    required this.polyphony,
    required this.requiresPatchBank,
  });
}

/// Frozen v1 sequencing contract for SCI MIDI backends. See the file
/// header for the semantics each method promises.
abstract class SierraMidiDevice {
  /// Resets all channel/voice state and powers the device on.
  void open();

  /// Applies header channel init (voice assignment, default patch, ...)
  /// before any event is handled.
  void initTrack(SciMidiTrack track);

  /// Receives one sequencer event in tick order, including complete
  /// SysEx payloads. Implementations that ignore SysEx must document it.
  void handleEvent(SciMidiEvent event);

  /// Sets master volume in the SCI domain 0..15.
  void setMasterVolume(int volume);

  /// Current master volume in the SCI domain 0..15.
  int get masterVolume;

  /// Keys off every sounding voice; must leave no stuck voices.
  void allNotesOff();

  /// Capability report for this backend.
  SierraMidiDeviceCapabilities get capabilities;
}
