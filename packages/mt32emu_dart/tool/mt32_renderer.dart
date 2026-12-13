// Copyright (C) 2026 Richard Todd
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Lesser General Public License as published by
// the Free Software Foundation, either version 2.1 of the License, or
// (at your option) any later version.
//
// Backend-neutral render surface for the oracle harness. The FFI
// munt renderer (ffi_mt32_renderer.dart) implements it today; the
// pure-Dart port is adapted to it in Phase 3 so one script can drive
// both. Tool code only; not part of the package API.

import 'dart:typed_data';

/// The subset of the mt32emu C API the harness exercises, mirroring
/// the app's `SciMt32MessageSink` + render contract.
abstract class Mt32Renderer {
  /// Native stereo output sample rate (32000 with the app's pins).
  int get nativeSampleRate;

  /// Messages dropped because the MIDI event queue was full.
  int get droppedMessageCount;

  /// Queues a packed short message (`status | data1<<8 | data2<<16`).
  void sendShortMessage(int packed);

  /// Queues a complete F0..F7 SysEx buffer.
  void sendSysEx(Uint8List bytes);

  /// Applies a complete F0..F7 SysEx buffer immediately, bypassing
  /// the queue (used for one-time init writes, as in the app).
  void sendSysExNow(Uint8List bytes);

  /// Renders [frames] interleaved stereo frames into [out], which
  /// must hold at least `frames * 2` samples.
  void renderInto(Int16List out, int frames);

  /// Releases the synth. Idempotent.
  void dispose();
}
