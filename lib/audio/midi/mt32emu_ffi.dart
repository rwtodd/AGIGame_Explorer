// Munt mt32emu FFI bindings + session (Stage M2 spike, macOS).
//
// ALL dart:ffi interop lives in this one file (plan exit gate: the FFI
// layer is isolated with no Flutter imports). Implements
// [SciMt32MessageSink] over Munt's C API (LGPL-2.1, dynamically linked).
//
// Native-rate findings (from upstream `Synth::getStereoOutputSampleRate`:
// DIGITAL_ONLY/COARSE render at the 32,000 Hz synth rate; ACCURATE at
// 48,000; OVERSAMPLED at 96,000; upstream default analog mode is COARSE):
// this session pins NATIVE 32000 Hz by using ANALOG_OUTPUT_DIGITAL_ONLY
// and never calling `mt32emu_set_stereo_output_samplerate` with a nonzero
// target, so Munt's internal SRC never converts to e.g. 44100 — format
// conversion to the output device rate is left to our own PcmResampler
// (M3). `mt32emu_set_samplerate_conversion_quality(GOOD)` is still set
// (harmless when the rate is already native) and the renderer is pinned
// to BIT16S. [nativeSampleRate] reports the context's actual output rate
// via `mt32emu_get_actual_stereo_output_samplerate` (32000 here).
//
// Follow-ups for later stages (not bound here):
// - No report-handler callback is installed (NULL passed); LCD/report
//   events arrive only via polling. `mt32emu_get_display_state` exists
//   upstream (LCD polling, M4) — deliberately not bound in M2.
// - `mt32emu_add_rom_data` is bound (in-memory ROMs, M3 settings path);
//   note upstream does NOT copy the data array — the caller must keep the
//   bytes alive while the context lives. This session retains a copy of
//   byte-ROMs until dispose to honor that contract.
// - Library search path for the packaged app covers the macOS .app
//   bundle layout (Contents/Frameworks); the Windows DLL path is still
//   the bare/Windows-name fallbacks in [Mt32EmuLibrary.load].

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_agigame/audio/midi/mt32_synth_session.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_driver.dart';

// ---------------------------------------------------------------------------
// Native function typedefs (raw FFI interop gen style, mirroring
// lib/audio/mac_audio_queue_sink.dart and lib/audio/windows_wave_out_sink.dart).
// ---------------------------------------------------------------------------

typedef _CreateContextNative = Pointer<Void> Function(
    Pointer<Void> reportHandler, Pointer<Void> instanceData);
typedef _CreateContextDart = Pointer<Void> Function(
    Pointer<Void> reportHandler, Pointer<Void> instanceData);

typedef _FreeContextNative = Void Function(Pointer<Void> context);
typedef _FreeContextDart = void Function(Pointer<Void> context);

typedef _AddRomFileNative = Int32 Function(
    Pointer<Void> context, Pointer<Utf8> filename);
typedef _AddRomFileDart = int Function(
    Pointer<Void> context, Pointer<Utf8> filename);

typedef _AddRomDataNative = Int32 Function(Pointer<Void> context,
    Pointer<Uint8> data, Size dataSize, Pointer<Uint8> sha1Digest);
typedef _AddRomDataDart = int Function(Pointer<Void> context,
    Pointer<Uint8> data, int dataSize, Pointer<Uint8> sha1Digest);

typedef _OpenSynthNative = Int32 Function(Pointer<Void> context);
typedef _OpenSynthDart = int Function(Pointer<Void> context);

typedef _CloseSynthNative = Void Function(Pointer<Void> context);
typedef _CloseSynthDart = void Function(Pointer<Void> context);

typedef _PlayMsgNative = Int32 Function(Pointer<Void> context, Uint32 msg);
typedef _PlayMsgDart = int Function(Pointer<Void> context, int msg);

typedef _PlaySysexNative = Int32 Function(
    Pointer<Void> context, Pointer<Uint8> sysex, Uint32 len);
typedef _PlaySysexDart = int Function(
    Pointer<Void> context, Pointer<Uint8> sysex, int len);

typedef _RenderBit16sNative = Void Function(
    Pointer<Void> context, Pointer<Int16> stream, Uint32 len);
typedef _RenderBit16sDart = void Function(
    Pointer<Void> context, Pointer<Int16> stream, int len);

typedef _GetInternalRenderedSampleCountNative = Uint32 Function(
    Pointer<Void> context);
typedef _GetInternalRenderedSampleCountDart = int Function(
    Pointer<Void> context);

typedef _GetActualStereoOutputSamplerateNative = Uint32 Function(
    Pointer<Void> context);
typedef _GetActualStereoOutputSamplerateDart = int Function(
    Pointer<Void> context);

typedef _SetAnalogOutputModeNative = Void Function(
    Pointer<Void> context, Int32 analogOutputMode);
typedef _SetAnalogOutputModeDart = void Function(
    Pointer<Void> context, int analogOutputMode);

typedef _SetSamplerateConversionQualityNative = Void Function(
    Pointer<Void> context, Int32 quality);
typedef _SetSamplerateConversionQualityDart = void Function(
    Pointer<Void> context, int quality);

typedef _SelectRendererTypeNative = Void Function(
    Pointer<Void> context, Int32 rendererType);
typedef _SelectRendererTypeDart = void Function(
    Pointer<Void> context, int rendererType);

/// `mt32emu_set_midi_event_queue_size(context, queue_size)` returns
/// the actual queue size (rounded up/down to a power of two).
typedef _SetMidiEventQueueSizeNative = Uint32 Function(
    Pointer<Void> context, Uint32 queueSize);
typedef _SetMidiEventQueueSizeDart = int Function(
    Pointer<Void> context, int queueSize);

/// `mt32emu_play_sysex_now(context, sysex, len)` returns void.
typedef _PlaySysexNowNative = Void Function(
    Pointer<Void> context, Pointer<Uint8> sysex, Uint32 len);
typedef _PlaySysexNowDart = void Function(
    Pointer<Void> context, Pointer<Uint8> sysex, int len);

// ---------------------------------------------------------------------------
// mt32emu return codes (upstream c_types.h). Non-negative = success.
// ---------------------------------------------------------------------------

/// Documentation of the upstream `mt32emu_return_code` values. Negative
/// values are errors; positive values from ROM adds mean "ROM added".
const Map<int, String> mt32emuReturnCodeNames = <int, String>{
  0: 'MT32EMU_RC_OK',
  1: 'MT32EMU_RC_ADDED_CONTROL_ROM',
  2: 'MT32EMU_RC_ADDED_PCM_ROM',
  3: 'MT32EMU_RC_ADDED_PARTIAL_CONTROL_ROM',
  4: 'MT32EMU_RC_ADDED_PARTIAL_PCM_ROM',
  -1: 'MT32EMU_RC_ROM_NOT_IDENTIFIED',
  -2: 'MT32EMU_RC_FILE_NOT_FOUND',
  -3: 'MT32EMU_RC_FILE_NOT_LOADED',
  -4: 'MT32EMU_RC_MISSING_ROMS',
  -5: 'MT32EMU_RC_NOT_OPENED',
  -6: 'MT32EMU_RC_QUEUE_FULL',
  -7: 'MT32EMU_RC_ROMS_NOT_PAIRABLE',
  -8: 'MT32EMU_RC_MACHINE_NOT_IDENTIFIED',
  -100: 'MT32EMU_RC_FAILED',
};

String _returnCodeName(int code) =>
    mt32emuReturnCodeNames[code] ?? 'MT32EMU_RC_UNKNOWN($code)';

/// Analog output modes (upstream Enumerations.h).
const int mt32emuAnalogOutputDigitalOnly = 0;
const int mt32emuAnalogOutputCoarse = 1;
const int mt32emuAnalogOutputAccurate = 2;
const int mt32emuAnalogOutputOversampled = 3;

/// Samplerate conversion quality (upstream Enumerations.h).
const int mt32emuSrcQualityGood = 2;

/// Renderer types (upstream Enumerations.h).
const int mt32emuRendererBit16s = 0;

// ---------------------------------------------------------------------------
// Exception
// ---------------------------------------------------------------------------

/// Thrown when the mt32emu library or a synth session cannot be started.
///
/// [candidates] lists every library path tried by [Mt32EmuLibrary.load]
/// (empty when the failure is a session failure, e.g. missing ROMs, with
/// the upstream return code in [message]). This becomes the kernel
/// fallback reason in M3, so [toString] is user-presentable.
class Mt32EmuUnavailableException implements Exception {
  final String message;
  final List<String> candidates;

  const Mt32EmuUnavailableException(this.message, {this.candidates = const []});

  @override
  String toString() {
    final buffer = StringBuffer('MT-32 unavailable: $message');
    if (candidates.isNotEmpty) {
      buffer.write('\nTried library paths:');
      for (final candidate in candidates) {
        buffer.write('\n  - $candidate');
      }
    }
    return buffer.toString();
  }
}

// ---------------------------------------------------------------------------
// Library loading
// ---------------------------------------------------------------------------

/// Resolved `Mt32EmuBindings` for one loaded library.
class Mt32EmuBindings {
  final DynamicLibrary library;

  late final _CreateContextDart _createContext;
  late final _FreeContextDart _freeContext;
  late final _AddRomFileDart _addRomFile;
  late final _AddRomDataDart _addRomData;
  late final _OpenSynthDart _openSynth;
  late final _CloseSynthDart _closeSynth;
  late final _PlayMsgDart _playMsg;
  late final _PlaySysexDart _playSysex;
  late final _RenderBit16sDart _renderBit16s;
  late final _GetInternalRenderedSampleCountDart _getInternalRenderedSampleCount;
  late final _GetActualStereoOutputSamplerateDart
      _getActualStereoOutputSamplerate;
  late final _SetAnalogOutputModeDart _setAnalogOutputMode;
  late final _SetSamplerateConversionQualityDart
      _setSamplerateConversionQuality;
  late final _SelectRendererTypeDart _selectRendererType;
  late final _SetMidiEventQueueSizeDart _setMidiEventQueueSize;
  late final _PlaySysexNowDart _playSysexNow;

  Mt32EmuBindings(this.library) {
    _createContext = library
        .lookup<
            NativeFunction<
                _CreateContextNative>>('mt32emu_create_context')
        .asFunction();
    _freeContext = library
        .lookup<NativeFunction<_FreeContextNative>>('mt32emu_free_context')
        .asFunction();
    _addRomFile = library
        .lookup<NativeFunction<_AddRomFileNative>>('mt32emu_add_rom_file')
        .asFunction();
    _addRomData = library
        .lookup<NativeFunction<_AddRomDataNative>>('mt32emu_add_rom_data')
        .asFunction();
    _openSynth = library
        .lookup<NativeFunction<_OpenSynthNative>>('mt32emu_open_synth')
        .asFunction();
    _closeSynth = library
        .lookup<NativeFunction<_CloseSynthNative>>('mt32emu_close_synth')
        .asFunction();
    _playMsg = library
        .lookup<NativeFunction<_PlayMsgNative>>('mt32emu_play_msg')
        .asFunction();
    _playSysex = library
        .lookup<NativeFunction<_PlaySysexNative>>('mt32emu_play_sysex')
        .asFunction();
    _renderBit16s = library
        .lookup<NativeFunction<_RenderBit16sNative>>('mt32emu_render_bit16s')
        .asFunction();
    _getInternalRenderedSampleCount = library
        .lookup<NativeFunction<_GetInternalRenderedSampleCountNative>>(
            'mt32emu_get_internal_rendered_sample_count')
        .asFunction();
    _getActualStereoOutputSamplerate = library
        .lookup<NativeFunction<_GetActualStereoOutputSamplerateNative>>(
            'mt32emu_get_actual_stereo_output_samplerate')
        .asFunction();
    _setAnalogOutputMode = library
        .lookup<NativeFunction<_SetAnalogOutputModeNative>>(
            'mt32emu_set_analog_output_mode')
        .asFunction();
    _setSamplerateConversionQuality = library
        .lookup<NativeFunction<_SetSamplerateConversionQualityNative>>(
            'mt32emu_set_samplerate_conversion_quality')
        .asFunction();
    _selectRendererType = library
        .lookup<NativeFunction<_SelectRendererTypeNative>>(
            'mt32emu_select_renderer_type')
        .asFunction();
    _setMidiEventQueueSize = library
        .lookup<NativeFunction<_SetMidiEventQueueSizeNative>>(
            'mt32emu_set_midi_event_queue_size')
        .asFunction();
    _playSysexNow = library
        .lookup<NativeFunction<_PlaySysexNowNative>>('mt32emu_play_sysex_now')
        .asFunction();
  }
}

/// Loads the mt32emu dynamic library.
///
/// Resolution order:
/// 1. explicit [libraryPath] argument,
/// 2. `MT32EMU_LIBRARY` environment variable (desktop only — guarded by
///    [Platform.isIOS]/Android is not needed; this is a desktop spike and
///    `Platform.environment` throws on web, so callers on web should skip),
/// 3. packaged-app locations relative to the executable (macOS .app
///    bundle layout: `../Frameworks/` first, then `../Resources/`, then
///    the executable directory itself),
/// 4. repo-relative `build/mt32emu/libmt32emu.dylib` (on Windows the
///    sibling DLL name), relative to BOTH [Directory.current] and the
///    directory of [Platform.resolvedExecutable] (both candidates tried),
/// 5. bare library name (`libmt32emu.dylib` on macOS, `mt32emu.dll` on
///    Windows) via [DynamicLibrary.open] (system search path).
///
/// To ship the dylib inside a macOS app, copy the universal build into
/// `App.app/Contents/Frameworks/libmt32emu.dylib` (see
/// `tool/build_mt32emu.sh --dest` / `MT32EMU_DEST`); no install-name or
/// rpath work is needed because the library is opened by absolute path.
/// The app bundle must be re-signed after adding the dylib.
///
/// Throws [Mt32EmuUnavailableException] carrying every candidate path
/// tried. Availability checking is the caller's job via this exception
/// (no `tryProbe` — exception-only, by design).
class Mt32EmuLibrary {
  const Mt32EmuLibrary._();

  static String get _bareName =>
      Platform.isWindows ? 'mt32emu.dll' : 'libmt32emu.dylib';

  static String get _buildDylibName =>
      Platform.isWindows ? 'mt32emu.dll' : 'libmt32emu.dylib';

  /// The ordered library path candidates tried by [load], as a pure
  /// function of its inputs (no `Platform`/`File` access), so the
  /// ordering is unit-testable without touching the filesystem.
  ///
  /// [exeDir] is the directory of the running executable
  /// (`Platform.resolvedExecutable`'s parent), [currentDir] the working
  /// directory, [libName] the library file name. The bare library name
  /// (step 5 above) is included as the last entry; [load] passes it to
  /// [DynamicLibrary.open] for the system search path, like the paths.
  static List<String> candidatePaths({
    required String exeDir,
    required String currentDir,
    String? libraryPath,
    String? env,
    required String libName,
  }) {
    final paths = <String>[];
    if (libraryPath != null && libraryPath.isNotEmpty) {
      paths.add(libraryPath);
    }
    if (env != null && env.isNotEmpty) {
      paths.add(env);
    }
    // Packaged-app locations (macOS .app bundle layout: the executable
    // lives in Contents/MacOS/). Frameworks is the standard embedding
    // directory; Resources and the executable directory itself are
    // harmless fallbacks. These never exist for a dev-repo run, so the
    // repo-relative candidates below keep today's behavior untouched.
    paths.add('$exeDir/../Frameworks/$libName');
    paths.add('$exeDir/../Resources/$libName');
    paths.add('$exeDir/$libName');
    // Dev-repo layout.
    paths.add('$currentDir/build/mt32emu/$libName');
    paths.add('$exeDir/build/mt32emu/$libName');
    paths.add('$exeDir/../build/mt32emu/$libName');
    // System search path.
    paths.add(libName);
    return paths;
  }

  static Mt32EmuBindings load({String? libraryPath}) {
    final env = Platform.environment['MT32EMU_LIBRARY'];
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final paths = candidatePaths(
      exeDir: exeDir,
      currentDir: Directory.current.path,
      libraryPath: libraryPath,
      env: env,
      libName: _buildDylibName,
    );

    final candidates = <String>[];
    for (final candidate in paths) {
      final isExplicit = libraryPath != null &&
          libraryPath.isNotEmpty &&
          candidate == libraryPath;
      final isEnv = env != null &&
          env.isNotEmpty &&
          candidate == env &&
          !isExplicit;
      candidates.add(isEnv ? 'env MT32EMU_LIBRARY=$env' : candidate);
      // Explicit and env candidates are tried even when the file does
      // not exist (matching the pre-bundling behavior: a typo surfaces
      // the load error instead of silently falling through); the
      // discovered locations are tried only when present, with the
      // bare name last falling back to the system search path.
      if (isExplicit || isEnv || File(candidate).existsSync() || candidate == _bareName) {
        try {
          return Mt32EmuBindings(DynamicLibrary.open(candidate));
        } on ArgumentError catch (e) {
          throw Mt32EmuUnavailableException(
            'Failed to load mt32emu from "$candidate": $e',
            candidates: candidates,
          );
        }
      }
    }

    throw Mt32EmuUnavailableException(
      'mt32emu library not found',
      candidates: candidates,
    );
  }
}

// ---------------------------------------------------------------------------
// Session
// ---------------------------------------------------------------------------

/// MIDI event queue size requested for every session (upstream
/// default is 1024). The driver schedules short messages into the
/// future by emulated MIDI transfer time, so dense music legitimately
/// holds backlogged future events; 8192 gives headroom so a full patch
/// dump no longer overflows a busy queue (MT32EMU_RC_QUEUE_FULL).
const int kMt32EmuMidiEventQueueSize = 8192;

/// MT32EMU_RC_QUEUE_FULL (upstream c_types.h): the event queue was
/// full when a message was submitted. Handled non-fatally (see
/// [Mt32EmuSynth.droppedMessageCount]).
const int mt32emuRcQueueFull = -6;

/// One open mt32emu synth session, implementing [SciMt32MessageSink].
///
/// Created via [Mt32EmuSynth.open]. Every native return code is checked:
/// a negative (error) code from ROM adds / open / play throws
/// [Mt32EmuUnavailableException] carrying the upstream
/// `mt32emu_return_code` value; the context is freed on partial failure
/// (no leaked context).
///
/// Overflow policy: a queue-full (-6) from `playMsg`/`playSysex` drops
/// the message, increments [droppedMessageCount], and keeps going —
/// it must never throw into the engine tick (the SQ3 crash: a patch
/// dump into a busy queue escaped and left the kernel stop path
/// half-executed). All other negative codes still throw
/// [Mt32EmuUnavailableException]. With the 8192 queue plus the
/// dump-once session policy, a drop should be unreachable; if it ever
/// fires, a single dropped note under pathological backlog beats
/// crashing playback.
///
/// Packed short-message word: `status | data1 << 8 | data2 << 16`, with a
/// 0 byte for [SciMt32MessageSink]'s `data2 == -1` (one-data-byte
/// messages). Verified against upstream `Synth::playMsgNow`: the status
/// byte is low, data1 at bits 8–15, data2 at bits 16–23, and for
/// program-change/channel-pressure commands (0xC0/0xE0) data2 is ignored
/// entirely — so packing 0 for -1 is exact.
///
/// Single-isolate only: a Munt context is not thread-safe and pointers
/// cannot cross isolates. Create, use, and dispose in one isolate.
class Mt32EmuSynth implements Mt32SynthSession {
  final Mt32EmuBindings _bindings;
  Pointer<Void> _context = nullptr;
  Pointer<Int16> _renderBuffer = nullptr;
  int _renderBufferFrames = 0;
  Pointer<Uint8> _sysexBuffer = nullptr;
  int _sysexBufferBytes = 0;

  /// Retained copies of byte-ROMs: upstream `add_rom_data` does NOT copy,
  /// so these must outlive the context (freed on [dispose]).
  final List<Pointer<Uint8>> _ownedRomData = [];
  final List<int> _ownedRomDataSizes = [];

  bool _disposed = false;
  bool _synthOpen = false;
  int _droppedMessageCount = 0;

  /// Messages dropped because the MIDI event queue was full
  /// (MT32EMU_RC_QUEUE_FULL) since this session was opened.
  ///
  /// Never thrown; the message is dropped and rendering continues.
  /// Zero in normal operation (see the overflow policy above).
  @override
  int get droppedMessageCount => _droppedMessageCount;

  Mt32EmuSynth._(this._bindings);

  /// Opens a synth session: creates the context, adds ROMs, pins
  /// native-rate rendering (see file header), then `open_synth`.
  ///
  /// ROMs may be supplied as file paths ([controlRomPath]/[pcmRomPath])
  /// and/or in-memory bytes ([controlRomData]/[pcmRomData]); at least one
  /// control and one PCM source is required (a missing ROM fails
  /// `open_synth` with MT32EMU_RC_MISSING_ROMS).
  factory Mt32EmuSynth.open({
    required Mt32EmuBindings bindings,
    String? controlRomPath,
    String? pcmRomPath,
    Uint8List? controlRomData,
    Uint8List? pcmRomData,
  }) {
    final synth = Mt32EmuSynth._(bindings);
    try {
      synth._open(
        bindings: bindings,
        controlRomPath: controlRomPath,
        pcmRomPath: pcmRomPath,
        controlRomData: controlRomData,
        pcmRomData: pcmRomData,
      );
      return synth;
    } on Mt32EmuUnavailableException {
      synth._cleanupOnFailedOpen();
      rethrow;
    } catch (e) {
      synth._cleanupOnFailedOpen();
      throw Mt32EmuUnavailableException('mt32emu open failed: $e');
    }
  }

  void _open({
    required Mt32EmuBindings bindings,
    String? controlRomPath,
    String? pcmRomPath,
    Uint8List? controlRomData,
    Uint8List? pcmRomData,
  }) {
    final context = bindings._createContext(nullptr, nullptr);
    if (context == nullptr) {
      throw const Mt32EmuUnavailableException(
          'mt32emu_create_context returned NULL');
    }
    _context = context;

    if (controlRomPath != null) {
      _addRomFile(controlRomPath);
    }
    if (pcmRomPath != null) {
      _addRomFile(pcmRomPath);
    }
    if (controlRomData != null) {
      _addRomData(controlRomData);
    }
    if (pcmRomData != null) {
      _addRomData(pcmRomData);
    }

    // Pin native 32000 Hz output: DIGITAL_ONLY analog mode (no analog
    // upsampling), default output rate (never set a target rate), GOOD
    // internal SRC quality, BIT16S renderer. This MUST precede open_synth.
    bindings._setAnalogOutputMode(_context, mt32emuAnalogOutputDigitalOnly);
    bindings._setSamplerateConversionQuality(
        _context, mt32emuSrcQualityGood);
    bindings._selectRendererType(_context, mt32emuRendererBit16s);

    // Widen the MIDI event queue before open_synth. The return value
    // is the actual (power-of-two) size; a mismatch is tolerated
    // (Munt clamps to the nearest power of two — 8192 is exact, so
    // any mismatch only means a smaller effective queue).
    final queueSize = bindings._setMidiEventQueueSize(
        _context, kMt32EmuMidiEventQueueSize);
    assert(queueSize == kMt32EmuMidiEventQueueSize,
        'mt32emu queue size $queueSize != requested $kMt32EmuMidiEventQueueSize');

    final rc = bindings._openSynth(_context);
    if (rc < 0) {
      throw Mt32EmuUnavailableException(
          'mt32emu_open_synth failed: ${_returnCodeName(rc)} ($rc)');
    }
    _synthOpen = true;
  }

  void _addRomFile(String path) {
    final name = path.toNativeUtf8();
    try {
      final rc = _bindings._addRomFile(_context, name);
      if (rc < 0) {
        throw Mt32EmuUnavailableException(
            'mt32emu_add_rom_file("$path") failed: ${_returnCodeName(rc)} ($rc)');
      }
    } finally {
      calloc.free(name);
    }
  }

  void _addRomData(Uint8List data) {
    final ptr = calloc<Uint8>(data.length);
    ptr.asTypedList(data.length).setAll(0, data);
    _ownedRomData.add(ptr);
    _ownedRomDataSizes.add(data.length);
    final rc = _bindings._addRomData(_context, ptr, data.length, nullptr);
    if (rc < 0) {
      throw Mt32EmuUnavailableException(
          'mt32emu_add_rom_data (${data.length} bytes) failed: ${_returnCodeName(rc)} ($rc)');
    }
  }

  void _cleanupOnFailedOpen() {
    if (_synthOpen) {
      _bindings._closeSynth(_context);
      _synthOpen = false;
    }
    if (_context != nullptr) {
      _bindings._freeContext(_context);
      _context = nullptr;
    }
    for (var i = 0; i < _ownedRomData.length; i++) {
      calloc.free(_ownedRomData[i]);
    }
    _ownedRomData.clear();
    _ownedRomDataSizes.clear();
    _disposed = true;
  }

  /// Actual output sample rate reported by the context (32000 with the
  /// native-rate settings above; asserted in tests, not assumed blindly).
  @override
  int get nativeSampleRate {
    _checkUsable();
    return _bindings._getActualStereoOutputSamplerate(_context);
  }

  /// Global count of samples rendered since the context was created (at
  /// the native 32000 Hz synth rate, per upstream docs).
  int get renderedSampleCount {
    _checkUsable();
    return _bindings._getInternalRenderedSampleCount(_context);
  }

  @override
  void sendShortMessage(int status, int data1, int data2) {
    _checkUsable();
    final packed =
        (status & 0xFF) | ((data1 & 0xFF) << 8) | (((data2 < 0 ? 0 : data2) & 0xFF) << 16);
    final rc = _bindings._playMsg(_context, packed);
    if (rc == mt32emuRcQueueFull) {
      // Non-fatal overflow: drop and count (see overflow policy).
      _droppedMessageCount++;
      return;
    }
    if (rc < 0) {
      throw Mt32EmuUnavailableException(
          'mt32emu_play_msg failed: ${_returnCodeName(rc)} ($rc)');
    }
  }

  @override
  void sendSysEx(Uint8List bytes) {
    _checkUsable();
    _ensureSysexBuffer(bytes.length);
    _sysexBuffer.asTypedList(bytes.length).setAll(0, bytes);
    final rc = _bindings._playSysex(_context, _sysexBuffer, bytes.length);
    if (rc == mt32emuRcQueueFull) {
      // Non-fatal overflow: drop and count (see overflow policy).
      _droppedMessageCount++;
      return;
    }
    if (rc < 0) {
      throw Mt32EmuUnavailableException(
          'mt32emu_play_sysex failed: ${_returnCodeName(rc)} ($rc)');
    }
  }

  /// Immediate SysEx via `mt32emu_play_sysex_now` (void in C):
  /// bypasses the event queue entirely, so it cannot overflow.
  @override
  void sendSysExNow(Uint8List bytes) {
    _checkUsable();
    _ensureSysexBuffer(bytes.length);
    _sysexBuffer.asTypedList(bytes.length).setAll(0, bytes);
    _bindings._playSysexNow(_context, _sysexBuffer, bytes.length);
  }

  /// Renders [frames] interleaved stereo frames at the native rate into
  /// [out] (must hold at least `frames * 2` samples).
  @override
  void renderInt16(Int16List out, int frames) {
    _checkUsable();
    if (out.length < frames * 2) {
      throw ArgumentError.value(out.length, 'out',
          'must hold at least frames*2 (${frames * 2}) samples');
    }
    _ensureRenderBuffer(frames);
    _bindings._renderBit16s(_context, _renderBuffer, frames);
    out.setRange(0, frames * 2, _renderBuffer.asTypedList(frames * 2));
  }

  void _ensureRenderBuffer(int frames) {
    if (frames <= _renderBufferFrames) return;
    if (_renderBuffer != nullptr) calloc.free(_renderBuffer);
    _renderBuffer = calloc<Int16>(frames * 2);
    _renderBufferFrames = frames;
  }

  void _ensureSysexBuffer(int bytes) {
    if (bytes <= _sysexBufferBytes) return;
    if (_sysexBuffer != nullptr) calloc.free(_sysexBuffer);
    _sysexBuffer = calloc<Uint8>(bytes);
    _sysexBufferBytes = bytes;
  }

  void _checkUsable() {
    if (_disposed) throw StateError('Mt32EmuSynth is disposed');
    if (!_synthOpen) throw StateError('Mt32EmuSynth is not open');
  }

  /// Closes the synth and frees the context and native buffers.
  /// Idempotent: a second call is a no-op.
  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_synthOpen) {
      _bindings._closeSynth(_context);
      _synthOpen = false;
    }
    if (_context != nullptr) {
      _bindings._freeContext(_context);
      _context = nullptr;
    }
    if (_renderBuffer != nullptr) {
      calloc.free(_renderBuffer);
      _renderBuffer = nullptr;
    }
    if (_sysexBuffer != nullptr) {
      calloc.free(_sysexBuffer);
      _sysexBuffer = nullptr;
    }
    for (var i = 0; i < _ownedRomData.length; i++) {
      calloc.free(_ownedRomData[i]);
    }
    _ownedRomData.clear();
    _ownedRomDataSizes.clear();
  }
}
