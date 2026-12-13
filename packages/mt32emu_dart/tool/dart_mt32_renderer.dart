// Copyright (C) 2026 Richard Todd
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Lesser General Public License as published by
// the Free Software Foundation, either version 2.1 of the License, or
// (at your option) any later version.
//
// Pure-Dart Mt32Renderer adapter over the public Mt32Synth API, for
// the Phase 2 oracle harness. Tool code only.

import 'dart:io';
import 'dart:typed_data';

import 'package:mt32emu_dart/mt32emu_dart.dart';

import 'mt32_renderer.dart';

/// Renders through the Dart port, loading ROMs from files.
final class DartMt32Renderer implements Mt32Renderer {
  final Mt32Synth _synth;

  DartMt32Renderer._(this._synth);

  factory DartMt32Renderer.open({
    required String controlRomPath,
    required String pcmRomPath,
  }) {
    return DartMt32Renderer._(
      Mt32Synth.fromRomBytes(
        controlRomBytes: File(controlRomPath).readAsBytesSync(),
        pcmRomBytes: File(pcmRomPath).readAsBytesSync(),
      ),
    );
  }

  @override
  int get nativeSampleRate => _synth.nativeSampleRate;
  @override
  int get droppedMessageCount => _synth.droppedMessageCount;
  @override
  void sendShortMessage(int packed) => _synth.sendShortMessage(packed);
  @override
  void sendSysEx(Uint8List bytes) => _synth.sendSysEx(bytes);
  @override
  void sendSysExNow(Uint8List bytes) => _synth.sendSysExNow(bytes);
  @override
  void renderInto(Int16List out, int frames) => _synth.render(out, frames);
  @override
  void dispose() => _synth.dispose();
}
