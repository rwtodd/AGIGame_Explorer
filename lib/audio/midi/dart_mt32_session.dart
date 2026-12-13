// Pure-Dart MT-32 session backend (Phase 5): adapts
// mt32emu_dart's Mt32Synth to the app's Mt32SynthSession contract.
//
// Mirrors the FFI session's observable contract exactly: MIDI
// queue widened to 8192 before open (Mt32Synth default), queue-full
// drops counted rather than thrown, native-rate 32 kHz digital-only
// rendering, StateError on use after dispose (Mt32Synth enforces).

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_agigame/audio/midi/mt32_synth_session.dart';
import 'package:mt32emu_dart/mt32emu_dart.dart';

/// [Mt32SynthSession] over the pure-Dart mt32emu port.
final class DartMt32Session implements Mt32SynthSession {
  final Mt32Synth _synth;

  DartMt32Session._(this._synth);

  /// Opens a session from ROM file paths (the kernel resolves them
  /// through findMt32Roms, shared with the FFI backend).
  factory DartMt32Session.open({
    required String controlRomPath,
    required String pcmRomPath,
  }) {
    return DartMt32Session._(
      Mt32Synth.fromRomBytes(
        controlRomBytes: File(controlRomPath).readAsBytesSync(),
        pcmRomBytes: File(pcmRomPath).readAsBytesSync(),
      ),
    );
  }

  /// The underlying port instance (tests/debug).
  Mt32Synth get synth => _synth;

  @override
  int get nativeSampleRate => _synth.nativeSampleRate;

  @override
  int get droppedMessageCount => _synth.droppedMessageCount;

  @override
  void sendShortMessage(int status, int data1, int data2) =>
      _synth.sendShort(status, data1, data2);

  @override
  void sendSysEx(Uint8List bytes) => _synth.sendSysEx(bytes);

  @override
  void sendSysExNow(Uint8List bytes) => _synth.sendSysExNow(bytes);

  @override
  void renderInt16(Int16List out, int frames) => _synth.render(out, frames);

  @override
  void dispose() => _synth.dispose();
}
