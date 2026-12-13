import 'dart:io';
import 'dart:typed_data';

import 'package:mt32emu_dart/mt32emu_dart.dart';
import 'package:test/test.dart';

import '../tool/ffi_mt32_renderer.dart';
import '../tool/mt32_script.dart';
import '../tool/oracle_compare.dart';
import '../tool/pcm_metrics.dart';

/// Phase 4.5 differential gates: float renderer and analog output
/// modes vs FFI munt 2.8.4 configured identically. Skips without
/// the native library or user-supplied ROMs.
///
/// Measured 2026-12-08 (CM-32L, single-note script): every mode
/// landed at correlation 0.99975, rmsError ~14.1, peak error <= 67 —
/// the same TVP-jitter-dominated profile as the integer gate.
/// Bounds below keep roughly 3x headroom over measurement.
void main() {
  final oracle = resolveOracle();
  final skipReason = oracle != null
      ? false
      : 'libmt32emu and/or ROMs unavailable '
            '(set MT32EMU_LIBRARY and MT32EMU_ROM_DIR)';

  Mt32Script scaled(Mt32Script s, int rate) {
    int sc(int f) => (f * rate) ~/ 32000;
    return Mt32Script(
      s.events
          .map(
            (e) => switch (e) {
              ShortEvent(:final packed) => ShortEvent(sc(e.frame), packed),
              SysexEvent(:final bytes, :final now) => SysexEvent(
                sc(e.frame),
                bytes,
                now: now,
              ),
            },
          )
          .toList(),
      sc(s.totalFrames),
    );
  }

  void dispatch(
    Mt32Script s,
    void Function(Mt32ScriptEvent) onEvent,
    void Function(int from, int frames) onRender,
  ) {
    var generated = 0;
    var next = 0;
    while (generated < s.totalFrames) {
      while (next < s.events.length && s.events[next].frame <= generated) {
        onEvent(s.events[next++]);
      }
      var limit = s.totalFrames;
      if (next < s.events.length && s.events[next].frame < limit) {
        limit = s.events[next].frame;
      }
      if (limit > generated) {
        onRender(generated, limit - generated);
        generated = limit;
      }
    }
  }

  Int16List toInt16(Float32List buf) => Int16List.fromList(
    buf.map((v) => (v * 32768).round().clamp(-32768, 32767)).toList(),
  );

  void runMode(
    AnalogOutputMode mode,
    int ffiMode, {
    bool floatRenderer = false,
  }) {
    final rate = switch (mode) {
      AnalogOutputMode.accurate => 48000,
      AnalogOutputMode.oversampled => 96000,
      _ => 32000,
    };
    final script = scaled(singleNoteScript(), rate);

    final ffi = FfiMt32Renderer.open(
      libraryPath: oracle!.libraryPath,
      controlRomPath: oracle.controlRom,
      pcmRomPath: oracle.pcmRom,
      analogMode: ffiMode,
      rendererType: floatRenderer ? 1 : 0,
    );
    expect(ffi.nativeSampleRate, rate);
    final Int16List ffiPcm;
    if (floatRenderer) {
      final buf = Float32List(script.totalFrames * 2);
      dispatch(
        script,
        (e) {
          switch (e) {
            case ShortEvent(:final packed):
              ffi.sendShortMessage(packed);
            case SysexEvent(:final bytes, :final now):
              now ? ffi.sendSysExNow(bytes) : ffi.sendSysEx(bytes);
          }
        },
        (from, n) {
          ffi.renderFloatInto(Float32List.sublistView(buf, from * 2), n);
        },
      );
      ffiPcm = toInt16(buf);
    } else {
      ffiPcm = script.renderWith(ffi);
    }
    ffi.dispose();

    final dart = Mt32Synth.fromRomBytes(
      controlRomBytes: File(oracle.controlRom).readAsBytesSync(),
      pcmRomBytes: File(oracle.pcmRom).readAsBytesSync(),
      analogOutputMode: mode,
      floatRenderer: floatRenderer,
    );
    expect(dart.nativeSampleRate, rate);
    final Int16List dartPcm;
    if (floatRenderer) {
      final buf = Float32List(script.totalFrames * 2);
      dispatch(
        script,
        (e) {
          switch (e) {
            case ShortEvent(:final packed):
              dart.sendShortMessage(packed);
            case SysexEvent(:final bytes, :final now):
              now ? dart.sendSysExNow(bytes) : dart.sendSysEx(bytes);
          }
        },
        (from, n) {
          dart.renderFloat(Float32List.sublistView(buf, from * 2), n);
        },
      );
      dartPcm = toInt16(buf);
    } else {
      final buf = Int16List(script.totalFrames * 2);
      dispatch(
        script,
        (e) {
          switch (e) {
            case ShortEvent(:final packed):
              dart.sendShortMessage(packed);
            case SysexEvent(:final bytes, :final now):
              now ? dart.sendSysExNow(bytes) : dart.sendSysEx(bytes);
          }
        },
        (from, n) {
          dart.render(Int16List.sublistView(buf, from * 2), n);
        },
      );
      dartPcm = buf;
    }
    dart.dispose();

    final cmp = comparePcm(ffiPcm, dartPcm);
    expect(pcmPeakAbs(dartPcm), greaterThan(500));
    expect(cmp.correlation, greaterThan(0.999), reason: '$cmp');
    expect(cmp.rmsError, lessThan(40), reason: '$cmp');
  }

  test('float renderer, digital-only', () {
    runMode(AnalogOutputMode.digitalOnly, 0, floatRenderer: true);
  }, skip: skipReason);
  test('int coarse analog mode', () {
    runMode(AnalogOutputMode.coarse, 1);
  }, skip: skipReason);
  test('int accurate analog mode (48 kHz)', () {
    runMode(AnalogOutputMode.accurate, 2);
  }, skip: skipReason);
  test('int oversampled analog mode (96 kHz)', () {
    runMode(AnalogOutputMode.oversampled, 3);
  }, skip: skipReason);
}
