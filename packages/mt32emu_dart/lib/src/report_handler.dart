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
// Pure-Dart port of the ReportHandler class family from Synth.h /
// Synth.cpp (munt libmt32emu 2.8.4). Upstream layers ReportHandler,
// ReportHandler2 and ReportHandler3 for ABI reasons; Dart has no ABI
// constraint, so one class carries every callback. All defaults are
// no-ops (upstream's default handler prints debug/LCD text to stdout;
// host applications that want that can subclass and print).

/// Client-supplied callbacks for errors and informational events.
class ReportHandler {
  /// Control ROM could not be identified/loaded.
  void onErrorControlROM() {}

  /// PCM ROM could not be identified/loaded.
  void onErrorPCMROM() {}

  /// A new custom message is shown on the emulated LCD.
  void showLCDMessage(String message) {}

  /// A MIDI message was actually processed.
  void onMIDIMessagePlayed() {}

  /// The input MIDI queue overflowed. Return true if a recovery
  /// action was taken and another enqueue attempt is desired.
  bool onMIDIQueueOverflow() => false;

  /// A System Realtime MIDI message was detected at the input.
  void onMIDISystemRealtime(int systemRealtime) {}

  void onDeviceReset() {}
  void onDeviceReconfig() {}
  void onNewReverbMode(int mode) {}
  void onNewReverbTime(int time) {}
  void onNewReverbLevel(int level) {}
  void onPolyStateChanged(int partNum) {}
  void onProgramChanged(int partNum, String soundGroupName, String patchName) {}

  /// The emulated LCD state changed (query via the synth).
  void onLCDStateUpdated() {}

  /// The emulated MIDI MESSAGE LED changed state.
  void onMidiMessageLEDStateUpdated(bool ledState) {}

  /// A NoteOn could not be played for lack of free partials.
  void onNoteOnIgnored(int partialsNeeded, int partialsFree) {}

  /// The allocator started silencing a playing poly to free
  /// partials for a NoteOn.
  void onPlayingPolySilenced(int partialsNeeded, int partialsFree) {}
}
