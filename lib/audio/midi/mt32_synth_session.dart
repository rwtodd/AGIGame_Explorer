// Backend-neutral MT-32 synth session (Phase 5 of
// doc/mt32_opl_dart_libraries_plan.md).
//
// [SciMt32PcmSource] and the SCI kernel program against this
// interface; two implementations exist:
// - DartMt32Session (dart_mt32_session.dart): the pure-Dart
//   mt32emu_dart port. Default backend.
// - Mt32EmuSynth (mt32emu_ffi.dart): the FFI munt session, kept
//   selectable during the Phase 5 soak for A/B comparison, to be
//   removed after the soak per the plan.

import 'dart:typed_data';

import 'package:flutter_agigame/audio/midi/sci_mt32_driver.dart';

/// Which MT-32 emulation backend the kernel opens sessions with.
enum SciMt32Backend {
  /// Pure-Dart mt32emu_dart port (default since Phase 5).
  dart,

  /// FFI libmt32emu session (soak/A/B fallback).
  ffi;

  /// Parses the persisted setting value; unknown values give dart.
  static SciMt32Backend fromName(String? name) =>
      name == 'ffi' ? SciMt32Backend.ffi : SciMt32Backend.dart;
}

/// One opened MT-32 synth session: message sink plus native-rate
/// PCM rendering. Owned by the SCI kernel; sources never dispose it.
abstract class Mt32SynthSession implements SciMt32MessageSink {
  /// Native stereo output rate (32000 with the digital-only pins).
  int get nativeSampleRate;

  /// Messages dropped because the synth's event queue was full.
  int get droppedMessageCount;

  /// Renders [frames] interleaved stereo frames at the native rate
  /// into [out] (must hold at least frames * 2 samples).
  void renderInt16(Int16List out, int frames);

  /// Closes the session. Idempotent; later use throws StateError.
  void dispose();
}
