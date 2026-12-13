// Copyright (C) 2026 Richard Todd
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Lesser General Public License as published by
// the Free Software Foundation, either version 2.1 of the License, or
// (at your option) any later version.
//
// Minimal FFI binding to upstream libmt32emu, used ONLY by the
// oracle harness as the reference renderer. Pins match the
// flutter_agigame app exactly (DIGITAL_ONLY, BIT16S renderer, GOOD
// SRC quality, MIDI queue 8192, native 32 kHz output). Tool code
// only; the package core never imports dart:ffi.

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'mt32_renderer.dart';

typedef _CreateContextNative = Pointer<Void> Function(
  Pointer<Void> reportHandler,
  Pointer<Void> instanceData,
);
typedef _FreeContextNative = Void Function(Pointer<Void> context);
typedef _AddRomFileNative = Int32 Function(
  Pointer<Void> context,
  Pointer<Utf8> filename,
);
typedef _OpenSynthNative = Int32 Function(Pointer<Void> context);
typedef _CloseSynthNative = Void Function(Pointer<Void> context);
typedef _PlayMsgNative = Int32 Function(Pointer<Void> context, Uint32 msg);
typedef _PlaySysexNative = Int32 Function(
  Pointer<Void> context,
  Pointer<Uint8> sysex,
  Uint32 len,
);
typedef _PlaySysexNowNative = Void Function(
  Pointer<Void> context,
  Pointer<Uint8> sysex,
  Uint32 len,
);
typedef _RenderBit16sNative = Void Function(
  Pointer<Void> context,
  Pointer<Int16> stream,
  Uint32 len,
);
typedef _RenderFloatNative = Void Function(
  Pointer<Void> context,
  Pointer<Float> stream,
  Uint32 len,
);
typedef _GetSampleRateNative = Uint32 Function(Pointer<Void> context);
typedef _SetModeNative = Void Function(Pointer<Void> context, Int32 mode);
typedef _SetQueueSizeNative = Uint32 Function(
  Pointer<Void> context,
  Uint32 queueSize,
);

const int _kQueueFull = -6;
const int _kQueueSize = 8192;

/// Reference renderer over a locally built libmt32emu.
final class FfiMt32Renderer implements Mt32Renderer {
  final Pointer<Void> _ctx;
  final _Bindings _b;
  int _dropped = 0;
  bool _disposed = false;

  FfiMt32Renderer._(this._ctx, this._b);

  /// Opens a synth from ROM file paths in [libraryPath]'s library.
  /// [analogMode]: 0 digital-only, 1 coarse, 2 accurate,
  /// 3 oversampled. [rendererType]: 0 BIT16S, 1 FLOAT.
  factory FfiMt32Renderer.open({
    required String libraryPath,
    required String controlRomPath,
    required String pcmRomPath,
    int analogMode = 0,
    int rendererType = 0,
  }) {
    final b = _Bindings(DynamicLibrary.open(libraryPath));
    final ctx = b.createContext(nullptr, nullptr);
    if (ctx == nullptr) throw StateError('mt32emu_create_context failed');
    void check(int rc, String what) {
      if (rc < 0) {
        b.freeContext(ctx);
        throw StateError('$what failed (rc=$rc)');
      }
    }

    for (final path in [controlRomPath, pcmRomPath]) {
      final native = path.toNativeUtf8();
      try {
        check(b.addRomFile(ctx, native), 'mt32emu_add_rom_file($path)');
      } finally {
        malloc.free(native);
      }
    }
    b.setAnalogOutputMode(ctx, analogMode);
    b.setSrcQuality(ctx, 2); // GOOD
    b.selectRendererType(ctx, rendererType);
    b.setMidiEventQueueSize(ctx, _kQueueSize);
    check(b.openSynth(ctx), 'mt32emu_open_synth');
    return FfiMt32Renderer._(ctx, b);
  }

  void _checkUsable() {
    if (_disposed) throw StateError('FfiMt32Renderer used after dispose');
  }

  @override
  int get nativeSampleRate {
    _checkUsable();
    return _b.getSampleRate(_ctx);
  }

  @override
  int get droppedMessageCount => _dropped;

  @override
  void sendShortMessage(int packed) {
    _checkUsable();
    final rc = _b.playMsg(_ctx, packed);
    if (rc == _kQueueFull) {
      _dropped++;
    } else if (rc < 0) {
      throw StateError('mt32emu_play_msg failed (rc=$rc)');
    }
  }

  @override
  void sendSysEx(Uint8List bytes) {
    _checkUsable();
    final buf = malloc.allocate<Uint8>(bytes.length);
    try {
      buf.asTypedList(bytes.length).setAll(0, bytes);
      final rc = _b.playSysex(_ctx, buf, bytes.length);
      if (rc == _kQueueFull) {
        _dropped++;
      } else if (rc < 0) {
        throw StateError('mt32emu_play_sysex failed (rc=$rc)');
      }
    } finally {
      malloc.free(buf);
    }
  }

  @override
  void sendSysExNow(Uint8List bytes) {
    _checkUsable();
    final buf = malloc.allocate<Uint8>(bytes.length);
    try {
      buf.asTypedList(bytes.length).setAll(0, bytes);
      _b.playSysexNow(_ctx, buf, bytes.length);
    } finally {
      malloc.free(buf);
    }
  }

  @override
  void renderInto(Int16List out, int frames) {
    _checkUsable();
    if (out.length < frames * 2) {
      throw ArgumentError('out too small for $frames stereo frames');
    }
    final buf = malloc.allocate<Int16>(frames * 2 * sizeOf<Int16>());
    try {
      _b.renderBit16s(_ctx, buf, frames);
      out.setRange(0, frames * 2, buf.asTypedList(frames * 2));
    } finally {
      malloc.free(buf);
    }
  }

  /// Float render (mt32emu_render_float), for FLOAT-renderer mode.
  void renderFloatInto(Float32List out, int frames) {
    _checkUsable();
    if (out.length < frames * 2) {
      throw ArgumentError('out too small for $frames stereo frames');
    }
    final buf = malloc.allocate<Float>(frames * 2 * sizeOf<Float>());
    try {
      _b.renderFloat(_ctx, buf, frames);
      out.setRange(0, frames * 2, buf.asTypedList(frames * 2));
    } finally {
      malloc.free(buf);
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _b.closeSynth(_ctx);
    _b.freeContext(_ctx);
  }
}

final class _Bindings {
  final Pointer<Void> Function(Pointer<Void>, Pointer<Void>) createContext;
  final void Function(Pointer<Void>) freeContext;
  final int Function(Pointer<Void>, Pointer<Utf8>) addRomFile;
  final int Function(Pointer<Void>) openSynth;
  final void Function(Pointer<Void>) closeSynth;
  final int Function(Pointer<Void>, int) playMsg;
  final int Function(Pointer<Void>, Pointer<Uint8>, int) playSysex;
  final void Function(Pointer<Void>, Pointer<Uint8>, int) playSysexNow;
  final void Function(Pointer<Void>, Pointer<Int16>, int) renderBit16s;
  final void Function(Pointer<Void>, Pointer<Float>, int) renderFloat;
  final int Function(Pointer<Void>) getSampleRate;
  final void Function(Pointer<Void>, int) setAnalogOutputMode;
  final void Function(Pointer<Void>, int) setSrcQuality;
  final void Function(Pointer<Void>, int) selectRendererType;
  final int Function(Pointer<Void>, int) setMidiEventQueueSize;

  _Bindings(DynamicLibrary lib)
    : createContext = lib
          .lookup<NativeFunction<_CreateContextNative>>(
            'mt32emu_create_context',
          )
          .asFunction(),
      freeContext = lib
          .lookup<NativeFunction<_FreeContextNative>>('mt32emu_free_context')
          .asFunction(),
      addRomFile = lib
          .lookup<NativeFunction<_AddRomFileNative>>('mt32emu_add_rom_file')
          .asFunction(),
      openSynth = lib
          .lookup<NativeFunction<_OpenSynthNative>>('mt32emu_open_synth')
          .asFunction(),
      closeSynth = lib
          .lookup<NativeFunction<_CloseSynthNative>>('mt32emu_close_synth')
          .asFunction(),
      playMsg = lib
          .lookup<NativeFunction<_PlayMsgNative>>('mt32emu_play_msg')
          .asFunction(),
      playSysex = lib
          .lookup<NativeFunction<_PlaySysexNative>>('mt32emu_play_sysex')
          .asFunction(),
      playSysexNow = lib
          .lookup<NativeFunction<_PlaySysexNowNative>>('mt32emu_play_sysex_now')
          .asFunction(),
      renderBit16s = lib
          .lookup<NativeFunction<_RenderBit16sNative>>('mt32emu_render_bit16s')
          .asFunction(),
      renderFloat = lib
          .lookup<NativeFunction<_RenderFloatNative>>('mt32emu_render_float')
          .asFunction(),
      getSampleRate = lib
          .lookup<NativeFunction<_GetSampleRateNative>>(
            'mt32emu_get_actual_stereo_output_samplerate',
          )
          .asFunction(),
      setAnalogOutputMode = lib
          .lookup<NativeFunction<_SetModeNative>>(
            'mt32emu_set_analog_output_mode',
          )
          .asFunction(),
      setSrcQuality = lib
          .lookup<NativeFunction<_SetModeNative>>(
            'mt32emu_set_samplerate_conversion_quality',
          )
          .asFunction(),
      selectRendererType = lib
          .lookup<NativeFunction<_SetModeNative>>(
            'mt32emu_select_renderer_type',
          )
          .asFunction(),
      setMidiEventQueueSize = lib
          .lookup<NativeFunction<_SetQueueSizeNative>>(
            'mt32emu_set_midi_event_queue_size',
          )
          .asFunction();
}
