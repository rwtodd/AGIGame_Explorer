import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter_agigame/audio/agi_sound_player.dart';
import 'package:flutter_agigame/audio/midi/dart_mt32_session.dart';
import 'package:flutter_agigame/audio/midi/mt32_roms.dart';
import 'package:flutter_agigame/audio/midi/mt32_synth_session.dart';
import 'package:flutter_agigame/audio/midi/mt32emu_ffi.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_driver.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_pcm_source.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_driver.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_patch.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_pcm_source.dart';
import 'package:flutter_agigame/audio/sci_digital_sample_source.dart';
import 'package:flutter_agigame/audio/pcm_synthesizer.dart';
import 'package:flutter_agigame/sci/engine/sci_seg_manager.dart';
import 'package:flutter_agigame/sci/engine/sci_selectors.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';
import 'package:flutter_agigame/sci/engine/sci_sound.dart';
import 'package:flutter_agigame/sci/engine/sci_types.dart';
import 'package:flutter_agigame/sci/engine/sci_vm.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/sci/picture/sci_pic.dart';
import 'package:flutter_agigame/sci/picture/sci_pic_interpreter.dart';
import 'package:flutter_agigame/domain/save_slot_info.dart';
import 'package:flutter_agigame/domain/sierra_font.dart';
import 'package:flutter_agigame/sci/engine/sci_window_manager.dart';
import 'package:flutter_agigame/sci/engine/sci_menu_bar.dart';
import 'package:flutter_agigame/sci/cursor/sci_cursor_parser.dart';
import 'package:flutter_agigame/domain/sierra_cursor.dart';
import 'package:flutter_agigame/sci/font/sci_font_parser.dart';
import 'package:flutter_agigame/sci/view/sci_view.dart';
import 'package:flutter_agigame/sci/view/sci_view_parser.dart';
import 'package:flutter_agigame/sci/parser/sci_vocab.dart';
import 'package:flutter_agigame/sci/parser/sci_said_matcher.dart';
import 'package:flutter_agigame/ui/models/sci_window_overlay.dart';
import 'package:flutter_agigame/ui/widgets/agi_picture_canvas.dart';

typedef SciKernelFunc = SciReg Function(SciVM vm, int argc, List<SciReg> argv);

/// SCI0 event type bits (ScummVM `event.h`).
class SciEventType {
  static const int none = 0;
  static const int mousePress = 1;
  static const int mouseRelease = 1 << 1;
  static const int keyDown = 1 << 2;
  static const int keyUp = 1 << 3;
  static const int direction = 1 << 6;
  static const int said = 1 << 7;
}

class SciSignal {
  static const int stopUpdate = 0x0001;
  static const int viewHidden = 0x0008;
  static const int fixedPriority = 0x0010;
  static const int removeView = 0x0080;
  static const int frozen = 0x0100;
  static const int hitObstacle = 0x0400;
  static const int ignoreActor = 0x4000;
}

/// Represents an input event in the SCI engine event queue.
class SciInputEvent {
  int type;
  int message;
  int modifiers;
  int x;
  int y;

  SciInputEvent({
    required this.type,
    required this.message,
    this.modifiers = 0,
    this.x = 0,
    this.y = 0,
  });
}

/// Kernel function entry in dispatch table.
class SciKernelEntry {
  final int id;
  final String name;
  final SciKernelFunc function;

  /// True when [function] is the shared no-op stub: the op is dispatched
  /// but silently does nothing. Hit counts on these entries drive stub
  /// implementation priority per game.
  final bool isStub;

  const SciKernelEntry(this.id, this.name, this.function, {this.isStub = false});
}

/// Open-file state for the [FileIO] kernel: contents held in memory with
/// eager write-through (every write flushes to disk immediately) and the
/// current read/write position shared by both directions.
class _SciFileHandle {
  final String path;
  List<int> data;
  int position = 0;
  final bool writable;

  _SciFileHandle({required this.path, required List<int> initial, required this.writable})
      : data = List<int>.of(initial);

  void flush() {
    File(path).writeAsBytesSync(data, mode: FileMode.write);
  }
}

/// SCI0 Kernel Function Dispatcher.
class SciKernel {
  final Map<int, SciKernelEntry> _entries = {};
  final Map<String, SciKernelEntry> _entriesByName = {};

  /// Per-game kernel names from `VOCAB.999`, in kernel-number order.
  ///
  /// Kernel numbering is not fixed: it follows the order of names in the
  /// game's own `VOCAB.999`. Games without the FOpen/FPuts/FGets/FClose
  /// entries (e.g. quest-for-glory-2, kings-quest-1-sci) number every kernel
  /// at/above 0x29 four lower than games that have them (e.g. police-quest-2).
  /// When set, [call] resolves a script's kernel number through this table
  /// by name; a name the engine does not implement resolves to no entry
  /// (stub semantics) rather than to whatever unrelated kernel happens to
  /// sit at that number in the fixed table — misdispatching SCI01 kernels
  /// such as Palette or ShiftScreen into trig/graph kernels is worse than
  /// an honest stub. Null means "use the built-in fixed table" (unit tests,
  /// tooling).
  List<String>? kernelVocabNames;

  /// Loads kernel names from raw `VOCAB.999` bytes. Supports both Sierra
  /// encodings: the offset-table format (`u16 count+1`, `u16` offsets,
  /// `u16`-length-prefixed names, as in police-quest-2) and the sequential
  /// null-terminated format (as in quest-for-glory-2).
  void loadKernelVocabNames(Uint8List vocab999Bytes) {
    kernelVocabNames = parseKernelVocabNames(vocab999Bytes);
  }

  /// Parses `VOCAB.999` bytes into kernel names in kernel-number order.
  /// (Header is a raw count, not count-1 like `VOCAB.997`.)
  static List<String> parseKernelVocabNames(Uint8List bytes) {
    final names = <String>[];
    if (bytes.length < 2) return names;
    final bd = ByteData.sublistView(bytes);
    // VOCAB.999 stores the raw count (unlike VOCAB.997's count-1):
    // police-quest-2 has 112 names, header u16 112, offsets from u16[1].
    final count = bd.getUint16(0, Endian.little);
    // Offset-table probe: offsets must start right after the table and
    // be increasing, sizeable, and inside the resource.
    var offsetTable = false;
    if (count >= 1 && count <= 2000 && 2 + count * 2 <= bytes.length) {
      var prev = 2 + count * 2;
      offsetTable = true;
      for (var i = 0; i < count; i++) {
        final off = bd.getUint16(2 + i * 2, Endian.little);
        if (off < prev || off >= bytes.length - 1) {
          offsetTable = false;
          break;
        }
        prev = off;
      }
    }
    if (offsetTable) {
      for (var i = 0; i < count; i++) {
        final off = bd.getUint16(2 + i * 2, Endian.little);
        if (off + 2 > bytes.length) {
          names.add('');
          continue;
        }
        final len = bd.getUint16(off, Endian.little);
        if (off + 2 + len > bytes.length || len > 64) {
          names.add('');
          continue;
        }
        names.add(ascii.decode(bytes.sublist(off + 2, off + 2 + len)));
      }
      return names;
    }
    // Sequential: null-terminated ASCII names, one per kernel.
    var start = 0;
    for (var i = 0; i <= bytes.length; i++) {
      if (i == bytes.length || bytes[i] == 0) {
        if (i > start) {
          final end = i;
          var ok = end - start <= 64;
          for (var j = start; j < end && ok; j++) {
            if (bytes[j] < 33 || bytes[j] > 126) ok = false;
          }
          if (ok) names.add(ascii.decode(bytes.sublist(start, end)));
        }
        start = i + 1;
      }
    }
    // A sequential vocab with no plausible names makes no assertion.
    if (names.isEmpty || names.first != 'Load') return <String>[];
    return names;
  }

  /// Resolves a script's kernel number to its implementation entry.
  ///
  /// With a per-game vocab loaded, resolution is by name only: an
  /// unimplemented name returns null (stub) instead of falling back to
  /// the numeric fixed-table entry, which in a shifted vocabulary is
  /// an unrelated kernel. The numeric table is used only when no
  /// vocab is loaded or the number is beyond it.
  SciKernelEntry? resolveEntry(int kernelNr) {
    final names = kernelVocabNames;
    if (names != null && kernelNr >= 0 && kernelNr < names.length) {
      return _entriesByName[names[kernelNr]];
    }
    return _entries[kernelNr];
  }

  final Random _random = Random();

  SciSelectors? _selectors;
  SciSelectors get selectors => _selectors ??= SciSelectors();
  set selectors(SciSelectors s) => _selectors = s;

  SciVolumeManager? volumeManager;
  final Map<int, SciView> _viewCache = {};
  final Map<String, ui.Image> _celImages = {};

  SciPic? currentPic;
  final Uint8List priorityBands = Uint8List(200);
  int priorityBandCount = 14;
  int priorityTop = 42;
  int priorityBottom = 190;

  final List<SciInputEvent> eventQueue = [];
  int mouseX = 0;
  int mouseY = 0;

  List<PlayfieldActorSprite> currentSprites = [];
  int gameIsRestarting = 0;
  VoidCallback? onRestartGameRequested;
  VoidCallback? onSaveGameRequested;
  VoidCallback? onRestoreGameRequested;
  bool Function(int slot, String description)? onSaveGameSync;
  bool Function(int slot)? onRestoreGameSync;
  bool Function(int slot)? onCheckSaveGameSync;
  List<SaveSlotInfo> Function()? onListSlotsSync;

  // --- External Callbacks for UI & Graphics Engine (Stage 10 Hooks) ---
  void Function(int picNum, int showStyle)? onDrawPic;
  void Function(SciReg castList)? onAnimate;
  void Function(List<PlayfieldActorSprite> sprites)? onSpritesUpdated;
  void Function()? onShow;
  void Function(int windowId, int top, int left, int bottom, int right)? onNewWindow;
  void Function(int windowId)? onDisposeWindow;
  void Function(int kernelId, String name, int argc, List<SciReg> argv, SciReg result)?
      onKernelExecuted;

  int currentPort = 0;
  int picNotValid = 0;

  /// Picture-port drawing origin (`GfxPort.top` / `left`).
  ///
  /// SCI0 gameplay starts at (0, 10) under the menu bar. Actor `x,y` and pic
  /// vectors are port-local; the compositor is screen space, so DrawPic,
  /// Animate, OnControl, and AddToPic all apply this origin. Cutscenes call
  /// `SetPort` with 6 args to set [picPortTop] to 0 for a full 320×200 port.
  int picPortTop = 10;
  int picPortLeft = 0;

  /// When true, pictures are interpreted with undithered (blended 40-color)
  /// slices and exposed as undithered ([SciPic.isUndithered]). Wired to the
  /// `sciEnableDithering` display setting (inverted) by [SciGameEngine] via
  /// `setUnditheredPictures`.
  bool unditheredPictures = false;

  /// Ticks requested by the most recent `Wait`. 0 means the game is running
  /// unthrottled (speed test / `setSpeed: 0`) and the engine may pump extra
  /// `doit` cycles in one host tick, capped at AT throughput (~60 Hz).
  int lastWaitTicks = 0;

  /// Set when `Wait(n>0)` has not yet seen [n] PIT ticks; the host must not
  /// extra-pump until the next clock step.
  bool waitingForPit = false;

  /// True when a key or mouse-down is waiting. Dialog.doit / Wait must not
  /// sleep the host — GetInput should see the character in this pump.
  bool get hasPendingInput => eventQueue.any(
        (e) =>
            e.type == SciEventType.keyDown ||
            e.type == SciEventType.mousePress ||
            e.type == SciEventType.direction,
      );

  int _masterVolume = 15;
  bool _soundMuted = false;
  final Map<SciReg, SciSoundSlot> _soundSlots = {};
  Map<SciReg, SciSoundSlot> get soundSlots => _soundSlots;
  AgiSoundPlayer? soundPlayer;
  PcmPlaybackMode soundMode = PcmPlaybackMode.tandy3VoiceNoise;
  SynthesizerConfig synthesizerConfig = const SynthesizerConfig();
  SciReg? _activePlayingObj;

  // --- SCI music device (Stage 6b) ---
  //
  // Bare default stays legacyPsg (safe for tests/embedding); GameScreen
  // applies the user-settings device (soundBlaster by default) at startup
  // via SciGameEngine.setSciMusicDevice. Device switching is next-sound only:
  // assigning this field never swaps a playing source, it takes effect
  // on the next slot-audio start (see [_startSlotAudio]).
  SciMusicDevice sciMusicDevice = SciMusicDevice.legacyPsg;

  /// The currently playing AdLib PCM source, or null when legacy (or no
  /// sound) is active. Exposed for tests and the debug UI.
  SciAdLibPcmSource? _activeAdLibSource;
  SciAdLibPcmSource? get activeAdLibSource => _activeAdLibSource;

  /// The currently playing digital-sample PCM source (Stage 8), or
  /// null when no sample is active. Exposed for tests and the debug
  /// UI; only one of this and [_activeAdLibSource] is non-null at a
  /// time (a sample replaces, never mixes with, the FM rendition).
  SciDigitalSamplePcmSource? _activeSampleSource;
  SciDigitalSamplePcmSource? get activeSampleSource => _activeSampleSource;

  /// Whether the selected device renders FM (AdLib or Sound Blaster).
  bool get _fmDevice =>
      sciMusicDevice == SciMusicDevice.adLibOpl2 ||
      sciMusicDevice == SciMusicDevice.soundBlaster;

  /// Cached AdLib bank load, keyed by [volumeManager] identity: reloaded
  /// lazily on the first AdLib play and whenever the volume-manager
  /// instance changes (e.g. a new game). Never loaded for legacy playback.
  SciAdlibLoadResult? _adLibBankCache;
  SciVolumeManager? _adLibBankCacheFor;

  /// Provenance of the cached bank load (null before the first AdLib
  /// play attempt). `unavailable` means the last attempt found no bank.
  SciAdlibBankProvenance? get adLibBankProvenance => _adLibBankCache?.provenance;

  /// Reason the last AdLib attempt fell back to legacy (bank unavailable
  /// or the parsed sound has no lossless track), or null when AdLib
  /// started (or was never attempted). Cleared on a successful AdLib
  /// start; otherwise sticky for the debug UI.
  String? _adLibFallbackReason;
  String? get adLibFallbackReason => _adLibFallbackReason;

  /// Reason MT-32 selection fell back to legacy, or null when never
  /// attempted / not selected. Never overwritten by AdLib-path
  /// activity; shown by the inspector when the selected device is
  /// [SciMusicDevice.mt32].
  String? _mt32FallbackReason;
  String? get mt32FallbackReason => _mt32FallbackReason;

  /// User-supplied MT-32 ROM directory (settings value; empty =
  /// not configured). Applied by [SciGameEngine.setMt32RomDirectory],
  /// mirroring [sciMusicDevice]. Changing it invalidates the cached
  /// ROM discovery so the next synth attempt re-scans.
  String _mt32RomDirectory = '';
  String get mt32RomDirectory => _mt32RomDirectory;
  set mt32RomDirectory(String dir) {
    if (_mt32RomDirectory == dir) return;
    _mt32RomDirectory = dir;
    _mt32Roms = null;
    _mt32RomsReason = null;
  }

  /// MT-32 emulation backend (settings value): the pure-Dart
  /// mt32emu_dart port by default (Phase 5), or the FFI libmt32emu
  /// session kept selectable during the soak for A/B comparison.
  /// Changing it disposes any live session so the next sound start
  /// opens the other backend.
  SciMt32Backend _mt32Backend = SciMt32Backend.dart;
  SciMt32Backend get mt32Backend => _mt32Backend;
  set mt32Backend(SciMt32Backend backend) {
    if (_mt32Backend == backend) return;
    _mt32Backend = backend;
    // Stop any source rendering through the old session before it
    // is disposed (its dispose only sends all-notes-off).
    _clearActiveAdLibSource();
    disposeMt32();
  }

  /// The currently playing MT-32 PCM source, or null when another
  /// device is active. Exposed for tests and the debug UI. Only one
  /// of this, [_activeAdLibSource], and [_activeSampleSource] is
  /// non-null at a time.
  SciMt32PcmSource? _activeMt32Source;
  SciMt32PcmSource? get activeMt32Source => _activeMt32Source;

  /// Whether the shared Munt synth session is open. True from the
  /// first successful [_ensureMt32Session] until [disposeMt32].
  bool get mt32SynthOpen => _mt32Synth != null;

  /// The shared session driver, or null when no session exists.
  /// Exposed for tests (identity across sound starts).
  SciMt32Driver? get mt32Driver => _mt32Driver;

  /// Cached MT-32 patch load, keyed by [volumeManager] identity like
  /// the bank cache. Holds the last result; a null patch with a
  /// non-null reason means the load failed and will not retry on the
  /// same volume.
  ({SciMt32Patch? patch, String? reason})? _mt32PatchCache;
  SciVolumeManager? _mt32PatchCacheFor;

  /// The loaded MT-32 patch, or null when no patch has been loaded
  /// (or the last load failed). For the inspector; see
  /// [_ensureMt32Patch].
  SciMt32Patch? get mt32LoadedPatch => _mt32PatchCache?.patch;

  /// Last ROM-discovery result (null when no valid pair was found;
  /// [_mt32RomsReason] then holds the cause).
  Mt32RomSet? _mt32Roms;
  String? _mt32RomsReason;

  /// The Munt synth session. Owned by the kernel together with
  /// [_mt32Driver] (one session = synth + driver + patch dump);
  /// created once per (volumeManager, patch) and reused across
  /// sounds/loops/seeks within a game, disposed via [disposeMt32].
  Mt32SynthSession? _mt32Synth;

  /// The kernel-owned MT-32 driver for the current session. The
  /// patch dump ([SciMt32Driver.open]) runs EXACTLY ONCE, when the
  /// session is created — never per source, reset, or stop (the
  /// MT32EMU_RC_QUEUE_FULL crash fix).
  SciMt32Driver? _mt32Driver;

  /// The volumeManager + patch the current session is keyed to.
  /// A different volumeManager (or a different patch object for the
  /// same volume, which cannot happen today but is checked for
  /// safety) invalidates the session.
  SciVolumeManager? _mt32SessionVolume;
  SciMt32Patch? _mt32SessionPatch;

  /// True while player-level volume carries the user's own gain while an
  /// AdLib source is active (see [_startSlotAudio] volume resolution).
  bool _adLibAppliedUserVolume = false;

  /// Session debug overrides (Stage 7 inspector only). Stored here so
  /// every newly started AdLib source inherits them; never persisted
  /// and never cleared by [reset] (same VM/session lifetime).
  SciAdLibDebugOverrides _sciAdLibDebugOverrides =
      const SciAdLibDebugOverrides.empty();

  /// Current session debug overrides.
  SciAdLibDebugOverrides get sciAdLibDebugOverrides => _sciAdLibDebugOverrides;

  /// Stores debug overrides and applies them to the active AdLib source
  /// immediately (audible on the next render advance).
  void setSciAdLibDebugOverrides(SciAdLibDebugOverrides overrides) {
    _sciAdLibDebugOverrides = overrides;
    _activeAdLibSource?.applyDebugOverrides(overrides);
  }

  /// Public wrapper around [_ensureAdLibBank] for the inspector/patch
  /// audition (loads and caches the bank on first call).
  SciAdlibLoadResult ensureAdLibBankLoaded() => _ensureAdLibBank();

  SciAdlibLoadResult _ensureAdLibBank() {
    final vol = volumeManager;
    if (vol == null) {
      return const SciAdlibLoadResult(
        bank: null,
        provenance: SciAdlibBankProvenance.unavailable,
        reason: 'No SCI volume manager attached to the kernel',
      );
    }
    if (_adLibBankCache != null && identical(_adLibBankCacheFor, vol)) {
      return _adLibBankCache!;
    }
    final result = sciLoadAdlibBank(vol);
    _adLibBankCache = result;
    _adLibBankCacheFor = vol;
    return result;
  }

  /// Disposes and clears the active AdLib, sample, and MT-32 sources
  /// (volume handling: see [_restoreLegacyPlayerVolume]). The MT-32
  /// source's dispose only sends all-notes-off; the shared synth is
  /// NOT disposed here (see [disposeMt32]).
  void _clearActiveAdLibSource() {
    _activeAdLibSource?.dispose();
    _activeAdLibSource = null;
    _activeSampleSource?.dispose();
    _activeSampleSource = null;
    _activeMt32Source?.dispose();
    _activeMt32Source = null;
    _restoreLegacyPlayerVolume();
  }

  /// Loads (once per [volumeManager]) the MT-32 patch.
  ///
  /// Sources, in order: patch resource 1 (classified structurally;
  /// GM and unknown shapes fail with their own reasons), else a
  /// loose MT32.DRV in the game directory (case-insensitive scan,
  /// parsed by size), else the "no patch" reason. Parse
  /// [FormatException]s become reasons, never propagate.
  ///
  /// The KQ4/LSL2 LCD swap heuristic: when the game-directory
  /// basename contains 'kings-quest-4' or 'lsl-2', or the volume is
  /// early SCI0, the first two LCD texts are read swapped. This is
  /// cosmetic only and mirrors the reference behavior.
  SciMt32Patch? _ensureMt32Patch() {
    final vol = volumeManager;
    if (vol == null) {
      _mt32FallbackReason = 'No SCI volume manager attached to the kernel';
      return null;
    }
    final cached = _mt32PatchCache;
    if (cached != null && identical(_mt32PatchCacheFor, vol)) {
      if (cached.patch == null && cached.reason != null) {
        _mt32FallbackReason = cached.reason;
      } else if (cached.patch != null) {
        _mt32FallbackReason = null;
      }
      return cached.patch;
    }
    final record = _loadMt32Patch(vol);
    _mt32PatchCache = record;
    _mt32PatchCacheFor = vol;
    _mt32FallbackReason = record.patch != null ? null : record.reason;
    return record.patch;
  }

  ({SciMt32Patch? patch, String? reason}) _loadMt32Patch(SciVolumeManager vol) {
    final entry = vol.resourceMap.find(SciResourceType.patch, 1);
    if (entry != null) {
      final Uint8List bytes;
      try {
        bytes = vol.getResource(SciResourceType.patch, 1);
      } catch (e) {
        return (patch: null, reason: 'patch.001 could not be read: $e');
      }
      final kind = SciMt32Patch.classify(bytes);
      if (kind == SciMt32PatchKind.gm) {
        return (
          patch: null,
          reason: 'patch.001 is an MT-32-to-GM patch (unsupported)'
        );
      }
      if (kind == SciMt32PatchKind.unknown) {
        return (
          patch: null,
          reason: 'patch.001 has unrecognized MT-32 format'
        );
      }
      final base = vol.gameDirectory.split('/').last.toLowerCase();
      final swapped = base.contains('kings-quest-4') ||
          base.contains('lsl-2') ||
          vol.isEarlySci0;
      try {
        return (
          patch: SciMt32Patch.parse(bytes, lcdTextsSwapped: swapped),
          reason: null
        );
      } on FormatException catch (e) {
        return (patch: null, reason: 'patch.001 could not be parsed: ${e.message}');
      }
    }
    // No patch.001 resource: try a loose MT32.DRV in the game
    // directory (case-insensitive scan).
    final drv = _findMt32Drv(vol.gameDirectory);
    if (drv != null) {
      try {
        final bytes = drv.readAsBytesSync();
        return (patch: SciMt32Patch.parseDriverData(bytes), reason: null);
      } on FormatException catch (e) {
        return (patch: null, reason: 'MT32.DRV could not be parsed: ${e.message}');
      } catch (e) {
        return (patch: null, reason: 'MT32.DRV could not be read: $e');
      }
    }
    return (
      patch: null,
      reason: 'No MT-32 patch (patch.001 / MT32.DRV) in game data'
    );
  }

  /// Loose MT32.DRV lookup: case-insensitive scan of [gameDirectory].
  File? _findMt32Drv(String gameDirectory) {
    if (gameDirectory.isEmpty) return null;
    final dir = Directory(gameDirectory);
    if (!dir.existsSync()) return null;
    try {
      for (final entity in dir.listSync()) {
        if (entity is! File) continue;
        if (entity.path.split('/').last.toLowerCase() == 'mt32.drv') {
          return entity;
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// Returns the shared MT-32 session {synth, driver, patch},
  /// creating it on first use (and only then).
  ///
  /// A session is keyed to the [volumeManager] identity AND the
  /// loaded patch: if either differs from the live session, the old
  /// session is disposed whole (synth dispose frees the Munt
  /// context; the event queue dies with it) and a fresh one is
  /// built lazily. The patch dump ([SciMt32Driver.open], via
  /// `sendSysExNow` so it bypasses the queue) runs EXACTLY ONCE,
  /// inside the fresh driver construction below — within one game,
  /// sounds, loops, seeks, stops, and resets never re-dump.
  ///
  /// Any failure (library, ROMs, open) stores its reason in
  /// [mt32FallbackReason] and returns null. ROM discovery is cached
  /// from the first attempt.
  ({Mt32SynthSession synth, SciMt32Driver driver, SciMt32Patch patch})?
      _ensureMt32Session(SciMt32Patch patch) {
    final vol = volumeManager;
    final existingSynth = _mt32Synth;
    final existingDriver = _mt32Driver;
    if (existingSynth != null &&
        existingDriver != null &&
        identical(_mt32SessionVolume, vol) &&
        identical(_mt32SessionPatch, patch)) {
      _mt32FallbackReason = null;
      return (synth: existingSynth, driver: existingDriver, patch: patch);
    }
    // Session invalidated: dispose the old one whole and build anew.
    if (existingSynth != null) {
      disposeMt32();
    } else {
      _mt32Driver = null;
      _mt32SessionVolume = null;
      _mt32SessionPatch = null;
    }
    Mt32RomSet? roms = _mt32Roms;
    if (roms == null && _mt32RomsReason == null) {
      roms = findMt32Roms(
        configuredDir: mt32RomDirectory,
        gameDirectory: vol?.gameDirectory,
      );
      _mt32Roms = roms;
      if (roms == null) {
        _mt32RomsReason =
            'MT-32 ROMs not found — set the ROM directory in AV settings';
      }
    }
    if (roms == null) {
      _mt32FallbackReason = _mt32RomsReason;
      return null;
    }
    try {
      final Mt32SynthSession synth = switch (_mt32Backend) {
        SciMt32Backend.dart => DartMt32Session.open(
            controlRomPath: roms.controlPath,
            pcmRomPath: roms.pcmPath,
          ),
        SciMt32Backend.ffi => Mt32EmuSynth.open(
            bindings: Mt32EmuLibrary.load(),
            controlRomPath: roms.controlPath,
            pcmRomPath: roms.pcmPath,
          ),
      };
      // The one and only patch dump for this session.
      final driver = SciMt32Driver(patch: patch, sink: synth)..open();
      _mt32Synth = synth;
      _mt32Driver = driver;
      _mt32SessionVolume = vol;
      _mt32SessionPatch = patch;
      _mt32FallbackReason = null;
      return (synth: synth, driver: driver, patch: patch);
    } catch (e) {
      _mt32FallbackReason = e.toString();
      return null;
    }
  }

  /// Disposes the shared Munt synth session (synth + driver + keys)
  /// and clears the ROM discovery state. Called from kernel
  /// teardown. Idempotent; safe when no synth was ever opened.
  void disposeMt32() {
    _mt32Synth?.dispose();
    _mt32Synth = null;
    _mt32Driver = null;
    _mt32SessionVolume = null;
    _mt32SessionPatch = null;
    _mt32Roms = null;
    _mt32RomsReason = null;
  }

  /// Restores player-level volume to the legacy invariant (SCI master
  /// volume component), after AdLib or sample playback redirected it
  /// to the user's own gain. No-op when neither redirected it.
  void _restoreLegacyPlayerVolume() {
    if (!_adLibAppliedUserVolume) return;
    _adLibAppliedUserVolume = false;
    if (soundPlayer != null) {
      soundPlayer!.setVolume(_masterVolume / 15.0);
    }
  }

  // --- Parser, Vocabulary & Status (Stage 11) ---
  SciVocab? vocab;
  SciReg? parserEvent;
  bool parserIsValid = false;
  Uint8List? vocab900;
  final List<SciVocabWord> lastParsedWords = [];
  String lastParsedRaw = '';
  String? lastUnknownWord;
  String? currentStatusLine;
  final List<SciSaidSpec> activeCycleSaidSpecs = [];
  void Function(String text)? onDrawStatus;
  int getEventCallCount = 0;

  // --- Windows, Controls & Typography (Stage 12) ---
  final SciWindowManager windowManager = SciWindowManager();
  final SciMenuBar menuBar = SciMenuBar();
  final Map<int, SierraFont> _fontCache = {};
  void Function()? onWindowsChanged;

  SierraCursor? currentCursor;
  bool cursorVisible = false;
  final Map<int, SierraCursor> _cursorCache = {};

  SciKernel() {
    initPriorityBands();
    _registerAll();
  }

  /// Retrieves or loads a SierraFont resource by its [fontId].
  SierraFont? getFont(int fontId) {
    if (_fontCache.containsKey(fontId)) {
      return _fontCache[fontId];
    }
    if (volumeManager != null) {
      try {
        final bytes = volumeManager!.getResource(SciResourceType.font, fontId);
        final font = SciFontParser.parse(bytes, fontNumber: fontId);
        _fontCache[fontId] = font;
        return font;
      } catch (_) {}
    }
    return null;
  }

  /// Resets active picture, sprites, events, ports, and sound slots.
  ///
  /// Clears the active sources but keeps the MT-32 synth session and
  /// the per-volume patch/ROM caches (same lifetime as the AdLib
  /// bank cache); the synth is patch-independent so it is reused
  /// across sounds and games.
  void reset() {
    currentPic = null;
    currentSprites.clear();
    eventQueue.clear();
    mouseX = 0;
    mouseY = 0;
    currentPort = 0;
    picNotValid = 0;
    picPortTop = 10;
    picPortLeft = 0;
    lastWaitTicks = 0;
    waitingForPit = false;
    _sciTicks = 0;
    lastWaitTime = 0;
    getTimeStreak = 0;
    _playTimeStopwatch
      ..reset()
      ..start();
    gameIsRestarting = 0;
    _soundSlots.clear();
    _activePlayingObj = null;
    _clearActiveAdLibSource();
    soundPlayer?.stop();
    recentCallLogs.clear();
    initPriorityBands();
    parserEvent = null;
    parserIsValid = false;
    lastParsedWords.clear();
    lastParsedRaw = '';
    lastUnknownWord = null;
    currentStatusLine = null;
    activeCycleSaidSpecs.clear();
    getEventCallCount = 0;
    windowManager.reset();
    menuBar.reset();
    _fontCache.clear();
    currentCursor = null;
    cursorVisible = false;
    _cursorCache.clear();
    suspendCallk = false;
    pruneCelCache(clearAll: true);
    // FileIO: writes flush eagerly so dropping handles loses nothing;
    // flush once more defensively, then reset enumeration.
    for (final state in _fileHandles.values) {
      if (state.writable) {
        try {
          state.flush();
        } catch (_) {}
      }
    }
    _fileHandles.clear();
    _nextFileHandle = 1;
    _findResults = [];
    _findIndex = 0;
    _findBuffer = null;
    onWindowsChanged?.call();
  }

  void _register(int id, String name, SciKernelFunc func) {
    // Method tear-offs of the same method on the same receiver compare
    // equal, so every `_kStub` registration is flagged without touching
    // the ~30 stub call sites.
    final entry = SciKernelEntry(id, name, func, isStub: func == _kStub);
    _entries[id] = entry;
    _entriesByName[name] = entry;
  }

  void registerKernel(int id, String name, SciKernelFunc func) {
    _register(id, name, func);
  }

  /// Registers a name-only alias resolved through per-game VOCAB.999
  /// names. The alias does not occupy a numeric slot in the fixed table;
  /// [id] records the canonical fixed-table slot for diagnostics only.
  void _registerAlias(int id, String name, SciKernelFunc func) {
    _entriesByName[name] = SciKernelEntry(id, name, func);
  }

  bool captureDebugLogs = false;
  bool verboseLogging = false;
  final ListQueue<String> recentCallLogs = ListQueue<String>();
  static const int _logCap = 200;

  /// Always recorded even when the inspector is closed. GetTime/Wait/Animate
  /// are omitted — they fire every cycle and drown the room-change signal.
  static const Set<int> _alwaysTraceKernelIds = {
    0x08, // DrawPic
    0x13, // NewWindow
    0x16, // DisposeWindow
    0x1B, // Display
    0x24, // Parse
    0x2F, // RestartGame
    0x30, // GameIsRestarting (queries / non-zero only)
  };

  /// Name of the kernel a script's [id] refers to under the active
  /// per-game `VOCAB.999` table (or the built-in fixed table).
  String getKernelName(int id) {
    final names = kernelVocabNames;
    if (names != null && id >= 0 && id < names.length) return names[id];
    return _entries[id]?.name ?? 'k_0x${id.toRadixString(16)}';
  }

  /// True when [id] is an unimplemented op: a registered `_kStub` or a
  /// completely unknown id. Unknown ids count as stubs for triage.
  bool isStubKernel(int id) => resolveEntry(id)?.isStub ?? true;

  /// Per-op invocation counts for unimplemented kernel ops (stubs and
  /// unknown ids), keyed by kernel id. Populated on every [call]; read it
  /// from the debug inspector to prioritize stub implementations per game.
  final Map<int, int> stubHitCounts = {};
  int _stubHitTotal = 0;
  bool _stubStatsDirty = false;
  List<({int id, String name, int hits})> _cachedTopStubHits = const [];

  /// Total unimplemented-op invocations since the last [clearStubStats].
  int get stubHitTotal {
    if (_stubHitTotal == 0 && stubHitCounts.isNotEmpty) {
      _stubHitTotal = stubHitCounts.values.fold(0, (a, b) => a + b);
    }
    return _stubHitTotal;
  }

  /// Top unimplemented ops by hit count, hottest first.
  List<({int id, String name, int hits})> topStubHits([int limit = 10]) {
    if (_stubStatsDirty || (_cachedTopStubHits.isEmpty && stubHitCounts.isNotEmpty)) {
      _cachedTopStubHits = stubHitCounts.entries
          .map((e) => (id: e.key, name: getKernelName(e.key), hits: e.value))
          .toList()
        ..sort((a, b) => b.hits.compareTo(a.hits));
      _stubStatsDirty = false;
    }
    return _cachedTopStubHits.length <= limit
        ? _cachedTopStubHits
        : _cachedTopStubHits.sublist(0, limit);
  }

  /// Resets stub-hit statistics, e.g. when starting a new game session.
  void clearStubStats() {
    stubHitCounts.clear();
    _stubHitTotal = 0;
    _cachedTopStubHits = const [];
    _stubStatsDirty = false;
  }

  /// When true after a kernel call, the VM rewinds `callk` and yields so a
  /// modal kernel (MenuSelect) can resume on the next tick.
  bool suspendCallk = false;

  /// Always-on one-line diagnostic for menu interactions (ESC, strip and
  /// dropdown clicks). Menu input is rare, so this never touches hot paths;
  /// lines are visible in the debug inspector's Kernel Logs tab.
  void noteMenuEvent(String line) {
    if (recentCallLogs.length >= _logCap) {
      recentCallLogs.removeFirst();
    }
    recentCallLogs.addLast(line);
  }

  SciReg call(SciVM vm, int kernelId, int argc, List<SciReg> argv) {
    suspendCallk = false;
    final entry = resolveEntry(kernelId);
    if (entry?.name != 'GetTime') getTimeStreak = 0;
    SciReg result;
    if (entry != null) {
      // One map update per *unimplemented* call only; implemented ops pay
      // for a single boolean check on the hot path.
      if (entry.isStub) {
        stubHitCounts.update(kernelId, (c) => c + 1, ifAbsent: () => 1);
        _stubHitTotal++;
        _stubStatsDirty = true;
      }
      result = entry.function(vm, argc, argv);
    } else {
      stubHitCounts.update(kernelId, (c) => c + 1, ifAbsent: () => 1);
      _stubHitTotal++;
      _stubStatsDirty = true;
      if (verboseLogging) {
        debugPrint(
          '[SciKernel] Unimplemented kernel 0x${kernelId.toRadixString(16)} '
          '(${getKernelName(kernelId)}) argc=$argc',
        );
      }
      result = const SciReg.fromInt(0);
    }

    final name = entry?.name ?? 'unknown';
    final isStub = entry == null || entry.isStub;
    final traceAlways = isStub ||
        (_alwaysTraceKernelIds.contains(kernelId) &&
            !(kernelId == 0x30 && result.toUint16() == 0));
    if (captureDebugLogs || traceAlways) {
      final stubSuffix = isStub ? ' [STUB]' : '';
      final logLine =
          '0x${kernelId.toRadixString(16).padLeft(2, "0")} ($name)$stubSuffix '
          'args=[${argv.take(argc).map((a) => a.toString()).join(", ")}] -> ${result.toString()}';
      if (recentCallLogs.length >= _logCap) {
        recentCallLogs.removeFirst();
      }
      recentCallLogs.addLast(logLine);
    }

    onKernelExecuted?.call(kernelId, entry?.name ?? 'unknown', argc, argv, result);
    return result;
  }

  /// Number of GPU cel textures currently held in [_celImages].
  int get cachedCelImageCount => _celImages.length;

  /// Evicts and disposes cached cel textures.
  ///
  /// If [clearAll] is true, all textures are disposed and cleared immediately.
  /// Otherwise, textures not currently referenced by [currentSprites] are disposed
  /// if [_celImages.length] exceeds [maxCapacity].
  void pruneCelCache({bool clearAll = false, int maxCapacity = 0}) {
    if (clearAll) {
      for (final img in _celImages.values) {
        try {
          if (!img.debugDisposed) {
            img.dispose();
          }
        } catch (_) {}
      }
      _celImages.clear();
      return;
    }

    if (_celImages.length <= maxCapacity && maxCapacity > 0) {
      return;
    }

    final activeKeys = <String>{};
    for (final s in currentSprites) {
      activeKeys.add('${s.viewNumber}_${s.loopNumber}_${s.celNumber}');
    }

    final keysToRemove = <String>[];
    for (final key in _celImages.keys) {
      if (!activeKeys.contains(key)) {
        keysToRemove.add(key);
      }
    }

    for (final key in keysToRemove) {
      final img = _celImages.remove(key);
      if (img != null) {
        try {
          if (!img.debugDisposed) {
            img.dispose();
          }
        } catch (_) {}
      }
    }
  }

  void dispose() {
    _clearActiveAdLibSource();
    disposeMt32();
    pruneCelCache(clearAll: true);
    _viewCache.clear();
  }

  void initPriorityBands({
    List<int>? customBands,
    int bandCount = 14,
    int top = 42,
    int bottom = 190,
  }) {
    if (customBands != null && customBands.length >= 14) {
      int i = 0;
      for (int inx = 0; inx < 14; inx++) {
        final pri = customBands[inx];
        while (i < pri && i < 200) {
          priorityBands[i++] = inx;
        }
      }
      while (i < 200) {
        priorityBands[i++] = 14;
      }
    } else {
      priorityBandCount = bandCount;
      priorityTop = top;
      priorityBottom = bottom;
      final bandSize = ((bottom - top) * 2000) ~/ bandCount;
      for (int y = 0; y < top && y < 200; y++) {
        priorityBands[y] = 0;
      }
      for (int y = top; y < bottom && y < 200; y++) {
        priorityBands[y] = 1 + (((y - top) * 2000) ~/ bandSize);
      }
      for (int y = bottom; y < 200; y++) {
        priorityBands[y] = bandCount;
      }
    }
  }

  int coordinateToPriority(int y) {
    if (y < 0) return priorityBands[0];
    if (y >= 200) return priorityBands[199];
    return priorityBands[y];
  }

  SciView? getView(int viewId) {
    if (_viewCache.containsKey(viewId)) return _viewCache[viewId];
    if (volumeManager != null) {
      try {
        final bytes = volumeManager!.getResource(SciResourceType.view, viewId);
        final v = SciViewParser.parse(bytes, viewNumber: viewId);
        _viewCache[viewId] = v;
        return v;
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  void registerView(int viewId, SciView view) {
    _viewCache[viewId] = view;
  }

  ui.Image? getCelImage(int viewId, int loopNo, int celNo) {
    final key = '${viewId}_${loopNo}_$celNo';
    final img = _celImages[key];
    if (img != null) {
      if (img.debugDisposed) {
        _celImages.remove(key);
        return null;
      }
      return img;
    }
    return null;
  }

  void cacheCelImage(int viewId, int loopNo, int celNo, ui.Image img) {
    final key = '${viewId}_${loopNo}_$celNo';
    final old = _celImages[key];
    if (old != null && old != img) {
      try {
        if (!old.debugDisposed) {
          old.dispose();
        }
      } catch (_) {}
    }
    _celImages[key] = img;
    if (_celImages.length >= 128) {
      pruneCelCache(maxCapacity: 64);
    }
  }

  int onControl(int screenMask, int left, int top, int right, int bottom) {
    if (currentPic == null) return 0;
    final pic = currentPic!;
    if (left >= right || top >= bottom) return 0;
    // Actor rects are port-local; the pic buffers are already in screen space.
    final l = (left + picPortLeft).clamp(0, 320);
    final r = (right + picPortLeft).clamp(0, 320);
    final t = (top + picPortTop).clamp(0, 200);
    final b = (bottom + picPortTop).clamp(0, 200);
    int result = 0;
    final isPri = (screenMask & 2) != 0;
    final buf = isPri ? pic.priorityPixels : pic.controlPixels;
    for (int y = t; y < b; y++) {
      final row = y * 320;
      for (int x = l; x < r; x++) {
        result |= 1 << buf[row + x];
      }
    }
    return result;
  }

  void postEvent(SciInputEvent ev) {
    eventQueue.add(ev);
  }

  void postDirectionEvent(int dir) {
    postEvent(SciInputEvent(type: SciEventType.direction, message: dir));
  }

  void postKeyEvent(int character, {int modifiers = 0}) {
    postEvent(SciInputEvent(type: SciEventType.keyDown, message: character, modifiers: modifiers));
  }

  void postMouseEvent(int type, int x, int y) {
    mouseX = x;
    mouseY = y;
    postEvent(SciInputEvent(type: type, message: 0, x: x, y: y));
  }

  void _registerAll() {
    // 0x00..0x07: Lifecycle & Objects
    _register(0x00, 'Load', _kLoad);
    _register(0x01, 'UnLoad', _kUnload);
    _register(0x02, 'ScriptID', _kScriptID);
    _register(0x03, 'DisposeScript', _kDisposeScript);
    _register(0x04, 'Clone', _kClone);
    _register(0x05, 'DisposeClone', _kDisposeClone);
    _register(0x06, 'IsObject', _kIsObject);
    _register(0x07, 'RespondsTo', _kRespondsTo);

    // 0x08..0x12: Graphics & Views
    _register(0x08, 'DrawPic', _kDrawPic);
    _register(0x09, 'Show', _kShow);
    _register(0x0A, 'PicNotValid', _kPicNotValid);
    _register(0x0B, 'Animate', _kAnimate);
    _register(0x0C, 'SetNowSeen', _kSetNowSeen);
    _register(0x0D, 'NumLoops', _kNumLoops);
    _register(0x0E, 'NumCels', _kNumCels);
    _register(0x0F, 'CelWide', _kCelWide);
    _register(0x10, 'CelHigh', _kCelHigh);
    _register(0x11, 'DrawCel', _kDrawCel);
    _register(0x12, 'AddToPic', _kAddToPic);

    // 0x13..0x16: Windows & Ports
    _register(0x13, 'NewWindow', _kNewWindow);
    _register(0x14, 'GetPort', _kGetPort);
    _register(0x15, 'SetPort', _kSetPort);
    _register(0x16, 'DisposeWindow', _kDisposeWindow);

    // 0x17..0x1B: Controls & Display
    _register(0x17, 'DrawControl', _kDrawControl);
    _register(0x18, 'HiliteControl', _kHiliteControl);
    _register(0x19, 'EditControl', _kEditControl);
    _register(0x1A, 'TextSize', _kTextSize);
    _register(0x1B, 'Display', _kDisplay);

    // 0x1C..0x23: Events, Coordinates, Menu
    _register(0x1C, 'GetEvent', _kGetEvent);
    _register(0x1D, 'GlobalToLocal', _kGlobalToLocal);
    _register(0x1E, 'LocalToGlobal', _kLocalToGlobal);
    _register(0x1F, 'MapKeyToDir', _kMapKeyToDir);
    _register(0x20, 'DrawMenuBar', _kDrawMenuBar);
    _register(0x21, 'MenuSelect', _kMenuSelect);
    _register(0x22, 'AddMenu', _kAddMenu);
    _register(0x23, 'DrawStatus', _kDrawStatus);

    // 0x24..0x28: Parser, Mouse, Cursor
    _register(0x24, 'Parse', _kParse);
    _register(0x25, 'Said', _kSaid);
    _register(0x26, 'SetSynonyms', _kSetSynonyms);
    _register(0x27, 'HaveMouse', _kHaveMouse);
    _register(0x28, 'SetCursor', _kSetCursor);

    // 0x29..0x2C: SCI0 FileIO
    _register(0x29, 'FOpen', _kStub);
    _register(0x2A, 'FPuts', _kStub);
    _register(0x2B, 'FGets', _kStub);
    _register(0x2C, 'FClose', _kStub);

    // 0x2D..0x31: Game state & Sound
    _register(0x2D, 'SaveGame', _kSaveGame);
    _register(0x2E, 'RestoreGame', _kRestoreGame);
    _register(0x2F, 'RestartGame', _kRestartGame);
    _register(0x30, 'GameIsRestarting', _kGameIsRestarting);
    _register(0x31, 'DoSound', _kDoSound);

    // 0x32..0x3F: Doubly-Linked Lists
    _register(0x32, 'NewList', _kNewList);
    _register(0x33, 'DisposeList', _kDisposeList);
    _register(0x34, 'NewNode', _kNewNode);
    _register(0x35, 'FirstNode', _kFirstNode);
    _register(0x36, 'LastNode', _kLastNode);
    _register(0x37, 'EmptyList', _kEmptyList);
    _register(0x38, 'NextNode', _kNextNode);
    _register(0x39, 'PrevNode', _kPrevNode);
    _register(0x3A, 'NodeValue', _kNodeValue);
    _register(0x3B, 'AddAfter', _kAddAfter);
    _register(0x3C, 'AddToFront', _kAddToFront);
    _register(0x3D, 'AddToEnd', _kAddToEnd);
    _register(0x3E, 'FindKey', _kFindKey);
    _register(0x3F, 'DeleteKey', _kDeleteKey);

    // 0x40..0x46: Math & Timing
    _register(0x40, 'Random', _kRandom);
    _register(0x41, 'Abs', _kAbs);
    _register(0x42, 'Sqrt', _kSqrt);
    _register(0x43, 'GetAngle', _kGetAngle);
    _register(0x44, 'GetDistance', _kGetDistance);
    _register(0x45, 'Wait', _kWait);
    _register(0x46, 'GetTime', _kGetTime);

    // 0x47..0x4E: Strings
    _register(0x47, 'StrEnd', _kStrEnd);
    _register(0x48, 'StrCat', _kStrCat);
    _register(0x49, 'StrCmp', _kStrCmp);
    _register(0x4A, 'StrLen', _kStrLen);
    _register(0x4B, 'StrCpy', _kStrCpy);
    _register(0x4C, 'Format', _kFormat);
    _register(0x4D, 'GetFarText', _kGetFarText);
    _register(0x4E, 'ReadNumber', _kReadNumber);

    // 0x4F..0x55: Motion & Physics
    _register(0x4F, 'BaseSetter', _kBaseSetter);
    _register(0x50, 'DirLoop', _kDirLoop);
    _register(0x51, 'CanBeHere', _kCanBeHere);
    _register(0x52, 'OnControl', _kOnControl);
    _register(0x53, 'InitBresen', _kInitBresen);
    _register(0x54, 'DoBresen', _kDoBresen);
    _register(0x55, 'DoAvoider', _kStub);

    // 0x56..0x67: Debugging & System
    _register(0x56, 'SetJump', _kSetJump);
    _register(0x57, 'SetDebug', _kStub);
    _register(0x58, 'InspectObj', _kStub);
    _register(0x59, 'ShowSends', _kStub);
    _register(0x5A, 'ShowObjs', _kStub);
    _register(0x5B, 'ShowFree', _kStub);
    _register(0x5C, 'MemoryInfo', _kMemoryInfo);
    _register(0x5D, 'StackUsage', _kStub);
    _register(0x5E, 'Profiler', _kStub);
    _register(0x5F, 'GetMenu', _kGetMenu);
    _register(0x60, 'SetMenu', _kSetMenu);
    _register(0x61, 'GetSaveFiles', _kGetSaveFiles);
    _register(0x62, 'GetCWD', _kGetCWD);
    _register(0x63, 'CheckFreeSpace', _kStub);
    _register(0x64, 'ValidPath', _kStub);
    _register(0x65, 'CoordPri', _kCoordPri);
    _register(0x66, 'StrAt', _kStrAt);
    _register(0x67, 'DeviceInfo', _kStub);
    _register(0x68, 'GetSaveDir', _kGetSaveDir);
    _register(0x69, 'CheckSaveGame', _kCheckSaveGame);
    _register(0x6A, 'ShakeScreen', _kStub);
    _register(0x6B, 'FlushResources', _kFlushResources);

    // 0x6C..0x71: Math & Graph
    _register(0x6C, 'SinMult', _kSinMult);
    _register(0x6D, 'CosMult', _kCosMult);
    _register(0x6E, 'SinDiv', _kSinDiv);
    _register(0x6F, 'CosDiv', _kCosDiv);
    _register(0x70, 'Graph', _kGraph);
    _register(0x71, 'Joystick', _kStub);

    // Trig name variants across interpreter generations: TimesSin/
    // TimesCos are the same operations as SinMult/CosMult, while
    // TimesTan/TimesCot are distinct operations that occupy the
    // SinDiv/CosDiv numeric slots in PQ2-class vocabularies. Resolve
    // all four by name so per-game tables can never silently route a
    // tangent call into a division kernel.
    _registerAlias(0x6C, 'TimesSin', _kSinMult);
    _registerAlias(0x6D, 'TimesCos', _kCosMult);
    _registerAlias(0x6E, 'TimesTan', _kTimesTan);
    _registerAlias(0x6F, 'TimesCot', _kTimesCot);

    // SCI01 consolidated kernels: no fixed slot in the SCI0 table above,
    // resolve by name only (Times* pattern). Canonical ids are the SCI01
    // default-table positions (kernel_tables.h `s_defaultKernelNames`).
    _registerAlias(0x74, 'FileIO', _kFileIO);
    _registerAlias(0x79, 'ATan', _kATan);
  }

  // --- Default Stub ---
  SciReg _kStub(SciVM vm, int argc, List<SciReg> argv) => const SciReg.fromInt(0);

  /// `FlushResources` (aka `Purge`): game scripts call this on room change.
  /// ScummVM answers with a GC pass here instead of sweeping every tick, so
  /// we reclaim disposed scripts now — pinning the live VM frames and stack
  /// — and otherwise let benign room objects linger.
  SciReg _kFlushResources(SciVM vm, int argc, List<SciReg> argv) {
    vm.segManager.purgeUnmappedScripts(pinned: [
      for (final frame in vm.executionStack) ...[frame.pc, frame.objp],
      ...vm.stack,
    ]);
    return vm.acc;
  }

  // --- Save / Restore Management (Stage 15) ---

  SciReg _kSaveGame(SciVM vm, int argc, List<SciReg> argv) {
    if (argc >= 3 && !argv[0].isNull) {
      final virtualId = argv[1].toSint16();
      final slot = (virtualId >= 100) ? (virtualId - 100) : virtualId;
      final desc = vm.segManager.getString(argv[2]);
      if (onSaveGameSync != null) {
        final success = onSaveGameSync!(slot, desc);
        return success ? const SciReg(0, 1) : SciReg.nullReg;
      }
      return const SciReg(0, 1);
    }
    onSaveGameRequested?.call();
    return const SciReg(0, 1);
  }

  SciReg _kRestoreGame(SciVM vm, int argc, List<SciReg> argv) {
    if (argc >= 2 && !argv[0].isNull) {
      final virtualId = argv[1].toSint16();
      final slot = (virtualId >= 100) ? (virtualId - 100) : virtualId;
      if (onRestoreGameSync != null) {
        final success = onRestoreGameSync!(slot);
        return success ? SciReg.nullReg : const SciReg(0, 1);
      }
      return SciReg.nullReg;
    }
    onRestoreGameRequested?.call();
    return SciReg.nullReg;
  }

  SciReg _kCheckSaveGame(SciVM vm, int argc, List<SciReg> argv) {
    if (argc >= 2) {
      final virtualId = argv[1].toSint16();
      final slot = (virtualId >= 100) ? (virtualId - 100) : virtualId;
      if (onCheckSaveGameSync != null) {
        return onCheckSaveGameSync!(slot) ? const SciReg(0, 1) : SciReg.nullReg;
      }
    }
    return const SciReg(0, 1);
  }

  SciReg? _saveDirPtr;
  SciReg? _cwdPtr;

  /// Open FileIO handles by small-int handle (see [_kFileIO]).
  final Map<int, _SciFileHandle> _fileHandles = {};
  int _nextFileHandle = 1;

  /// FindFirst/FindNext enumeration state: sorted matching basenames.
  List<String> _findResults = [];
  int _findIndex = 0;
  SciReg? _findBuffer;

  /// The host path scripts treat as the current working / save directory:
  /// the game volume directory, or `'.'` when no volume is attached.
  String _gameDirPath() {
    final dir = volumeManager?.gameDirectory;
    return (dir != null && dir.isNotEmpty) ? dir : '.';
  }

  /// Shared stable-buffer helper for [GetSaveDir]/[GetCWD]: returns the
  /// cached string pointer when it still holds [path], else allocates.
  SciReg _stableDirPtr(SciVM vm, SciReg? cached) {
    final path = _gameDirPath();
    if (cached != null && vm.segManager.getString(cached) == path) {
      return cached;
    }
    return vm.segManager.allocString(path);
  }

  /// `GetSaveDir` (0x68): ScummVM returns a pointer to the save-directory
  /// string held by the segment manager
  /// (`s->_segMan->getSaveDirPtr()`, `kfile.cpp`). Returning the stub 0
  /// leaves scripts that poll for a non-empty directory spinning forever
  /// (observed: QFG2 and KQ1-SCI never leave their boot rooms). The
  /// pointer is cached so repeated calls share one buffer (ScummVM's
  /// stable-buffer semantics) and re-allocated if the cached bytes no
  /// longer match (engine restart).
  SciReg _kGetSaveDir(SciVM vm, int argc, List<SciReg> argv) {
    _saveDirPtr = _stableDirPtr(vm, _saveDirPtr);
    return _saveDirPtr!;
  }

  /// `GetCWD` (0x62 fixed / name-resolved for SCI01): same stable-buffer
  /// contract as [_kGetSaveDir] — QFG2/KQ1-SCI poll it at boot and spin
  /// on the stub 0. ScummVM's kGetCWD writes "/" into a caller buffer;
  /// this codebase returns a readable pointer (see [_kGetSaveDir]).
  SciReg _kGetCWD(SciVM vm, int argc, List<SciReg> argv) {
    _cwdPtr = _stableDirPtr(vm, _cwdPtr);
    return _cwdPtr!;
  }

  // --- FileIO (SCI01 consolidated; kfile.cpp kFileIO_* oracle) ---
  //
  // Subop ids per `kernel_tables.h` kFileIO_subops (argv[0] is the subop;
  // handlers below see the remaining argv shifted, exactly like
  // ScummVM's vm.cpp `argc--; argv++;`). SCI01-era subops 0..10 are
  // implemented; 11/12 (SCI1.1 Rename/Copy) and 13+ (SCI32) return
  // SIGNAL_REG. Failure values follow the reference for SCI<2:
  //   Open       -> handle or SIGNAL_REG (0xFFFF)
  //   Close      -> vm.acc in all cases (SCI0 semantics: no value)
  //   ReadRaw    -> bytes read (0 on bad handle / EOF)
  //   WriteRaw   -> bytes written, else NULL_REG (0)
  //   Unlink     -> 1/0
  //   ReadString -> dest pointer, else NULL_REG
  //   WriteString-> bytes written, else NULL_REG
  //   Seek       -> 1/0 success bool (SCI<2; position only in SCI2+)
  //   FindFirst/FindNext/Exists -> 1/0
  // Handle model: whole-file in-memory image + eager flush per write
  // (crash-safe; files are DOS-era tiny). Path safety: scripts pass DOS
  // relative names; the leading "/\\" quirk prefix is stripped (SQ4/QFG4
  // floppy), absolute paths / separators / ".." are rejected (SIGNAL /
  // failure value), resolved only inside [volumeManager.gameDirectory].

  bool get _fileGameDirAvailable {
    final dir = volumeManager?.gameDirectory;
    return dir != null && dir.isNotEmpty && Directory(dir).existsSync();
  }

  /// Validates [rawName] and returns the resolved host path inside the
  /// game directory, or null when the name is unsafe/empty.
  String? _filePathFor(String rawName) {
    if (!_fileGameDirAvailable) return null;
    var name = rawName;
    if (name.startsWith('/\\')) name = name.substring(2);
    if (name.isEmpty || name.contains('/') || name.contains('\\') || name.contains('..')) {
      return null;
    }
    final base = volumeManager!.gameDirectory;
    final sep = base.endsWith('/') || base.endsWith('\\') ? '' : '/';
    return '$base$sep$name';
  }

  void _copyToBuffer(SciVM vm, SciReg ptr, List<int> bytes) {
    for (var i = 0; i < bytes.length; i++) {
      vm.segManager.writeByte(ptr, i, bytes[i]);
    }
  }

  List<int> _bytesFromBuffer(SciVM vm, SciReg ptr, int size) {
    final out = <int>[];
    for (var i = 0; i < size; i++) {
      out.add(vm.segManager.readByte(ptr, i) ?? 0);
    }
    return out;
  }

  SciReg _kFileIO(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return SciReg.signalReg;
    final subop = argv[0].toUint16();
    final args = argv.sublist(1);
    switch (subop) {
      case 0:
        return _fileOpen(vm, args);
      case 1:
        return _fileClose(vm, args);
      case 2:
        return _fileReadRaw(vm, args);
      case 3:
        return _fileWriteRaw(vm, args);
      case 4:
        return _fileUnlink(vm, args);
      case 5:
        return _fileReadString(vm, args);
      case 6:
        return _fileWriteString(vm, args);
      case 7:
        return _fileSeek(vm, args);
      case 8:
        return _fileFindFirst(vm, args);
      case 9:
        return _fileFindNext(vm, args);
      case 10:
        return _fileExists(vm, args);
      default:
        return SciReg.signalReg;
    }
  }

  SciReg _fileOpen(SciVM vm, List<SciReg> args) {
    if (args.length < 2) return SciReg.signalReg;
    final path = _filePathFor(vm.segManager.getString(args[0]));
    if (path == null) return SciReg.signalReg;
    final mode = args[1].toUint16(); // 0 OpenOrCreate, 1 OpenOrFail, 2 Create
    final file = File(path);
    try {
      if (mode == 1) {
        // OpenOrFail
        if (!file.existsSync()) return SciReg.signalReg;
        final handle = _nextFileHandle++;
        _fileHandles[handle] = _SciFileHandle(
          path: path,
          initial: file.readAsBytesSync(),
          writable: false,
        );
        return SciReg.fromInt(handle);
      }
      if (mode == 2) {
        // Create: truncate
        final handle = _nextFileHandle++;
        final state = _SciFileHandle(path: path, initial: const [], writable: true);
        state.flush();
        _fileHandles[handle] = state;
        return SciReg.fromInt(handle);
      }
      if (mode == 0) {
        // OpenOrCreate: keep existing bytes when present.
        final initial = file.existsSync() ? file.readAsBytesSync() : <int>[];
        final handle = _nextFileHandle++;
        final state = _SciFileHandle(path: path, initial: initial, writable: true);
        if (!file.existsSync()) state.flush();
        _fileHandles[handle] = state;
        return SciReg.fromInt(handle);
      }
    } catch (_) {
      return SciReg.signalReg;
    }
    return SciReg.signalReg;
  }

  SciReg _fileClose(SciVM vm, List<SciReg> args) {
    if (args.isNotEmpty) {
      final handle = args[0].toUint16();
      if (handle != 0xFFFF) {
        final state = _fileHandles.remove(handle);
        if (state != null && state.writable) {
          try {
            state.flush();
          } catch (_) {}
        }
      }
    }
    return vm.acc;
  }

  SciReg _fileReadRaw(SciVM vm, List<SciReg> args) {
    if (args.length < 3) return const SciReg.fromInt(0);
    final state = _fileHandles[args[0].toUint16()];
    if (state == null) return const SciReg.fromInt(0);
    final size = args[2].toUint16();
    final avail = state.data.length - state.position;
    final count = avail > 0 ? (size < avail ? size : avail) : 0;
    if (count <= 0) return const SciReg.fromInt(0);
    _copyToBuffer(vm, args[1], state.data.sublist(state.position, state.position + count));
    state.position += count;
    return SciReg.fromInt(count);
  }

  SciReg _fileWriteRaw(SciVM vm, List<SciReg> args) {
    if (args.length < 3) return SciReg.nullReg;
    final state = _fileHandles[args[0].toUint16()];
    if (state == null || !state.writable) return SciReg.nullReg;
    final size = args[2].toUint16();
    final bytes = _bytesFromBuffer(vm, args[1], size);
    final end = state.position + bytes.length;
    while (state.data.length < end) {
      state.data.add(0);
    }
    for (var i = 0; i < bytes.length; i++) {
      state.data[state.position + i] = bytes[i];
    }
    state.position = end;
    try {
      state.flush();
    } catch (_) {}
    return SciReg.fromInt(bytes.length);
  }

  SciReg _fileUnlink(SciVM vm, List<SciReg> args) {
    if (args.isEmpty) return const SciReg.fromInt(0);
    final path = _filePathFor(vm.segManager.getString(args[0]));
    if (path == null) return const SciReg.fromInt(0);
    try {
      final file = File(path);
      if (file.existsSync()) {
        file.deleteSync();
        return const SciReg.fromInt(1);
      }
    } catch (_) {}
    return const SciReg.fromInt(0);
  }

  SciReg _fileReadString(SciVM vm, List<SciReg> args) {
    // Signature "rii": dest, maxsize, handle. fgets-style: up to
    // maxsize-1 bytes, stops after a newline (kept), NUL-terminates.
    if (args.length < 3) return SciReg.nullReg;
    final dest = args[0];
    final maxsize = args[1].toUint16();
    final state = _fileHandles[args[2].toUint16()];
    if (state == null || maxsize <= 1) return SciReg.nullReg;
    final limit = maxsize - 1;
    final out = <int>[];
    while (out.length < limit && state.position < state.data.length) {
      final b = state.data[state.position];
      out.add(b);
      state.position++;
      if (b == 0x0A) break;
    }
    if (out.isEmpty) return SciReg.nullReg;
    _copyToBuffer(vm, dest, [...out, 0]);
    return dest;
  }

  SciReg _fileWriteString(SciVM vm, List<SciReg> args) {
    // Signature "ir": handle, string. Writes the string bytes as-is.
    if (args.length < 2) return SciReg.nullReg;
    final state = _fileHandles[args[0].toUint16()];
    if (state == null || !state.writable) return SciReg.nullReg;
    final text = vm.segManager.getString(args[1]);
    final bytes = text.codeUnits;
    final end = state.position + bytes.length;
    while (state.data.length < end) {
      state.data.add(0);
    }
    for (var i = 0; i < bytes.length; i++) {
      state.data[state.position + i] = bytes[i];
    }
    state.position = end;
    try {
      state.flush();
    } catch (_) {}
    return SciReg.fromInt(bytes.length);
  }

  SciReg _fileSeek(SciVM vm, List<SciReg> args) {
    if (args.length < 3) return SciReg.signalReg;
    final state = _fileHandles[args[0].toUint16()];
    if (state == null) return SciReg.signalReg;
    final offset = args[1].toSint16();
    final whence = args[2].toUint16(); // 0 begin, 1 current, 2 end
    int target;
    if (whence == 0) {
      target = offset;
    } else if (whence == 1) {
      target = state.position + offset;
    } else if (whence == 2) {
      target = state.data.length + offset;
    } else {
      return const SciReg.fromInt(0);
    }
    if (target < 0) target = 0;
    state.position = target;
    return const SciReg.fromInt(1);
  }

  bool _dosWildcardMatch(String pattern, String name) {
    var pat = pattern;
    // Reference: "*.*" enumerates everything.
    if (pat == '*.*') pat = '*';
    final buf = StringBuffer()..write('^');
    for (final ch in pat.split('')) {
      if (ch == '*') {
        buf.write('.*');
      } else if (ch == '?') {
        buf.write('.');
      } else {
        buf.write(RegExp.escape(ch));
      }
    }
    buf.write(r'$');
    return RegExp(buf.toString(), caseSensitive: false).hasMatch(name);
  }

  SciReg _fileFindFirst(SciVM vm, List<SciReg> args) {
    // Signature "rri": mask, buffer, attr. Writes the matched basename
    // (NUL-terminated) into buffer; FindNext continues the enumeration.
    _findResults = [];
    _findIndex = 0;
    _findBuffer = args.length > 1 ? args[1] : null;
    if (args.isEmpty || !_fileGameDirAvailable) return const SciReg.fromInt(0);
    final mask = vm.segManager.getString(args[0]);
    try {
      final entries = Directory(volumeManager!.gameDirectory)
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .where((n) => _dosWildcardMatch(mask, n))
          .toList()
        ..sort();
      _findResults = entries;
    } catch (_) {
      _findResults = [];
    }
    if (_findResults.isEmpty) return const SciReg.fromInt(0);
    _findIndex = 1;
    final buf = _findBuffer;
    if (buf != null && buf.isPointer) {
      vm.segManager.writeString(buf, _findResults.first);
    }
    return const SciReg.fromInt(1);
  }

  SciReg _fileFindNext(SciVM vm, List<SciReg> args) {
    // Signature "r": buffer (optional here — reference keeps the
    // FindFirst buffer). Writes the next match, else 0.
    final buf = args.isNotEmpty ? args[0] : _findBuffer;
    if (_findIndex >= _findResults.length) return const SciReg.fromInt(0);
    final name = _findResults[_findIndex++];
    if (buf != null && buf.isPointer) {
      vm.segManager.writeString(buf, name);
    }
    return const SciReg.fromInt(1);
  }

  SciReg _fileExists(SciVM vm, List<SciReg> args) {
    if (args.isEmpty) return const SciReg.fromInt(0);
    final path = _filePathFor(vm.segManager.getString(args[0]));
    if (path == null) return const SciReg.fromInt(0);
    return SciReg.fromInt(File(path).existsSync() ? 1 : 0);
  }

  SciReg _kGetSaveFiles(SciVM vm, int argc, List<SciReg> argv) {
    if (onListSlotsSync != null && argc >= 3) {
      final slots = onListSlotsSync!().where((s) => s.exists).toList();
      final total = min(slots.length, 12);
      final namesPtr = argv[1];
      final slotsPtr = argv[2];

      for (int i = 0; i < total; i++) {
        final s = slots[i];
        final id = s.slot + 100;
        vm.segManager.writeWord(slotsPtr, i, SciReg.fromInt(id));
        final entryPtr = SciReg.pointer(namesPtr.segment, namesPtr.offset + (i * 36));
        vm.segManager.writeString(entryPtr, s.description, maxLen: 35);
      }
      vm.segManager.writeByte(SciReg.pointer(namesPtr.segment, namesPtr.offset + (total * 36)), 0, 0);
      return SciReg.fromInt(total);
    }
    return SciReg.nullReg;
  }

  // --- Restart Management ---

  SciReg _kRestartGame(SciVM vm, int argc, List<SciReg> argv) {
    onRestartGameRequested?.call();
    return SciReg.nullReg;
  }

  SciReg _kGameIsRestarting(SciVM vm, int argc, List<SciReg> argv) {
    final previous = gameIsRestarting;
    if (argc > 0 && argv[0].toUint16() == 0) {
      gameIsRestarting = 0;
    }
    return SciReg.fromInt(previous);
  }

  // --- Lifecycle & Objects ---

  SciReg _kLoad(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return SciReg.nullReg;
    final resType = argv[0].toUint16();
    final resNum = argv[1].toUint16();
    // In SCI0: 0x80=view, 0x81=pic, 0x82=script, 0x83=text, 0x84=sound, 0x85=memory, 0x86=vocab, 0x87=font, 0x88=cursor
    if ((resType & 0x7F) == 2 && vm.volumeManager != null) {
      if (vm.volumeManager!.resourceMap.find(SciResourceType.script, resNum) != null) {
        final seg = vm.segManager.instantiateScript(resNum, vm.volumeManager!);
        return SciReg.pointer(seg.segmentId, 0);
      }
    }
    return SciReg.fromInt(resNum);
  }

  SciReg _kUnload(SciVM vm, int argc, List<SciReg> argv) => SciReg.nullReg;

  SciReg _kScriptID(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return SciReg.nullReg;
    final scriptNr = argv[0].toUint16();
    final exportIdx = argc >= 2 ? argv[1].toUint16() : 0;
    if (vm.volumeManager != null) {
      final scr = vm.segManager.instantiateScript(scriptNr, vm.volumeManager!);
      final off = scr.getExportOffset(exportIdx);
      if (off != null) {
        return SciReg.pointer(scr.segmentId, off);
      }
    }
    return SciReg.nullReg;
  }

  SciReg _kDisposeScript(SciVM vm, int argc, List<SciReg> argv) {
    if (argc >= 1) {
      vm.segManager.disposeScript(argv[0].toUint16());
    }
    return argc >= 2 ? argv[1] : vm.acc;
  }

  SciReg _kClone(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return SciReg.nullReg;
    final obj = vm.segManager.getObject(argv[0]);
    if (obj != null) {
      final cloned = vm.segManager.cloneObject(obj);
      return cloned.pos;
    }
    return SciReg.nullReg;
  }

  SciReg _kDisposeClone(SciVM vm, int argc, List<SciReg> argv) {
    if (argc >= 1) {
      vm.segManager.disposeClone(argv[0]);
    }
    return SciReg.nullReg;
  }

  SciReg _kIsObject(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1 || !argv[0].isPointer) return const SciReg.fromInt(0);
    return SciReg.fromInt(vm.segManager.isHeapObject(argv[0]) ? 1 : 0);
  }

  SciReg _kRespondsTo(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2 || !argv[0].isPointer) return const SciReg.fromInt(0);
    final obj = vm.segManager.getObject(argv[0]);
    final selId = argv[1].toUint16();
    if (obj != null) {
      final varIdx = obj.locateVarSelector(vm.segManager, selId);
      if (varIdx >= 0) return const SciReg.fromInt(1);
      final meth = obj.lookupMethod(vm.segManager, selId);
      if (meth != null) return const SciReg.fromInt(1);
    }
    return const SciReg.fromInt(0);
  }

  // --- Graphics & Views ---

  /// Loads and interprets the picture resource for [picNum], setting [currentPic] and priority bands.
  void initPicture(int picNum, {SciVolumeManager? vmManager}) {
    final mgr = vmManager ?? volumeManager;
    if (mgr != null) {
      try {
        final picBytes = mgr.getResource(SciResourceType.pic, picNum);
        final pic = SciPicInterpreter.interpret(
          picBytes,
          picNumber: picNum,
          portTop: picPortTop,
          computeSlices: false,
          computeUnditheredSlices: false,
        );
        // Gameplay loads skip slices entirely (shader/flat paths need only
        // the flat visual + priority textures). The undithered flag alone
        // selects the flat rendering source; legacy compositedSlices and
        // the pic browser call ensureSlices() on demand.
        pic.isUndithered = unditheredPictures;
        currentPic = pic;
        if (pic.priorityBands != null) {
          initPriorityBands(customBands: pic.priorityBands);
        } else {
          initPriorityBands();
        }
      } catch (_) {
        // Fallback or ignore corrupt picture
      }
    }
  }

  SciReg _kDrawPic(SciVM vm, int argc, List<SciReg> argv) {
    final picNum = argc >= 1 ? argv[0].toUint16() : 0;
    final showStyle = argc >= 2 ? argv[1].toUint16() : 0;
    initPicture(picNum, vmManager: volumeManager ?? vm.volumeManager);
    picNotValid = 1;
    // Display paints into the visual screen. A new picture replaces that screen.
    windowManager.clearPicDisplays();
    pruneCelCache();
    onWindowsChanged?.call();
    onDrawPic?.call(picNum, showStyle);
    return const SciReg.fromInt(0);
  }

  SciReg _kShow(SciVM vm, int argc, List<SciReg> argv) {
    picNotValid = 0;
    onShow?.call();
    return const SciReg.fromInt(0);
  }

  SciReg _kPicNotValid(SciVM vm, int argc, List<SciReg> argv) {
    if (argc >= 1) {
      picNotValid = argv[0].toUint16();
    }
    return SciReg.fromInt(picNotValid);
  }

  SciReg _kAnimate(SciVM vm, int argc, List<SciReg> argv) {
    updateSci0Cues(vm);
    getEventCallCount = 0;
    final castList = argc >= 1 ? argv[0] : SciReg.nullReg;
    onAnimate?.call(castList);

    if (castList.isNull || castList.offset == 0) {
      if (picNotValid != 0) {
        picNotValid = 0;
        onDrawPic?.call(currentPic?.picNumber ?? 0, 0);
      }
      return const SciReg.fromInt(0);
    }

    // Resolve list: cast can be a list or an object with an elements property
    SciList? list = vm.segManager.lookupList(castList);
    if (list == null) {
      final castObj = vm.segManager.getObject(castList);
      if (castObj != null) {
        final elemReg = castObj.getProp(vm.segManager, selectors.elements);
        list = vm.segManager.lookupList(elemReg);
      }
    }

    if (list == null) {
      if (picNotValid != 0) {
        picNotValid = 0;
        onDrawPic?.call(currentPic?.picNumber ?? 0, 0);
      }
      return const SciReg.fromInt(0);
    }

    final cycle = (argc >= 2) ? argv[1].toUint16() != 0 : true;
    final actors = vm.segManager.listElements(list);

    if (cycle && selectors.doit >= 0) {
      for (final actorReg in actors) {
        final actor = vm.segManager.getObject(actorReg);
        if (actor != null) {
          final signal = actor.getProp(vm.segManager, selectors.signal).toUint16();
          if ((signal & 0x0100) == 0) { // not frozen (kSignalFrozen)
            vm.sendSelector(actor.pos, selectors.doit, []);
          }
        }
      }
    }

    final sprites = <PlayfieldActorSprite>[];
    var picModified = false;
    for (final actorReg in actors) {
      final actor = vm.segManager.getObject(actorReg);
      if (actor == null) continue;

      _kSetNowSeen(vm, 1, [actor.pos]);

      final signal = actor.getProp(vm.segManager, selectors.signal).toUint16();
      final y = actor.getProp(vm.segManager, selectors.y).toSint16();
      int pri;
      if ((signal & 0x0010) == 0) { // dynamic priority
        pri = coordinateToPriority(y);
        actor.setProp(vm.segManager, selectors.priority, SciReg.fromInt(pri));
      } else {
        pri = actor.getProp(vm.segManager, selectors.priority).toUint16();
      }

      final viewId = actor.getProp(vm.segManager, selectors.view).toUint16();
      final loopNo = actor.getProp(vm.segManager, selectors.loop).toUint16();
      final celNo = actor.getProp(vm.segManager, selectors.cel).toUint16();
      final x = actor.getProp(vm.segManager, selectors.x).toSint16();
      final z = selectors.z >= 0 ? actor.getProp(vm.segManager, selectors.z).toSint16() : 0;

      // In SCI0 scripts (e.g. View::addToPic in script 998), objects added to pic
      // have signal |= 0x8021 (kSignalDisposeMe | kSignalAlwaysUpdate | kSignalStopUpdate).
      // They are drawn once to the background picture buffer and re-sliced, then disposed.
      if ((signal & 0x8020) == 0x8020) {
        final rect = _celRect(viewId, loopNo, celNo, x, y, z);
        if (rect != null) {
          _blitViewToPic(viewId, loopNo, celNo, rect.$1, rect.$2, pri, -1);
          picModified = true;
        }
        continue;
      }

      if ((signal & 0x0088) != 0) { // hidden (0x0008) or removeView (0x0080)
        continue;
      }

      final isUpdating = (signal & 0x0001) == 0; // stopUpdate flag

      final v = getView(viewId);
      int w = 16, h = 16, dispX = 0, dispY = 0;
      if (v != null && v.loops.isNotEmpty) {
        final l = v.loops[loopNo % v.loops.length];
        if (l.cels.isNotEmpty) {
          final c = l.cels[celNo % l.cels.length];
          w = c.width;
          h = c.height;
          dispX = c.displaceX;
          dispY = c.displaceY;
        }
      }

      final sprite = PlayfieldActorSprite(
        priority: pri,
        baselineY: y,
        objectNumber: actor.pos.offset,
        isUpdating: isUpdating,
        image: getCelImage(viewId, loopNo, celNo),
        position: ui.Offset(
          (x + picPortLeft - (w >> 1)).toDouble(),
          (y + picPortTop - h + 1).toDouble(),
        ),
        viewNumber: viewId,
        loopNumber: loopNo,
        celNumber: celNo,
        scaleX: 1.0,
        scaleY: 1.0,
        displaceX: dispX,
        displaceY: dispY,
        z: z,
      );
      sprites.add(sprite);
    }

    if (picModified) {
      currentPic?.rebuildSlices();
      picNotValid = 1;
    }

    sprites.sort((a, b) => PlayfieldActorSprite.compareDrawOrder(a, b));
    currentSprites = sprites;

    if (picNotValid != 0) {
      picNotValid = 0;
      onDrawPic?.call(currentPic?.picNumber ?? 0, 0);
    }

    onSpritesUpdated?.call(sprites);

    // SCI0 cleanup pass: dispose actors marked with kSignalDisposeMe (0x8000).
    // In ScummVM GfxAnimate::restoreAndDelete, actors in the cast are checked
    // in reverse order, invoking (actor delete:) if bit 0x8000 is set.
    if (selectors.delete >= 0) {
      for (final actorReg in actors.reversed) {
        final actor = vm.segManager.getObject(actorReg);
        if (actor != null) {
          final signal = actor.getProp(vm.segManager, selectors.signal).toUint16();
          if ((signal & 0x8000) != 0) {
            vm.sendSelector(actor.pos, selectors.delete, []);
          }
        }
      }
    }

    if (vm.yieldOnAnimate) {
      vm.yieldRequested = true;
    }

    return const SciReg.fromInt(0);
  }

  /// SCI0 `getCelRect`: origin at the actor's (x, y) baseline, plus cel displace.
  (int left, int top, int right, int bottom)? _celRect(
    int viewId,
    int loopNo,
    int celNo,
    int x,
    int y,
    int z,
  ) {
    final v = getView(viewId);
    if (v == null || v.loops.isEmpty) return null;
    final loop = v.loops[loopNo.abs() % v.loops.length];
    if (loop.cels.isEmpty) return null;
    final cel = loop.cels[celNo.abs() % loop.cels.length];
    final left = x + cel.displaceX - (cel.width >> 1);
    final right = left + cel.width;
    final bottom = y + cel.displaceY - z + 1;
    final top = bottom - cel.height;
    return (left, top, right, bottom);
  }

  SciReg _kSetNowSeen(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return vm.acc;
    final obj = vm.segManager.getObject(argv[0]);
    if (obj == null) return vm.acc;

    final viewId = obj.getProp(vm.segManager, selectors.view).toUint16();
    final loopNo = obj.getProp(vm.segManager, selectors.loop).toSint16();
    final celNo = obj.getProp(vm.segManager, selectors.cel).toSint16();
    final x = obj.getProp(vm.segManager, selectors.x).toSint16();
    final y = obj.getProp(vm.segManager, selectors.y).toSint16();
    final z = selectors.z >= 0 ? obj.getProp(vm.segManager, selectors.z).toSint16() : 0;

    final rect = _celRect(viewId, loopNo, celNo, x, y, z);
    if (rect != null) {
      obj.setProp(vm.segManager, selectors.nsLeft, SciReg.fromInt(rect.$1));
      obj.setProp(vm.segManager, selectors.nsTop, SciReg.fromInt(rect.$2));
      obj.setProp(vm.segManager, selectors.nsRight, SciReg.fromInt(rect.$3));
      obj.setProp(vm.segManager, selectors.nsBottom, SciReg.fromInt(rect.$4));
    }
    return vm.acc;
  }

  SciReg _kNumLoops(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return const SciReg.fromInt(0);
    final obj = vm.segManager.getObject(argv[0]);
    if (obj == null) return const SciReg.fromInt(0);
    final view = getView(obj.getProp(vm.segManager, selectors.view).toUint16());
    return SciReg.fromInt(view?.loops.length ?? 0);
  }

  SciReg _kNumCels(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return const SciReg.fromInt(0);
    final obj = vm.segManager.getObject(argv[0]);
    if (obj == null) return const SciReg.fromInt(0);
    final view = getView(obj.getProp(vm.segManager, selectors.view).toUint16());
    final loop = obj.getProp(vm.segManager, selectors.loop).toUint16();
    if (view != null && view.loops.isNotEmpty) {
      final l = loop % view.loops.length;
      return SciReg.fromInt(view.loops[l].cels.length);
    }
    return const SciReg.fromInt(0);
  }

  SciReg _kCelWide(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 3) return const SciReg.fromInt(0);
    final view = getView(argv[0].toUint16());
    final loop = argv[1].toUint16();
    final cel = argv[2].toUint16();
    if (view != null && loop < view.loops.length && cel < view.loops[loop].cels.length) {
      return SciReg.fromInt(view.loops[loop].cels[cel].width);
    }
    return const SciReg.fromInt(0);
  }

  SciReg _kCelHigh(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 3) return const SciReg.fromInt(0);
    final view = getView(argv[0].toUint16());
    final loop = argv[1].toUint16();
    final cel = argv[2].toUint16();
    if (view != null && loop < view.loops.length && cel < view.loops[loop].cels.length) {
      return SciReg.fromInt(view.loops[loop].cels[cel].height);
    }
    return const SciReg.fromInt(0);
  }

  SciReg _kDrawCel(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 5) return vm.r_acc;
    final viewId = argv[0].toUint16();
    final loopNo = argv[1].toSint16();
    final celNo = argv[2].toSint16();
    final x = argv[3].toSint16();
    final y = argv[4].toSint16();

    final view = getView(viewId);
    if (view == null || view.loopCount == 0) return vm.r_acc;

    final safeLoop = loopNo.clamp(0, view.loopCount - 1);
    final loop = view.getLoop(safeLoop);
    if (loop == null || loop.celCount == 0) return vm.r_acc;
    final safeCel = celNo.clamp(0, loop.celCount - 1);
    final cel = loop.getCel(safeCel);
    if (cel == null) return vm.r_acc;

    final rect = ui.Rect.fromLTWH(
      x.toDouble(),
      y.toDouble(),
      cel.width.toDouble(),
      cel.height.toDouble(),
    );

    windowManager.addDisplay(
      SciIconControl(
        rect: rect,
        view: view,
        loopNumber: safeLoop,
        celNumber: safeCel,
      ),
    );
    onWindowsChanged?.call();
    return vm.r_acc;
  }

  SciReg _kAddToPic(SciVM vm, int argc, List<SciReg> argv) {
    if (argc >= 7) {
      final viewId = argv[0].toUint16();
      final loopNo = argv[1].toSint16();
      final celNo = argv[2].toSint16();
      final x = argv[3].toSint16();
      final y = argv[4].toSint16();
      var pri = argv[5].toSint16();
      final control = argv[6].toSint16();
      if (pri == -1 || pri == 65535) {
        pri = coordinateToPriority(y);
      }
      final rect = _celRect(viewId, loopNo, celNo, x, y, 0);
      if (rect != null) {
        _blitViewToPic(viewId, loopNo, celNo, rect.$1, rect.$2, pri, control);
      }
    } else if (argc >= 1 && !argv[0].isNull) {
      SciList? list = vm.segManager.lookupList(argv[0]);
      if (list == null) {
        final obj = vm.segManager.getObject(argv[0]);
        if (obj != null) {
          list = vm.segManager.lookupList(obj.getProp(vm.segManager, selectors.elements));
        }
      }
      if (list != null) {
        for (final item in vm.segManager.listElements(list)) {
          final o = vm.segManager.getObject(item);
          if (o == null) continue;
          final viewId = o.getProp(vm.segManager, selectors.view).toUint16();
          final loopNo = o.getProp(vm.segManager, selectors.loop).toUint16();
          final celNo = o.getProp(vm.segManager, selectors.cel).toUint16();
          final x = o.getProp(vm.segManager, selectors.x).toSint16();
          final y = o.getProp(vm.segManager, selectors.y).toSint16();
          final z = selectors.z >= 0 ? o.getProp(vm.segManager, selectors.z).toSint16() : 0;
          var pri = o.getProp(vm.segManager, selectors.priority).toSint16();
          if (pri == -1 || pri == 65535) {
            pri = coordinateToPriority(y);
          }
          final rect = _celRect(viewId, loopNo, celNo, x, y, z);
          if (rect != null) {
            _blitViewToPic(viewId, loopNo, celNo, rect.$1, rect.$2, pri, -1);
          }
        }
      }
    }
    currentPic?.rebuildSlices();
    picNotValid = 1;
    return vm.acc;
  }

  void _blitViewToPic(
    int viewId,
    int loopNo,
    int celNo,
    int left,
    int top,
    int priority, [
    int control = -1,
  ]) {
    final pic = currentPic;
    final v = getView(viewId);
    if (pic == null || v == null || v.loops.isEmpty) return;
    final loop = v.loops[loopNo.abs() % v.loops.length];
    if (loop.cels.isEmpty) return;
    final cel = loop.cels[celNo.abs() % loop.cels.length];
    final pixels = cel.getPixels(parentView: v, celIndex: celNo.abs() % loop.cels.length);
    final trans = cel.transparentColor;
    final destLeft = left + picPortLeft;
    final destTop = top + picPortTop;
    for (var y = 0; y < cel.height; y++) {
      final dy = destTop + y;
      if (dy < 0 || dy >= 200) continue;
      final srcRow = y * cel.width;
      final dstRow = dy * 320;
      for (var x = 0; x < cel.width; x++) {
        final dx = destLeft + x;
        if (dx < 0 || dx >= 320) continue;
        final color = pixels[srcRow + x] & 0x0F;
        if (color == trans) continue;
        final di = dstRow + dx;
        // In Sierra SCI, views/cels are clipped against the existing priority buffer:
        // a pixel is only drawn if its priority >= priorityPixels[pixel].
        if (priority >= 0 && priority <= 15 && priority < pic.priorityPixels[di]) {
          continue;
        }
        pic.visualPixels[di] = color;
        if (priority >= 0 && priority <= 15) {
          pic.priorityPixels[di] = priority;
        }
        if (control >= 0 && control <= 15) {
          pic.controlPixels[di] = control;
        }
      }
    }
  }

  // --- Windows, Controls & Display (Stage 12) ---

  SciReg _kNewWindow(SciVM vm, int argc, List<SciReg> argv) {
    final top = argc >= 1 ? argv[0].toSint16() : 0;
    final left = argc >= 2 ? argv[1].toSint16() : 0;
    final bottom = argc >= 3 ? argv[2].toSint16() : 100;
    final right = argc >= 4 ? argv[3].toSint16() : 200;
    String? title;
    if (argc >= 5 && argv[4].segment != 0) {
      title = vm.segManager.getString(argv[4]);
    }
    final style = argc >= 6 ? argv[5].toUint16() : 0;
    final priority = argc >= 7 ? argv[6].toSint16() : 15;
    final colorPen = argc >= 8 ? argv[7].toUint16() : 0;
    final colorBack = argc >= 9 ? argv[8].toUint16() : 15;

    final dims = ui.Rect.fromLTRB(
      left.toDouble(),
      top.toDouble(),
      right.toDouble(),
      bottom.toDouble(),
    );

    final wnd = windowManager.openWindow(
      dims: dims,
      title: title,
      style: style,
      priority: priority,
      colorPen: colorPen,
      colorBack: colorBack,
    );
    currentPort = wnd.id;
    onNewWindow?.call(wnd.id, top, left, bottom, right);
    onWindowsChanged?.call();
    return SciReg.fromInt(wnd.id);
  }

  SciReg _kGetPort(SciVM vm, int argc, List<SciReg> argv) =>
      SciReg.fromInt(windowManager.getPort());

  SciReg _kSetPort(SciVM vm, int argc, List<SciReg> argv) {
    // ScummVM kSetPort: 1 arg selects a window; 6/7 args set the pic window
    // (top, left, bottom, right, picTop, picLeft [, initPriBands]).
    if (argc == 6 || argc == 7) {
      picPortTop = argv[4].toSint16();
      picPortLeft = argv[5].toSint16();
      windowManager.setPicWindowOrigin(picPortTop, picPortLeft);
      if (argc == 7) {
        initPriorityBands();
      }
      return const SciReg.fromInt(0);
    }
    if (argc >= 1) {
      final portId = argv[0].toUint16();
      currentPort = portId;
      windowManager.setPort(portId);
    }
    return const SciReg.fromInt(0);
  }

  SciReg _kGlobalToLocal(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return vm.acc;
    final obj = vm.segManager.getObject(argv[0]);
    if (obj == null) return vm.acc;
    final port = windowManager.currentPort;
    final x = obj.getProp(vm.segManager, selectors.x).toSint16() - port.left;
    final y = obj.getProp(vm.segManager, selectors.y).toSint16() - port.top;
    obj.setProp(vm.segManager, selectors.x, SciReg.fromInt(x));
    obj.setProp(vm.segManager, selectors.y, SciReg.fromInt(y));
    return vm.acc;
  }

  SciReg _kLocalToGlobal(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return vm.acc;
    final obj = vm.segManager.getObject(argv[0]);
    if (obj == null) return vm.acc;
    final port = windowManager.currentPort;
    final x = obj.getProp(vm.segManager, selectors.x).toSint16() + port.left;
    final y = obj.getProp(vm.segManager, selectors.y).toSint16() + port.top;
    obj.setProp(vm.segManager, selectors.x, SciReg.fromInt(x));
    obj.setProp(vm.segManager, selectors.y, SciReg.fromInt(y));
    return vm.acc;
  }

  SciReg _kDisposeWindow(SciVM vm, int argc, List<SciReg> argv) {
    if (argc >= 1) {
      final winId = argv[0].toUint16();
      windowManager.closeWindow(winId);
      currentPort = windowManager.getPort();
      onDisposeWindow?.call(winId);
      onWindowsChanged?.call();
    }
    return const SciReg.fromInt(0);
  }

  /// Wraps [text] into lines fitting within [maxWidth] pixels using [font].
  List<String> wrapText(String text, SierraFont? font, int maxWidth) =>
      SciTextControl.wrapText(text, font, maxWidth);

  /// SCI0 text just: 0 left, 1 center, -1 right (ScummVM `teJust*`).
  ui.TextAlign _sciTextAlign(int mode) {
    if (mode == 1) return ui.TextAlign.center;
    if (mode == -1) return ui.TextAlign.right;
    return ui.TextAlign.left;
  }


  SciReg _kTextSize(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return const SciReg.fromInt(0);
    final destPtr = argv[0];
    final text = vm.segManager.getString(argv[1]);
    final fontId = argc >= 3 ? argv[2].toUint16() : 0;
    final maxWidth = argc >= 4 ? argv[3].toSint16() : 0;

    final font = getFont(fontId);
    final fontH = font?.fontHeight ?? 8;

    int textWidth = 0;
    int textHeight = 0;

    if (text.isEmpty) {
      textWidth = 0;
      textHeight = 0;
    } else if (maxWidth < 0) {
      textWidth = font != null ? font.measureTextWidth(text) : text.length * 8;
      textHeight = fontH;
    } else {
      final wrapWidth = maxWidth > 0 ? maxWidth : 192;
      final lines = wrapText(text, font, wrapWidth);
      var maxLineW = 0;
      for (final line in lines) {
        final w = font != null ? font.measureTextWidth(line) : line.length * 8;
        if (w > maxLineW) maxLineW = w;
      }
      textWidth = maxWidth > 0 ? maxWidth : min(wrapWidth, maxLineW);
      textHeight = lines.length * fontH;
    }

    vm.segManager.writeWord(destPtr, 0, const SciReg.fromInt(0), stack: vm.stack);
    vm.segManager.writeWord(destPtr, 1, const SciReg.fromInt(0), stack: vm.stack);
    vm.segManager.writeWord(destPtr, 2, SciReg.fromInt(textHeight), stack: vm.stack);
    vm.segManager.writeWord(destPtr, 3, SciReg.fromInt(textWidth), stack: vm.stack);

    return const SciReg.fromInt(0);
  }

  SciReg _kDrawControl(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return SciReg.nullReg;
    _genericDrawControl(vm, argv[0], hilite: false);
    return SciReg.nullReg;
  }

  SciReg _kHiliteControl(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return SciReg.nullReg;
    _genericDrawControl(vm, argv[0], hilite: true);
    return SciReg.nullReg;
  }

  void _genericDrawControl(SciVM vm, SciReg controlReg, {required bool hilite}) {
    final obj = vm.segManager.getObject(controlReg);
    if (obj == null) return;

    final type = obj.getProp(vm.segManager, selectors.type).toSint16();
    final state = obj.getProp(vm.segManager, selectors.state).toSint16();
    final x = obj.getProp(vm.segManager, selectors.nsLeft).toSint16();
    final y = obj.getProp(vm.segManager, selectors.nsTop).toSint16();
    final r = obj.getProp(vm.segManager, selectors.nsRight).toSint16();
    final b = obj.getProp(vm.segManager, selectors.nsBottom).toSint16();
    final fontId = obj.getProp(vm.segManager, selectors.font).toUint16();
    final textRef = obj.getProp(vm.segManager, selectors.text);
    final text = !textRef.isNull ? vm.segManager.getString(textRef) : '';

    final controlRect = ui.Rect.fromLTRB(
      x.toDouble(),
      y.toDouble(),
      (r > x ? r : x).toDouble(),
      (b > y ? b : y).toDouble(),
    );

    final font = getFont(fontId);

    SciControlItem? controlItem;
    switch (type) {
      case 1: // Button
        controlItem = SciButtonControl(
          rect: controlRect,
          text: text,
          isPressed: hilite,
          isFocused: hilite || (state & 0x0008) != 0,
          font: font,
        );
        break;

      case 2: // Text
        final mode = obj.getProp(vm.segManager, selectors.mode).toSint16();
        final align = _sciTextAlign(mode);
        controlItem = SciTextControl(
          rect: controlRect,
          text: text,
          font: font,
          align: align,
        );
        break;

      case 3: // TextEdit
        final maxChars = obj.getProp(vm.segManager, selectors.max).toUint16();
        final cursor = obj.getProp(vm.segManager, selectors.cursor).toUint16();
        controlItem = SciEditControl(
          rect: controlRect,
          text: text,
          cursorPosition: cursor,
          maxChars: maxChars > 0 ? maxChars : 40,
          font: font,
          isFocused: hilite || (state & 0x0008) != 0,
        );
        break;

      case 4: // Icon
        final viewId = obj.getProp(vm.segManager, selectors.view).toUint16();
        final l = obj.getProp(vm.segManager, selectors.loop).toSint16();
        final loop = (l & 0x80) != 0 ? l - 256 : l;
        final c = obj.getProp(vm.segManager, selectors.cel).toSint16();
        final cel = (c & 0x80) != 0 ? c - 256 : c;

        final view = getView(viewId);

        controlItem = SciIconControl(
          rect: controlRect,
          view: view,
          loopNumber: loop >= 0 ? loop : 0,
          celNumber: cel >= 0 ? cel : 0,
        );
        break;

      default:
        break;
    }

    if (controlItem != null) {
      windowManager.setControl(
        controlRefOffset: controlReg.offset,
        controlItem: controlItem,
      );
      onWindowsChanged?.call();
    }
  }

  SciReg _kEditControl(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return SciReg.nullReg;
    final controlReg = argv[0];
    final eventReg = argv[1];

    final controlObj = vm.segManager.getObject(controlReg);
    final eventObj = vm.segManager.getObject(eventReg);
    if (controlObj == null || eventObj == null) return SciReg.nullReg;

    final type = controlObj.getProp(vm.segManager, selectors.type).toSint16();
    if (type != 3) return SciReg.nullReg;

    var cursor = controlObj.getProp(vm.segManager, selectors.cursor).toUint16();
    final maxChars = controlObj.getProp(vm.segManager, selectors.max).toUint16();
    final textRef = controlObj.getProp(vm.segManager, selectors.text);
    if (textRef.isNull) return SciReg.nullReg;

    var text = vm.segManager.getString(textRef);

    final eventType = eventObj.getProp(vm.segManager, selectors.type).toUint16();
    final message = eventObj.getProp(vm.segManager, selectors.message).toUint16();

    if (eventType == SciEventType.keyDown) {
      if (message == 8 || message == 0x0008) {
        if (cursor > 0 && text.isNotEmpty) {
          text = text.substring(0, cursor - 1) + text.substring(cursor);
          cursor--;
        }
      } else if (message == 0x007F) {
        if (cursor < text.length) {
          text = text.substring(0, cursor) + text.substring(cursor + 1);
        }
      } else if (message == 0x4700) {
        cursor = 0;
      } else if (message == 0x4F00) {
        cursor = text.length;
      } else if (message == 0x4B00) {
        if (cursor > 0) cursor--;
      } else if (message == 0x4D00) {
        if (cursor < text.length) cursor++;
      } else if (message >= 32 && message <= 255 && (maxChars == 0 || text.length < maxChars)) {
        final ch = String.fromCharCode(message);
        text = text.substring(0, cursor) + ch + text.substring(cursor);
        cursor++;
      }

      controlObj.setProp(vm.segManager, selectors.cursor, SciReg.fromInt(cursor));
      vm.segManager.writeString(textRef, text, stack: vm.stack);
      _genericDrawControl(vm, controlReg, hilite: true);
    }

    return SciReg.nullReg;
  }

  String _lookupText(int resId, int index) {
    if (volumeManager == null) return '';
    try {
      final bytes = volumeManager!.getResource(SciResourceType.text, resId);
      var currentIndex = 0;
      var start = 0;
      for (var i = 0; i < bytes.length; i++) {
        if (bytes[i] == 0) {
          if (currentIndex == index) {
            return String.fromCharCodes(bytes.sublist(start, i));
          }
          currentIndex++;
          start = i + 1;
        }
      }
    } catch (_) {}
    return '';
  }

  SciReg _kDisplay(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return const SciReg.fromInt(0);

    final textp = argv[0];
    String text = '';
    var argOffset = 1;

    if (textp.segment != 0) {
      text = vm.segManager.getString(textp);
    } else if (textp.offset >= 100 && textp.offset <= 122) {
      text = '';
      argOffset = 0;
    } else if (argc > 1 && argv[1].offset >= 100 && argv[1].offset <= 122) {
      text = '';
      argOffset = 1;
    } else {
      final index = argc > 1 ? argv[1].toUint16() : 0;
      text = _lookupText(textp.offset, index);
      argOffset = 2;
    }

    var x = 0;
    var y = 0;
    var mode = 0;
    var colorPen = 0;
    var colorBack = -1;
    var fontId = 0;
    var width = -1;
    var saveUnder = false;

    var i = argOffset;
    while (i < argc) {
      final code = argv[i].toUint16();
      i++;
      switch (code) {
        case 100: // p_at
          if (i + 1 < argc) {
            x = argv[i].toSint16();
            y = argv[i + 1].toSint16();
            i += 2;
          }
          break;
        case 101: // p_mode
          if (i < argc) {
            mode = argv[i].toSint16();
            i++;
          }
          break;
        case 102: // p_color
          if (i < argc) {
            colorPen = argv[i].toUint16();
            i++;
          }
          break;
        case 103: // p_back
          if (i < argc) {
            colorBack = argv[i].toUint16();
            i++;
          }
          break;
        case 105: // p_font
          if (i < argc) {
            fontId = argv[i].toUint16();
            i++;
          }
          break;
        case 106: // p_width
          if (i < argc) {
            width = argv[i].toSint16();
            i++;
          }
          break;
        case 107: // p_save
          saveUnder = true;
          break;
        case 108: // p_restore
          if (i < argc) {
            final handle = argv[i].toUint16();
            windowManager.restoreDisplay(handle);
            onWindowsChanged?.call();
            i++;
            return const SciReg.fromInt(0);
          }
          break;
        default:
          break;
      }
    }

    final font = getFont(fontId);
    final align = _sciTextAlign(mode);

    // ScummVM GfxText16::Size: maxWidth < 0 forces a single line. p_width
    // omitted leaves width at -1. 0 means wrap at 192.
    final fontH = font?.fontHeight ?? 8;
    final List<String> lines;
    final int boxWidth;
    if (width < 0) {
      lines = text.split('\n');
      var widest = 0;
      for (final line in lines) {
        final w = font != null ? font.measureTextWidth(line) : line.length * 8;
        if (w > widest) widest = w;
      }
      boxWidth = widest;
    } else {
      final wrapWidth = width > 0 ? width : 192;
      lines = wrapText(text, font, wrapWidth);
      if (width > 0) {
        boxWidth = width;
      } else {
        var widest = 0;
        for (final line in lines) {
          final w = font != null ? font.measureTextWidth(line) : line.length * 8;
          if (w > widest) widest = w;
        }
        boxWidth = min(wrapWidth, widest);
      }
    }
    final textHeight = max(fontH, lines.length * fontH);

    // Picture-port text is port-local. The canvas is 320×200 screen space, and
    // ScummVM draws at `port.top + curTop` (pic origin is normally 10).
    var drawX = x;
    var drawY = y;
    if (windowManager.currentPort.id == SciWindowManager.picWindId) {
      drawX += picPortLeft;
      drawY += picPortTop;
    }

    final controlItem = SciTextControl(
      rect: ui.Rect.fromLTWH(
        drawX.toDouble(),
        drawY.toDouble(),
        boxWidth.toDouble(),
        textHeight.toDouble(),
      ),
      text: text,
      colorPen: colorPen,
      colorBack: colorBack >= 0 && colorBack <= 15 ? colorBack : null,
      font: font,
      align: align,
    );

    final handle = windowManager.addDisplay(controlItem, saveUnder: saveUnder);
    onWindowsChanged?.call();
    return SciReg.fromInt(handle);
  }

  // --- Parser & Events ---

  SciReg _kGetEvent(SciVM vm, int argc, List<SciReg> argv) {
    // SCI0 does not poll UpdateCues; Sierra (and ScummVM) pump signals here.
    updateSci0Cues(vm);

    if (argc < 2) return const SciReg.fromInt(0);
    final mask = argv[0].toUint16();
    final eventObj = vm.segManager.getObject(argv[1]);
    if (eventObj == null) return const SciReg.fromInt(0);

    eventObj.setProp(vm.segManager, selectors.x, SciReg.fromInt(mouseX));
    eventObj.setProp(vm.segManager, selectors.y, SciReg.fromInt(mouseY));
    if (selectors.claimed >= 0) {
      eventObj.setProp(vm.segManager, selectors.claimed, const SciReg.fromInt(0));
    }

    int foundIdx = -1;
    for (int i = 0; i < eventQueue.length; i++) {
      if ((eventQueue[i].type & mask) != 0) {
        foundIdx = i;
        break;
      }
    }

    final typeSel = selectors.type >= 0 ? selectors.type : (vm.selectors.findSelector('type') ?? 83);
    final messageSel = selectors.message >= 0 ? selectors.message : (vm.selectors.findSelector('message') ?? 84);
    final modifiersSel = selectors.modifiers >= 0 ? selectors.modifiers : (vm.selectors.findSelector('modifiers') ?? 85);

    getEventCallCount++;
    if (foundIdx >= 0) {
      getEventCallCount = 0;
      final ev = eventQueue.removeAt(foundIdx);
      eventObj.setProp(vm.segManager, typeSel, SciReg.fromInt(ev.type));
      eventObj.setProp(vm.segManager, messageSel, SciReg.fromInt(ev.message));
      eventObj.setProp(vm.segManager, modifiersSel, SciReg.fromInt(ev.modifiers));
      eventObj.setProp(vm.segManager, selectors.x, SciReg.fromInt(ev.x));
      eventObj.setProp(vm.segManager, selectors.y, SciReg.fromInt(ev.y));
      return const SciReg.fromInt(1);
    } else {
      eventObj.setProp(vm.segManager, typeSel, const SciReg.fromInt(0));
      eventObj.setProp(vm.segManager, messageSel, const SciReg.fromInt(0));
      eventObj.setProp(vm.segManager, modifiersSel, const SciReg.fromInt(0));
      if (getEventCallCount > 2) {
        vm.yieldRequested = true;
      }
      return const SciReg.fromInt(0);
    }
  }

  // --- Menu & Status (Stage 11) ---

  SciReg _kDrawMenuBar(SciVM vm, int argc, List<SciReg> argv) {
    final show = argc >= 1 && !argv[0].isNull && argv[0].toSint16() != 0;
    menuBar.visible = show;
    // Titles take the strip back (ScummVM `drawBar` fills over the status);
    // hiding blanks it (ScummVM erases via an empty `DrawStatus`).
    menuBar.statusActive = false;
    if (!show) menuBar.statusText = '';
    if (show) menuBar.openMenuId = null;
    onWindowsChanged?.call();
    return vm.r_acc;
  }

  SciReg _kAddMenu(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return vm.r_acc;
    final title = vm.segManager.getString(argv[0]);
    final content = vm.segManager.getString(argv[1]);
    menuBar.addMenu(title, content);
    onWindowsChanged?.call();
    return vm.r_acc;
  }

  SciReg _kSetMenu(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 3) return vm.r_acc;
    final packed = argv[0].toUint16();
    final item = menuBar.itemAt(packed >> 8, packed & 0xFF);
    if (item == null) return vm.r_acc;
    for (var i = 1; i + 1 < argc; i += 2) {
      final attr = argv[i].toUint16();
      final value = argv[i + 1];
      switch (attr) {
        case 112: // SCI_MENU_ATTRIBUTE_ENABLED (0x70)
        case 30: // enabled fallback
          item.enabled = value.toSint16() != 0;
          break;
        case 31: // checked
          item.checked = value.toSint16() != 0;
          break;
        case 110: // SCI_MENU_ATTRIBUTE_TEXT (0x6e)
        case 32: // text fallback
          final newText = value.isPointer
              ? vm.segManager.getString(value)
              : value.toUint16().toString();
          item.label = newText;
          if (SciMenuBar.isSeparatorLabel(newText)) {
            item.isSeparator = true;
          }
          break;
        case 111: // SCI_MENU_ATTRIBUTE_KEYPRESS (0x6f)
          item.keyPress = value.toUint16();
          item.keyModifier = 0;
          break;
        case 113: // SCI_MENU_ATTRIBUTE_TAG (0x71)
          item.tag = value.toUint16();
          break;
        case 109: // SCI_MENU_ATTRIBUTE_SAID (0x6d)
          item.said = value;
          break;
      }
    }
    onWindowsChanged?.call();
    return vm.r_acc;
  }

  SciReg _kGetMenu(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return const SciReg.fromInt(0);
    final packed = argv[0].toUint16();
    final item = menuBar.itemAt(packed >> 8, packed & 0xFF);
    if (item == null) return const SciReg.fromInt(0);
    switch (argv[1].toUint16()) {
      case 112:
      case 30:
        return SciReg.fromInt(item.enabled ? 1 : 0);
      case 31:
        return SciReg.fromInt(item.checked ? 1 : 0);
      case 111:
        return SciReg.fromInt(item.keyPress);
      case 113:
        return SciReg.fromInt(item.tag);
      case 109:
        return item.said ?? const SciReg.fromInt(0);
      default:
        return const SciReg.fromInt(0);
    }
  }

  SciReg _kMenuSelect(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1 || !menuBar.visible || menuBar.menus.isEmpty) {
      return const SciReg.fromInt(0);
    }
    final font = getFont(0);
    final claimedSel = selectors.claimed >= 0
        ? selectors.claimed
        : (selectors.findSelector('claimed') ?? -1);
    if (menuBar.openMenuId == null) {
      final ev = vm.segManager.getObject(argv[0]);
      final type = ev?.getProp(vm.segManager, selectors.type).toUint16() ?? 0;
      final msg = ev?.getProp(vm.segManager, selectors.message).toUint16() ?? 0;
      final mod = ev?.getProp(vm.segManager, selectors.modifiers).toUint16() ?? 0;
      final x = ev?.getProp(vm.segManager, selectors.x).toSint16() ?? 0;
      final y = ev?.getProp(vm.segManager, selectors.y).toSint16() ?? 0;

      var menuId = 0;
      if (type == SciEventType.mousePress) {
        if (y < 10) {
          menuId = menuBar.menuIdAt(x, y, font);
          if (menuId == 0 && menuBar.menus.isNotEmpty) {
            menuId = 1;
          }
        }
      } else if (type == SciEventType.keyDown && (msg == 27 || msg == 0x1b)) {
        menuId = 1;
      }
      noteMenuEvent(
          'MenuSelect fresh type=$type msg=$msg x=$x y=$y -> menu $menuId');

      if (menuId != 0) {
        if (claimedSel >= 0) {
          ev?.setProp(vm.segManager, claimedSel, const SciReg.fromInt(1));
        }
        menuBar.openMenu(menuId);
        onWindowsChanged?.call();
      } else if (type == SciEventType.keyDown) {
        final match = menuBar.findItemMatchingKey(msg, mod);
        if (match != null) {
          if (claimedSel >= 0) {
            ev?.setProp(vm.segManager, claimedSel, const SciReg.fromInt(1));
          }
          noteMenuEvent(
              'MenuSelect hotkey matched msg=0x${msg.toRadixString(16)} mod=$mod -> menu ${match.$1} item ${match.$2}');
          return SciReg.fromInt((match.$1 << 8) | match.$2);
        }
        return const SciReg.fromInt(0);
      } else {
        return const SciReg.fromInt(0);
      }
    }

    final result = _menuSelectConsumeQueue(font);
    if (result != null) {
      noteMenuEvent('MenuSelect done open=${menuBar.openMenuId} -> $result');
      menuBar.closeMenu();
      onWindowsChanged?.call();
      if (claimedSel >= 0 && argc >= 1) {
        final ev = vm.segManager.getObject(argv[0]);
        ev?.setProp(vm.segManager, claimedSel, const SciReg.fromInt(1));
      }
      return SciReg.fromInt(result);
    }

    suspendCallk = true;
    vm.yieldRequested = true;
    onWindowsChanged?.call();
    return const SciReg.fromInt(0);
  }

  int? _menuSelectConsumeQueue(SierraFont? font) {
    while (eventQueue.isNotEmpty) {
      final ev = eventQueue.removeAt(0);
      final picked = _menuSelectHandleEvent(ev, font);
      if (picked != null) return picked;
    }
    return null;
  }

  /// `null` = keep waiting; `0` = cancel; `>0` = packed menu/item id.
  int? _menuSelectHandleEvent(SciInputEvent ev, SierraFont? font) {
    final openId = menuBar.openMenuId;
    if (openId == null) return 0;
    if (ev.type == SciEventType.keyDown) {
      switch (ev.message) {
        case 27:
          return 0;
        case 13:
          return menuBar.packedSelection(openId, menuBar.highlightedItemId) ?? 0;
        case 0x4800: // up
          menuBar.moveHighlight(-1);
          return null;
        case 0x5000: // down
          menuBar.moveHighlight(1);
          return null;
        case 0x4B00: // left
          menuBar.openMenu(openId > 1 ? openId - 1 : menuBar.menus.length);
          return null;
        case 0x4D00: // right
          menuBar.openMenu(openId < menuBar.menus.length ? openId + 1 : 1);
          return null;
        default:
          final match = menuBar.findItemMatchingKey(ev.message, ev.modifiers);
          if (match != null) {
            return (match.$1 << 8) | match.$2;
          }
      }
      return null;
    }
    if (ev.type == SciEventType.mousePress) {
      final onTitle = menuBar.menuIdAt(ev.x, ev.y, font);
      if (onTitle != 0) {
        noteMenuEvent(
            'MenuSelect switch ${menuBar.openMenuId} -> $onTitle at ${ev.x},${ev.y}');
        menuBar.openMenu(onTitle);
        return null;
      }
      final itemId = menuBar.itemIdAt(ev.x, ev.y, font);
      if (itemId != 0) {
        return menuBar.packedSelection(openId, itemId) ?? 0;
      }
      return 0;
    }
    return null;
  }

  SciReg _kDrawStatus(SciVM vm, int argc, List<SciReg> argv) {
    if (argc >= 1 && !argv[0].isNull) {
      final text = vm.segManager.getString(argv[0]);
      currentStatusLine = text;
      menuBar.statusText = text;
      // Status text paints over the menu titles on the shared 10px strip.
      menuBar.statusActive = true;
      if (argc >= 2) menuBar.statusPen = argv[1].toSint16();
      if (argc >= 3) menuBar.statusBack = argv[2].toSint16();
      onDrawStatus?.call(text);
      onWindowsChanged?.call();
    }
    return vm.r_acc;
  }

  SciReg _kSetCursor(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return vm.r_acc;
    var cursorId = argv[0].toSint16();
    if (argc >= 4) {
      mouseX = argv[2].toSint16();
      mouseY = argv[3].toSint16();
    }
    if (argc >= 2 && argv[1].toSint16() == 0) {
      cursorId = -1;
    }
    if (cursorId < 0) {
      cursorVisible = false;
      onWindowsChanged?.call();
      return vm.r_acc;
    }
    currentCursor = _loadCursor(cursorId);
    cursorVisible = currentCursor != null;
    onWindowsChanged?.call();
    return vm.r_acc;
  }

  SierraCursor? _loadCursor(int id) {
    if (_cursorCache.containsKey(id)) return _cursorCache[id];
    if (volumeManager == null) return null;
    try {
      final bytes = volumeManager!.getResource(SciResourceType.cursor, id);
      final c = SciCursorParser.parse(bytes, cursorNumber: id, isSci0: true);
      _cursorCache[id] = c;
      return c;
    } catch (_) {
      return null;
    }
  }

  SciReg _kGraph(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return const SciReg.fromInt(0);
    final sub = argv[0].toUint16();
    switch (sub) {
      case 2: // GraphGetColorCount / GDetect (returns adapter color count, 16 for EGA)
        return const SciReg.fromInt(16);
      case 4: // DrawLine  y0 x0 y1 x1 color [pri] [control]
        if (argc < 6) return vm.r_acc;
        windowManager.addDisplay(
          SciLineControl(
            p0: ui.Offset(argv[2].toSint16().toDouble(), argv[1].toSint16().toDouble()),
            p1: ui.Offset(argv[4].toSint16().toDouble(), argv[3].toSint16().toDouble()),
            color: argv[5].toSint16().clamp(0, 15),
          ),
        );
        onWindowsChanged?.call();
        return vm.r_acc;
      case 7: // SaveBox
        if (argc < 5) return const SciReg.fromInt(0);
        final rect = ui.Rect.fromLTRB(
          argv[2].toSint16().toDouble(),
          argv[1].toSint16().toDouble(),
          argv[4].toSint16().toDouble(),
          argv[3].toSint16().toDouble(),
        );
        final handle = windowManager.saveBox(rect);
        return SciReg.fromInt(handle);
      case 8: // RestoreBox
        if (argc >= 2) {
          windowManager.restoreBox(argv[1].toUint16());
          onWindowsChanged?.call();
        }
        return vm.r_acc;
      case 9: // FillBoxBackground
      case 10: // FillBoxForeground
      case 11: // FillBoxAny
        if (argc < 5) return vm.r_acc;
        final color = sub == 9
            ? 15
            : (sub == 10
                ? 0
                : (argc > 6
                    ? (argv[6].toSint16() & 0x0F)
                    : (argc > 5 ? (argv[5].toSint16() & 0x0F) : 0)));
        windowManager.addDisplay(
          SciFillControl(
            rect: ui.Rect.fromLTRB(
              argv[2].toSint16().toDouble(),
              argv[1].toSint16().toDouble(),
              argv[4].toSint16().toDouble(),
              argv[3].toSint16().toDouble(),
            ),
            color: color.clamp(0, 15),
          ),
        );
        onWindowsChanged?.call();
        return vm.r_acc;
      case 12: // UpdateBox
      case 13: // RedrawBox
        onWindowsChanged?.call();
        return vm.r_acc;
      case 14: // AdjustPriority
        if (argc >= 3) {
          initPriorityBands(
            top: argv[1].toUint16(),
            bottom: argv[2].toUint16(),
          );
        }
        return vm.r_acc;
      default:
        return vm.r_acc;
    }
  }

  // --- Parser & Vocabulary (Stage 11) ---

  SciReg _kParse(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return const SciReg.fromInt(0);
    final strPtr = argv[0];
    final evPtr = argv[1];
    parserEvent = evPtr;
    parserIsValid = false;

    final evObj = vm.segManager.lookupObject(evPtr);
    final inputStr = vm.segManager.getString(strPtr);
    lastParsedRaw = inputStr;
    lastParsedWords.clear();
    lastUnknownWord = null;

    final tokens = _splitInputTokens(inputStr);
    if (tokens.isEmpty) {
      evObj?.setProp(vm.segManager, selectors.claimed, const SciReg.fromInt(1));
      return const SciReg.fromInt(0);
    }

    if (vocab == null || vocab!.isEmpty) {
      evObj?.setProp(vm.segManager, selectors.claimed, const SciReg.fromInt(1));
      _invokeSyntaxFail(vm, strPtr);
      return const SciReg.fromInt(1);
    }

    for (final token in tokens) {
      final candidates = vocab?.lookup(token);
      if (candidates == null || candidates.isEmpty) {
        lastUnknownWord = token;
        evObj?.setProp(vm.segManager, selectors.claimed, const SciReg.fromInt(1));
        _invokeWordFail(vm, strPtr, token);
        // Sierra returns TRUE after wordFail so the caller knows Parse ran.
        return const SciReg.fromInt(1);
      }
      lastParsedWords.add(candidates.first);
    }

    // VOCAB.900 GNF tree building is not ported yet; known tokens count as
    // syntactically valid so Said can run. See doc/sci0_deferred_cleanup.md.
    parserIsValid = true;
    evObj?.setProp(vm.segManager, selectors.claimed, const SciReg.fromInt(0));
    return const SciReg.fromInt(1);
  }

  List<String> _splitInputTokens(String input) {
    return input
        .toLowerCase()
        .replaceAll(RegExp(r"[^a-z0-9\s']"), ' ')
        .split(RegExp(r'\s+'))
        .where((s) => s.isNotEmpty)
        .toList();
  }

  void _invokeWordFail(SciVM vm, SciReg strReg, String unknownWord) {
    if (vm.segManager.globals.length <= SciGlobals.game || selectors.wordFail < 0) return;
    final theGame = vm.segManager.globals[SciGlobals.game];
    if (theGame.isNull) return;
    final unknownReg = vm.segManager.allocString(unknownWord);
    try {
      vm.sendSelector(theGame, selectors.wordFail, [unknownReg, strReg]);
    } catch (_) {
    } finally {
      vm.segManager.freeHunk(unknownReg);
    }
  }

  void _invokeSyntaxFail(SciVM vm, SciReg strReg) {
    if (vm.segManager.globals.length <= SciGlobals.game || selectors.syntaxFail < 0) return;
    final theGame = vm.segManager.globals[SciGlobals.game];
    if (theGame.isNull) return;
    try {
      vm.sendSelector(theGame, selectors.syntaxFail, [strReg]);
    } catch (_) {}
  }

  SciReg _kSaid(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return const SciReg.fromInt(0);
    if (!parserIsValid) return const SciReg.fromInt(0);
    final specPtr = argv[0];
    final bytes = vm.segManager.bytesFor(specPtr);
    if (bytes == null) return const SciReg.fromInt(0);
    final offset = vm.segManager.byteIndexFor(specPtr);
    final spec = SciSaidSpec.fromBytes(bytes, offset);

    activeCycleSaidSpecs.add(spec);

    if (parserEvent == null || parserEvent!.isNull) {
      return const SciReg.fromInt(0);
    }
    final evObj = vm.segManager.lookupObject(parserEvent!);
    if (evObj == null) return const SciReg.fromInt(0);

    final claimedReg = evObj.getProp(vm.segManager, selectors.claimed);
    if (claimedReg.toUint16() != 0) {
      return const SciReg.fromInt(0);
    }

    final matched = SciSaidMatcher.match(
      spec,
      lastParsedWords,
      vocab: vocab,
      rawInput: lastParsedRaw,
    );

    if (matched) {
      if (!spec.isNonClaiming) {
        evObj.setProp(vm.segManager, selectors.claimed, const SciReg.fromInt(1));
      }
      return const SciReg.fromInt(1);
    }

    return const SciReg.fromInt(0);
  }

  SciReg _kSetSynonyms(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1 || vocab == null) return vm.r_acc;
    final target = argv[0];
    final obj = vm.segManager.lookupObject(target);
    if (obj == null) return vm.r_acc;

    // Case 1: object is a Collection with elements
    final elemReg = obj.getProp(vm.segManager, selectors.elements);
    if (!elemReg.isNull) {
      final list = vm.segManager.lookupList(elemReg);
      if (list != null) {
        final elements = vm.segManager.listElements(list);
        for (final el in elements) {
          _applyScriptSynonyms(vm, el);
        }
      }
    }
    // Case 2: object is directly a room/region with a script number
    _applyScriptSynonyms(vm, target);

    return vm.r_acc;
  }

  void _applyScriptSynonyms(SciVM vm, SciReg objReg) {
    final o = vm.segManager.lookupObject(objReg);
    if (o == null) return;
    final numReg = o.getProp(vm.segManager, selectors.number);
    final scriptNr = numReg.toSint16();
    if (scriptNr <= 0) return;
    final seg = vm.segManager.scriptToSegment[scriptNr];
    if (seg == null) return;
    final script = vm.segManager.loadedScripts[seg];
    if (script == null || script.synonyms.isEmpty) return;
    for (int i = 0; i < script.synonyms.length - 1; i += 2) {
      vocab?.setSynonym(script.synonyms[i], script.synonyms[i + 1]);
    }
  }

  SciReg _kHaveMouse(SciVM vm, int argc, List<SciReg> argv) => const SciReg.fromInt(1);

  // --- Lists & Nodes ---

  SciReg _kNewList(SciVM vm, int argc, List<SciReg> argv) => vm.segManager.newList();
  SciReg _kDisposeList(SciVM vm, int argc, List<SciReg> argv) {
    if (argc >= 1) vm.segManager.disposeList(argv[0]);
    return SciReg.nullReg;
  }

  SciReg _kNewNode(SciVM vm, int argc, List<SciReg> argv) {
    final val = argc >= 1 ? argv[0] : SciReg.nullReg;
    final key = argc >= 2 ? argv[1] : SciReg.nullReg;
    return vm.segManager.newNode(val, key);
  }

  SciReg _kFirstNode(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return SciReg.nullReg;
    return vm.segManager.firstNode(argv[0]);
  }

  SciReg _kLastNode(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return SciReg.nullReg;
    return vm.segManager.lastNode(argv[0]);
  }

  SciReg _kEmptyList(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1 || argv[0].isNull) return SciReg.nullReg;
    return SciReg.fromInt(vm.segManager.isListEmpty(argv[0]) ? 1 : 0);
  }

  SciReg _kNextNode(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return SciReg.nullReg;
    return vm.segManager.nextNode(argv[0]);
  }

  SciReg _kPrevNode(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return SciReg.nullReg;
    return vm.segManager.prevNode(argv[0]);
  }

  SciReg _kNodeValue(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return SciReg.nullReg;
    return vm.segManager.nodeValue(argv[0]);
  }

  SciReg _kAddAfter(SciVM vm, int argc, List<SciReg> argv) {
    if (argc >= 3) vm.segManager.addAfter(argv[0], argv[1], argv[2]);
    if (argc >= 4) {
      final node = vm.segManager.nodes[argv[2].offset];
      if (node != null) node.key = argv[3];
    }
    return vm.acc;
  }

  SciReg _kAddToFront(SciVM vm, int argc, List<SciReg> argv) {
    if (argc >= 2) vm.segManager.addToFront(argv[0], argv[1]);
    return SciReg.nullReg;
  }

  SciReg _kAddToEnd(SciVM vm, int argc, List<SciReg> argv) {
    if (argc >= 2) vm.segManager.addToEnd(argv[0], argv[1]);
    return SciReg.nullReg;
  }

  SciReg _kFindKey(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return SciReg.nullReg;
    return vm.segManager.findKey(argv[0], argv[1]);
  }

  SciReg _kDeleteKey(SciVM vm, int argc, List<SciReg> argv) {
    if (argc >= 2) vm.segManager.deleteKey(argv[0], argv[1]);
    return SciReg.nullReg;
  }

  // --- Math & Timing ---

  SciReg _kRandom(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return const SciReg.fromInt(0);
    final minVal = argv[0].toSint16();
    final maxVal = argv[1].toSint16();
    if (minVal >= maxVal) return SciReg.fromInt(minVal);
    final val = minVal + _random.nextInt(maxVal - minVal + 1);
    return SciReg.fromInt(val);
  }

  SciReg _kAbs(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return const SciReg.fromInt(0);
    return SciReg.fromInt(argv[0].toSint16().abs());
  }

  SciReg _kSqrt(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return const SciReg.fromInt(0);
    final v = argv[0].toSint16();
    return SciReg.fromInt(v > 0 ? sqrt(v).toInt() : 0);
  }

  SciReg _kGetAngle(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 4) return const SciReg.fromInt(0);
    final x1 = argv[0].toSint16();
    final y1 = argv[1].toSint16();
    final x2 = argv[2].toSint16();
    final y2 = argv[3].toSint16();
    final dx = x2 - x1;
    final dy = y2 - y1;
    var angle = (atan2(dx, -dy) * 180 / pi).round();
    if (angle < 0) angle += 360;
    return SciReg.fromInt(angle % 360);
  }

  SciReg _kGetDistance(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 4) return const SciReg.fromInt(0);
    final x1 = argv[0].toSint16();
    final y1 = argv[1].toSint16();
    final x2 = argv[2].toSint16();
    final y2 = argv[3].toSint16();
    final dx = x1 - x2;
    final dy = y1 - y2;
    return SciReg.fromInt(sqrt(dx * dx + dy * dy).round());
  }

  /// 60 Hz PIT, stepped by the host (DOSBox-style), not by patching scripts.
  ///
  /// ScummVM disables SCI0 speed tests in script (PQ2 rm99:doit writes
  /// `$7fff` to g110 and restores gSpeed to 6). We instead run about as many
  /// `doit`s per second as an AT (~60) and let the original test measure them.
  /// [currentSciTicks] is `max(host-stepped, wall)` so unit tests that only
  /// `Future.delayed` still see time move, and `tick()`-only tests do too.
  int _sciTicks = 0;
  int lastWaitTime = 0;
  int getTimeStreak = 0;
  final Stopwatch _playTimeStopwatch = Stopwatch()..start();

  /// Advance the PIT by `60 / hostHz` ticks (3 at 20 Hz). One host tick is
  /// one AT-class time slice: the speed test counts `doit`s in a 60-tick
  /// window and lands around 40–80, not 20 000.
  void advanceSciClock({required double hostHz}) {
    final hz = hostHz <= 0 ? 20.0 : hostHz;
    _sciTicks += max(1, (60.0 / hz).round());
  }

  int get currentSciTicks {
    final wall = (_playTimeStopwatch.elapsedMilliseconds * 60) ~/ 1000;
    return _sciTicks > wall ? _sciTicks : wall;
  }
  set currentSciTicks(int val) => _sciTicks = val;

  SciReg _kWait(SciVM vm, int argc, List<SciReg> argv) {
    final ticks = argc >= 1 ? argv[0].toUint16() : 0;
    lastWaitTicks = ticks;
    waitingForPit = false;
    getTimeStreak = 0;
    final now = currentSciTicks;
    final elapsed = now - lastWaitTime;
    lastWaitTime = now;
    return SciReg.fromInt((elapsed < 0 ? 0 : elapsed) & 0xFFFF);
  }

  SciReg _kGetTime(SciVM vm, int argc, List<SciReg> argv) {
    final mode = argc >= 1 ? argv[0].toUint16() : 0;
    switch (mode) {
      case 0: // KGETTIME_TICKS (approx 60 Hz)
        return _ticksGetTime(vm);
      case 1: // KGETTIME_TIME_12HOUR: (hour << 12) | (min << 6) | sec
        final now = DateTime.now();
        final hour = (now.hour % 12 == 0) ? 12 : (now.hour % 12);
        return SciReg.fromInt(((hour << 12) | (now.minute << 6) | now.second) & 0xFFFF);
      case 2: // KGETTIME_TIME_24HOUR: (hour << 11) | (min << 5) | (sec >> 1)
        final now = DateTime.now();
        return SciReg.fromInt(((now.hour << 11) | (now.minute << 5) | (now.second >> 1)) & 0xFFFF);
      case 3: // KGETTIME_DATE: (year << 9) | (month << 5) | day
        final now = DateTime.now();
        final year = (now.year >= 1980 ? now.year - 1980 : 8) & 0x7F;
        return SciReg.fromInt(((year << 9) | (now.month << 5) | now.day) & 0xFFFF);
      default:
        return _ticksGetTime(vm);
    }
  }

  SciReg _ticksGetTime(SciVM vm) {
    getTimeStreak++;
    if (getTimeStreak > 2) {
      _sciTicks++;
      getTimeStreak = 0;
    }
    return SciReg.fromInt(currentSciTicks & 0x7FFF);
  }

  // SCI0 DoSound subops (kernel_tables.h SIG_SOUNDSCI0).
  static const int _sndInit = 0;
  static const int _sndPlay = 1;
  static const int _sndDispose = 3;
  static const int _sndMute = 4;
  static const int _sndStop = 5;
  static const int _sndPause = 6;
  static const int _sndMasterVolume = 8;
  static const int _sndUpdate = 9;
  static const int _sndFade = 10;
  static const int _sndPolyphony = 11;
  static const int _sndStopAll = 12;

  SciReg _kDoSound(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return vm.acc;
    final sub = argv[0].toUint16();
    final rest = argc > 1 ? argv.sublist(1) : const <SciReg>[];
    switch (sub) {
      case _sndInit:
        if (rest.isNotEmpty) _soundInit(vm, rest[0]);
        return vm.acc;
      case _sndPlay:
        if (rest.isNotEmpty) _soundPlay(vm, rest[0]);
        return vm.acc;
      case _sndDispose:
        if (rest.isNotEmpty) _soundStop(vm, rest[0], dispose: true);
        return vm.acc;
      case _sndMute:
        final prev = _soundMuted ? 0 : 1;
        if (rest.isNotEmpty) {
          _soundMuted = rest[0].toUint16() == 0;
          if (_soundMuted) {
            soundPlayer?.mute();
          } else {
            soundPlayer?.unmute();
          }
        }
        return SciReg.fromInt(prev);
      case _sndStop:
        if (rest.isNotEmpty) _soundStop(vm, rest[0]);
        return vm.acc;
      case _sndPause:
        if (rest.isNotEmpty) {
          final paused = rest[0].toUint16() != 0;
          if (paused) {
            soundPlayer?.pause();
          } else {
            soundPlayer?.resume();
          }
          for (final slot in _soundSlots.values) {
            if (paused && slot.status == SciSoundStatus.playing) {
              slot.status = SciSoundStatus.paused;
            } else if (!paused && slot.status == SciSoundStatus.paused) {
              slot.status = SciSoundStatus.playing;
            }
            _writeSoundProp(vm, slot.obj, 'state', slot.status);
          }
        }
        return vm.acc;
      case _sndMasterVolume:
        final prev = _masterVolume;
        if (rest.isNotEmpty) {
          _masterVolume = rest[0].toSint16().clamp(0, 15);
          final adLib = _activeAdLibSource;
          final sample = _activeSampleSource;
          final mt32 = _activeMt32Source;
          if (adLib != null) {
            // SCI master volume is applied inside the AdLib driver;
            // the player-level volume carries the user's own gain.
            adLib.setMasterVolume(_masterVolume);
          } else if (sample != null) {
            // Same redirect invariant as AdLib: the SCI master volume
            // is applied inside the sample source, and the
            // player-level volume keeps carrying the user's own gain.
            sample.setMasterVolume(_masterVolume);
          } else if (mt32 != null) {
            // Same redirect invariant: the SCI master volume moves
            // into the MT-32 source; the player-level volume keeps
            // carrying the user's own gain.
            mt32.setMasterVolume(_masterVolume);
          } else {
            soundPlayer?.setVolume(_masterVolume / 15.0);
          }
        }
        return SciReg.fromInt(prev);
      case _sndUpdate:
        return vm.acc;
      case _sndFade:
        if (rest.isNotEmpty) _soundStop(vm, rest[0]);
        return vm.acc;
      case _sndPolyphony:
        // A YM3812 is a 9-voice device; the legacy translation reports
        // its voice count per sound mode (unchanged).
        // fmPresets is an AGI-only mode: the SCI kernel never holds
        // it, so it falls into the legacy 3-voice branch below.
        final poly = _fmDevice
            ? 9
            : (soundMode == PcmPlaybackMode.ibmPcSingleChannel
                ? 1
                : (soundMode == PcmPlaybackMode.enhanced ? 16 : 3));
        return SciReg.fromInt(poly);
      case _sndStopAll:
        soundPlayer?.stop();
        _activePlayingObj = null;
        _clearActiveAdLibSource();
        for (final obj in _soundSlots.keys.toList()) {
          _soundStop(vm, obj);
        }
        return vm.acc;
      default:
        return vm.acc;
    }
  }

  void _soundInit(SciVM vm, SciReg obj) {
    final number = _readSoundProp(vm, obj, 'number');
    final loop = _readSoundProp(vm, obj, 'loop');
    final priority = _readSoundProp(vm, obj, 'priority');
    final parsed = _loadSound(number);
    _soundSlots[obj] = SciSoundSlot(
      obj: obj,
      resourceId: number,
      status: SciSoundStatus.initialized,
      loop: loop != 0 ? loop : 1,
      priority: priority,
      parsedSound: parsed,
      cues: parsed?.cues ?? const [SciSoundCue(tick: 0, signal: sciSoundFinished)],
    );
    _writeSoundProp(vm, obj, 'state', SciSoundStatus.initialized);
    _writeSoundProp(vm, obj, 'signal', 0);
  }

  void _soundPlay(SciVM vm, SciReg obj) {
    var slot = _soundSlots[obj];
    if (slot == null) {
      _soundInit(vm, obj);
      slot = _soundSlots[obj]!;
    }
    final number = _readSoundProp(vm, obj, 'number');
    if (slot.resourceId != number || slot.parsedSound == null) {
      slot.resourceId = number;
      slot.parsedSound = _loadSound(number);
      slot.cues = slot.parsedSound?.cues ?? const [SciSoundCue(tick: 0, signal: sciSoundFinished)];
    }
    slot.loop = _readSoundProp(vm, obj, 'loop');
    if (slot.loop == 0) slot.loop = 1;
    slot.priority = _readSoundProp(vm, obj, 'priority');
    slot.status = SciSoundStatus.playing;
    slot.startTick = currentSciTicks;
    slot.nextCue = 0;
    slot.signalQueue.clear();

    _writeSoundProp(vm, obj, 'state', SciSoundStatus.playing);
    _writeSoundProp(vm, obj, 'signal', 0);
    _writeSoundReg(vm, obj, 'handle', obj);
    _writeSoundReg(vm, obj, 'nodePtr', obj);

    // Audio output via soundPlayer
    if (slot.parsedSound == null) {
      _noteUnparsedSlot(slot);
    } else if (soundPlayer != null) {
      _activePlayingObj = obj;
      _startSlotAudio(slot);
    }
  }

  /// Records the selected-device fallback reason for a playing slot
  /// whose sound could not be parsed (e.g. an SCI1 resource with only
  /// an MT-32 rendition under an FM device, or a missing resource).
  /// Without this the slot would claim to play while producing
  /// nothing, with no diagnostic (QFG2 sound 700 is the real-world
  /// instance of the MT-32-only case).
  void _noteUnparsedSlot(SciSoundSlot slot) {
    if (_soundMuted) return;
    if (_fmDevice) {
      _adLibFallbackReason =
          'Sound ${slot.resourceId} could not be parsed for FM playback';
    } else if (sciMusicDevice == SciMusicDevice.mt32) {
      _mt32FallbackReason =
          'Sound ${slot.resourceId} could not be parsed for MT-32 playback';
    }
  }

  /// Starts slot audio for [slot] through the selected music device.
  ///
  /// This is the single audio-start path for [_soundPlay] and both
  /// loop-replay branches in [updateSci0Cues]; the legacy branch preserves
  /// the historical behavior exactly (same call, same config, same muted
  /// flag). Device choice happens here, so a device switch only affects
  /// the next sound start, never a playing source.
  ///
  /// Volume resolution: legacy gains multiply — the user's own
  /// [SynthesizerConfig.masterVolume] is applied inside the legacy
  /// renderer, and the SCI master volume (0..15) is applied at the
  /// player level by [_sndMasterVolume]. The AdLib and sample sources
  /// have no user-gain input of their own, so while either plays, the
  /// player-level volume is redirected to the user's gain
  /// ([SynthesizerConfig.masterVolume]) and the SCI master volume moves
  /// into the source via its setMasterVolume: each component applied
  /// exactly once. [_restoreLegacyPlayerVolume] restores the legacy
  /// invariant when that playback ends.
  ///
  /// Muted playback always takes the legacy timer path (inaudible either
  /// way, identical timing) and never touches the AdLib or sample
  /// devices. A muted sample-only sound therefore keeps the legacy
  /// totalTicks-0 timing; only unmuted playback gets the sample's own
  /// duration (below).
  ///
  /// Sample decision (ScummVM's rule: a sample replaces, never mixes
  /// with, the MIDI rendition): when unmuted with a player present, a
  /// track with a playable sample takes the sample path when the
  /// device is Sound Blaster, or under any device when the MIDI
  /// rendition is empty (sample-only sound, e.g. SQ3's "Where am I?" —
  /// otherwise it would be silent). The sample path does not require
  /// the FM bank, so a missing bank cannot silence it. Mixed sounds
  /// under AdLib/legacy keep their current rendition.
  void _startSlotAudio(SciSoundSlot slot) {
    final player = soundPlayer;
    if (player == null) return;
    final parsed = slot.parsedSound;
    if (parsed == null) {
      _noteUnparsedSlot(slot);
      return;
    }
    final track = parsed.track;
    final sample = track?.sample;
    if (!_soundMuted &&
        sample != null &&
        sample.isPlayable &&
        (sciMusicDevice == SciMusicDevice.soundBlaster ||
            !(track!.hasAudibleNotes))) {
      _clearActiveAdLibSource();
      final source = SciDigitalSamplePcmSource(
        sample,
        outputSampleRate: synthesizerConfig.sampleRate,
        masterVolume: _masterVolume,
      );
      _activeSampleSource = source;
      // Redirect player-level volume to the user's gain; the SCI
      // master component is already inside [source].
      player.setVolume(synthesizerConfig.masterVolume);
      _adLibAppliedUserVolume = true;
      player.playPcmSource(source, totalTicks: sample.durationTicks);
      // The parser's totalTicks still describes the (empty) MIDI
      // stream (0 for sample-only sounds); the slot must instead
      // finish when the sample ends. Derive from parsed.cues so
      // loop replay re-derives the same rewritten cues (idempotent).
      // Callers reset nextCue to 0 before starting, so indexing the
      // rebuilt list from 0 stays correct.
      slot.cues = [
        for (final cue in parsed.cues)
          if (cue.signal != sciSoundFinished && cue.tick <= sample.durationTicks)
            cue,
        SciSoundCue(tick: sample.durationTicks, signal: sciSoundFinished),
      ];
      slot.nextCue = 0;
      return;
    }
    // The sample path was not chosen (always true while muted): the
    // slot cues are exactly the parsed cues. Restoring them here (a
    // no-op on first start) keeps a previous loop's rewritten sample
    // cues from leaking into an FM/legacy replay.
    slot.cues = parsed.cues;
    if (_fmDevice && !_soundMuted && track != null) {
      final load = _ensureAdLibBank();
      final bank = load.bank;
      if (bank != null) {
        // Dispose any previous source first (loop replay recreates it).
        _clearActiveAdLibSource();
        _adLibFallbackReason = null;
        final source = SciAdLibPcmSource(
          track,
          bank,
          outputSampleRate: synthesizerConfig.sampleRate,
          masterVolume: _masterVolume,
          profile: volumeManager?.isEarlySci0 == true
              ? SciAdlibProfile.sci0Early
              : SciAdlibProfile.sci0Late,
          // ScummVM-style dual-OPL2 stereo for game playback (pan CC
          // driven; not OPL3 native panning).
          stereoDualOpl2: true,
          debugOverrides: _sciAdLibDebugOverrides,
        );
        _activeAdLibSource = source;
        // Redirect player-level volume to the user's gain; the SCI
        // master component is already inside [source].
        player.setVolume(synthesizerConfig.masterVolume);
        _adLibAppliedUserVolume = true;
        player.playPcmSource(source, totalTicks: parsed.totalTicks);
        return;
      }
      _adLibFallbackReason = load.reason ?? 'AdLib bank unavailable';
    } else if (_fmDevice && !_soundMuted && track == null) {
      _adLibFallbackReason = 'Parsed sound has no lossless track for AdLib playback';
    }
    // MT-32 branch (M3): SCI0 tracks and SCI1 type-0x0C tracks render
    // through the shared Munt session. Branch order (preserved): the
    // Stage-8 sample branch above runs FIRST and its condition already
    // excludes mt32 for mixed sounds, so a sample-only sound under mt32
    // still plays its sample here. The device never routes through
    // _fmDevice (so polyphony reports like legacy), and any null
    // patch/synth falls through to legacy with the reason already stored
    // by the ensure* calls. SCI1 tracks parsed under another device
    // (device switching is next-sound only) keep their rendition and
    // fall back with an honest reason; sounds loaded under mt32 carry
    // the 0x0C rendition (see [_loadSound]).
    if (sciMusicDevice == SciMusicDevice.mt32 && !_soundMuted) {
      if (track == null) {
        _mt32FallbackReason =
            'Parsed sound has no lossless track for MT-32 playback';
      } else if (track.soundFormat != SciMidiSoundFormat.sci0 &&
          track.sci1TrackType != Sci1TrackType.mt32) {
        _mt32FallbackReason =
            'SCI1 MT-32 track (type 0x0C) not present in this sound';
      } else {
        final patch = _ensureMt32Patch();
        final session =
            patch == null ? null : _ensureMt32Session(patch);
        if (patch != null && session != null) {
          // Dispose any previous source first (loop replay recreates
          // it). The shared session (synth + driver + one dump)
          // survives across sounds within a game.
          _clearActiveAdLibSource();
          _mt32FallbackReason = null;
          final source = SciMt32PcmSource(
            track,
            driver: session.driver,
            synth: session.synth,
            outputSampleRate: synthesizerConfig.sampleRate,
            masterVolume: _masterVolume,
          );
          _activeMt32Source = source;
          // Redirect player-level volume to the user's gain; the SCI
          // master component is already inside [source] (same
          // _adLibAppliedUserVolume invariant as the AdLib branch).
          player.setVolume(synthesizerConfig.masterVolume);
          _adLibAppliedUserVolume = true;
          player.playPcmSource(source, totalTicks: parsed.totalTicks);
          return;
        }
      }
    }
    // Legacy path (also the FM fallback and the muted path).
    _clearActiveAdLibSource();
    player.play(
      parsed.sound,
      config: synthesizerConfig,
      muted: _soundMuted,
    );
  }

  void _soundStop(SciVM vm, SciReg obj, {bool dispose = false}) {
    final slot = _soundSlots[obj];
    if (slot != null) {
      slot.status = SciSoundStatus.stopped;
      slot.nextCue = slot.cues.length;
      slot.signalQueue.clear();
    }
    if (_activePlayingObj == obj) {
      soundPlayer?.stop();
      _activePlayingObj = null;
      _clearActiveAdLibSource();
    }
    _writeSoundProp(vm, obj, 'state', SciSoundStatus.stopped);
    _writeSoundProp(vm, obj, 'signal', sciSoundFinished);
    if (dispose) {
      _soundSlots.remove(obj);
    }
  }

  SciParsedSound? _loadSound(int number) {
    final vol = volumeManager;
    if (vol == null || vol.resourceMap.find(SciResourceType.sound, number) == null) {
      return null;
    }
    final isSci1 = vol.usesPostSci01Compression;
    // SCI1 renditions are device-specific: MT-32-selected sounds
    // load their native 0x0C track; every other device keeps the
    // historical AdLib (type-0) rendition. Device switching is
    // next-sound only, so the device in effect at load time is the
    // one the slot will play under.
    final trackType = sciMusicDevice == SciMusicDevice.mt32
        ? Sci1TrackType.mt32
        : Sci1TrackType.adLib;
    SciParsedSound parseAs(int type) => Sci0SoundParser.parseSound(
          vol.getResource(SciResourceType.sound, number),
          mode: soundMode,
          headerSize: isSci1
              ? null
              : (vol.isEarlySci0
                  ? Sci0SoundParser.headerEarly
                  : Sci0SoundParser.headerLate),
          soundFormat: isSci1
              ? SciMidiSoundFormat.sci1MultiTrack
              : SciMidiSoundFormat.sci0,
          sci1TrackType: type,
        );
    try {
      return parseAs(trackType);
    } catch (_) {
      // No MT-32 rendition in this SCI1 resource: retry the AdLib
      // rendition so the legacy fallback in _startSlotAudio still has
      // a playable sound instead of silence. The kernel then records
      // the "type 0x0C not present" reason for the MT-32 branch.
      if (isSci1 && trackType == Sci1TrackType.mt32) {
        try {
          return parseAs(Sci1TrackType.adLib);
        } catch (_) {
          return null;
        }
      }
      return null;
    }
  }

  /// Posts at most one pending cue per playing slot (SCI0 queues signals).
  void updateSci0Cues(SciVM vm) {
    if (_soundSlots.isEmpty) return;
    final now = currentSciTicks;
    for (final slot in _soundSlots.values) {
      if (slot.status != SciSoundStatus.playing) continue;

      final elapsed = now - slot.startTick;
      while (slot.nextCue < slot.cues.length && elapsed >= slot.cues[slot.nextCue].tick) {
        final cue = slot.cues[slot.nextCue++];
        if (cue.signal == sciSoundFinished) {
          if (slot.loop > 1) {
            slot.loop--;
            slot.startTick = now;
            slot.nextCue = 0;
            if (_activePlayingObj == slot.obj && slot.parsedSound != null) {
              _startSlotAudio(slot);
            }
            break;
          } else if (slot.loop == -1) {
            // Loop forever
            slot.startTick = now;
            slot.nextCue = 0;
            if (_activePlayingObj == slot.obj && slot.parsedSound != null) {
              _startSlotAudio(slot);
            }
            break;
          }
        }
        slot.signalQueue.add(cue.signal);
      }

      if (slot.signalQueue.isNotEmpty) {
        final sig = slot.signalQueue.removeAt(0);
        _writeSoundProp(vm, slot.obj, 'signal', sig);
        if (sig == sciSoundFinished) {
          slot.status = SciSoundStatus.stopped;
          _writeSoundProp(vm, slot.obj, 'state', SciSoundStatus.stopped);
          if (_activePlayingObj == slot.obj) {
            soundPlayer?.stop();
            _activePlayingObj = null;
            _clearActiveAdLibSource();
          }
        }
      }
    }
  }

  int _readSoundProp(SciVM vm, SciReg obj, String name) {
    final sel = vm.selectors.findSelector(name) ?? selectors.findSelector(name);
    if (sel == null) return 0;
    final o = vm.segManager.getObject(obj);
    if (o == null) return 0;
    return o.getProp(vm.segManager, sel).toUint16();
  }

  void _writeSoundProp(SciVM vm, SciReg obj, String name, int value) {
    _writeSoundReg(vm, obj, name, SciReg.fromInt(value));
  }

  void _writeSoundReg(SciVM vm, SciReg obj, String name, SciReg value) {
    final sel = vm.selectors.findSelector(name) ?? selectors.findSelector(name);
    if (sel == null) return;
    vm.segManager.getObject(obj)?.setProp(vm.segManager, sel, value);
  }

  // --- Strings ---

  SciReg _kStrEnd(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return SciReg.nullReg;
    final len = vm.segManager.strlen(argv[0]);
    return SciReg(argv[0].segment, (argv[0].offset + len) & 0xFFFF);
  }

  SciReg _kStrCat(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return argc >= 1 ? argv[0] : SciReg.nullReg;
    final dest = argv[0];
    final len = vm.segManager.strlen(dest);
    final tail = SciReg(dest.segment, (dest.offset + len) & 0xFFFF);
    if (!vm.segManager.strcpy(tail, argv[1])) {
      return dest;
    }
    return dest;
  }

  SciReg _kStrCmp(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return const SciReg.fromInt(1);
    final n = argc >= 3 ? argv[2].toUint16() : null;
    return SciReg.fromInt(vm.segManager.strcmp(argv[0], argv[1], n));
  }

  SciReg _kStrLen(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1 || argv[0].isNull) return const SciReg.fromInt(0);
    return SciReg.fromInt(vm.segManager.strlen(argv[0]));
  }

  SciReg _kStrCpy(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return argc >= 1 ? argv[0] : SciReg.nullReg;
    if (argc >= 3) {
      final length = argv[2].toSint16();
      if (length >= 0) {
        vm.segManager.strcpy(argv[0], argv[1], maxLen: length);
      } else {
        vm.segManager.strcpy(argv[0], argv[1], maxLen: -length, rawCopy: true);
      }
    } else {
      vm.segManager.strcpy(argv[0], argv[1]);
    }
    return argv[0];
  }

  SciReg _kFormat(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return argc >= 1 ? argv[0] : SciReg.nullReg;
    final dest = argv[0];
    final formatSource = argv[1];

    String formatStr;
    int startArg;

    if (formatSource.isPointer && formatSource.segment != 0) {
      formatStr = vm.segManager.getString(formatSource, stack: vm.stack);
      startArg = 2;
    } else {
      final resId = formatSource.toUint16();
      final index = argc > 2 ? argv[2].toUint16() : 0;
      formatStr = _lookupText(resId, index);
      startArg = 3;
    }

    final out = StringBuffer();
    var paramIndex = startArg;
    var i = 0;

    while (i < formatStr.length) {
      final ch = formatStr[i];
      if (ch != '%') {
        out.write(ch);
        i++;
        continue;
      }

      i++; // Skip '%'
      if (i >= formatStr.length) break;

      if (formatStr[i] == '%') {
        out.write('%');
        i++;
        continue;
      }

      // Format flags and width: e.g. %-10s, %02d, %=12s
      var alignLeft = false;
      var alignCenter = false;
      var fillChar = ' ';

      if (formatStr[i] == '-') {
        alignLeft = true;
        i++;
      } else if (formatStr[i] == '=') {
        alignCenter = true;
        i++;
      } else if (formatStr[i] == '0') {
        fillChar = '0';
        i++;
      }

      var widthDigits = '';
      while (i < formatStr.length &&
          formatStr.codeUnitAt(i) >= 48 &&
          formatStr.codeUnitAt(i) <= 57) {
        widthDigits += formatStr[i];
        i++;
      }
      final minWidth = int.tryParse(widthDigits) ?? 0;

      if (i >= formatStr.length) break;
      final spec = formatStr[i];
      i++;

      String formattedArg = '';
      switch (spec) {
        case 's':
          if (paramIndex < argc) {
            final arg = argv[paramIndex];
            if (arg.isPointer && arg.segment != 0) {
              formattedArg = vm.segManager.getString(arg, stack: vm.stack);
              paramIndex++;
            } else {
              final resId = arg.toUint16();
              final msgIdx = (paramIndex + 1 < argc)
                  ? argv[paramIndex + 1].toUint16()
                  : 0;
              formattedArg = _lookupText(resId, msgIdx);
              paramIndex += 2;
            }
          }
          break;

        case 'd':
          if (paramIndex < argc) {
            formattedArg = argv[paramIndex].toSint16().toString();
            paramIndex++;
          }
          break;

        case 'u':
          if (paramIndex < argc) {
            formattedArg = argv[paramIndex].toUint16().toString();
            paramIndex++;
          }
          break;

        case 'x':
          if (paramIndex < argc) {
            formattedArg = argv[paramIndex].toUint16().toRadixString(16);
            paramIndex++;
          }
          break;

        case 'c':
          if (paramIndex < argc) {
            final code = argv[paramIndex].toUint16() & 0xFF;
            if (code != 0) {
              formattedArg = String.fromCharCode(code);
            }
            paramIndex++;
          }
          break;

        default:
          formattedArg = '%$spec';
          break;
      }

      if (minWidth > 0 && formattedArg.length < minWidth) {
        final padCount = minWidth - formattedArg.length;
        if (alignCenter) {
          final leftPad = padCount ~/ 2;
          final rightPad = padCount - leftPad;
          formattedArg = (fillChar * leftPad) + formattedArg + (fillChar * rightPad);
        } else if (alignLeft) {
          formattedArg = formattedArg + (fillChar * padCount);
        } else {
          formattedArg = (fillChar * padCount) + formattedArg;
        }
      }

      out.write(formattedArg);
    }

    final resultStr = out.toString();
    vm.segManager.writeString(dest, resultStr, stack: vm.stack);
    return dest;
  }

  SciReg _kGetFarText(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 3) return SciReg.nullReg;
    final resId = argv[0].toUint16();
    final index = argv[1].toUint16();
    final dest = argv[2];
    final text = _lookupText(resId, index);
    vm.segManager.writeString(dest, text, stack: vm.stack);
    return dest;
  }

  SciReg _kReadNumber(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return const SciReg.fromInt(0);
    final text = vm.segManager.getString(argv[0], stack: vm.stack);
    if (text.isEmpty) return const SciReg.fromInt(0);
    var i = 0;
    while (i < text.length &&
        (text.codeUnitAt(i) == 32 || text.codeUnitAt(i) == 9)) {
      i++;
    }
    var sign = 1;
    if (i < text.length && text[i] == '-') {
      sign = -1;
      i++;
    }
    var n = 0;
    while (i < text.length) {
      final c = text.codeUnitAt(i);
      if (c < 0x30 || c > 0x39) break;
      n = n * 10 + (c - 0x30);
      i++;
    }
    return SciReg.fromInt((sign * n) & 0xFFFF);
  }

  SciReg _kStrAt(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return SciReg.nullReg;
    final write = argc >= 3 ? argv[2].toSint16() : null;
    return SciReg.fromInt(vm.segManager.strAt(argv[0], argv[1].toUint16(), write));
  }

  SciReg _kMemoryInfo(SciVM vm, int argc, List<SciReg> argv) {
    const size = 0x7fea;
    if (argc < 1) return const SciReg.fromInt(size);
    if (argv[0].toUint16() == 0) return const SciReg.fromInt(size - 2);
    return const SciReg.fromInt(size);
  }

  // --- Motion & Priority ---

  SciReg _kBaseSetter(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return vm.acc;
    final obj = vm.segManager.getObject(argv[0]);
    if (obj == null) return vm.acc;

    final y = obj.getProp(vm.segManager, selectors.y).toSint16();
    final yStep = obj.getProp(vm.segManager, selectors.yStep).toSint16();
    final viewId = obj.getProp(vm.segManager, selectors.view).toUint16();
    final loopNo = obj.getProp(vm.segManager, selectors.loop).toSint16();
    final celNo = obj.getProp(vm.segManager, selectors.cel).toSint16();
    final x = obj.getProp(vm.segManager, selectors.x).toSint16();
    final z = selectors.z >= 0 ? obj.getProp(vm.segManager, selectors.z).toSint16() : 0;

    // ScummVM `kernelBaseSetter`: left/right from the cel, not nsLeft/nsRight
    // (those are 0 until SetNowSeen). Top/bottom are the yStep-tall "feet" band.
    var brLeft = obj.getProp(vm.segManager, selectors.nsLeft).toSint16();
    var brRight = obj.getProp(vm.segManager, selectors.nsRight).toSint16();
    final rect = _celRect(viewId, loopNo, celNo, x, y, z);
    if (rect != null) {
      brLeft = rect.$1;
      brRight = rect.$3;
    }
    final brBottom = y + 1;
    final brTop = brBottom - yStep;

    obj.setProp(vm.segManager, selectors.brLeft, SciReg.fromInt(brLeft));
    obj.setProp(vm.segManager, selectors.brRight, SciReg.fromInt(brRight));
    obj.setProp(vm.segManager, selectors.brTop, SciReg.fromInt(brTop));
    obj.setProp(vm.segManager, selectors.brBottom, SciReg.fromInt(brBottom));
    return vm.acc;
  }

  SciReg _kDirLoop(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return vm.acc;
    final obj = vm.segManager.getObject(argv[0]);
    if (obj == null) return vm.acc;
    final angle = argv[1].toUint16();

    final signal = obj.getProp(vm.segManager, selectors.signal).toUint16();
    if ((signal & 0x0800) != 0) { // kSignalDoesntTurn
      return vm.acc;
    }

    int useLoop = -1;
    if (angle > 315 || angle < 45) {
      useLoop = 3; // North
    } else if (angle > 135 && angle < 225) {
      useLoop = 2; // South
    }
    if (useLoop == -1) {
      if (angle >= 180) {
        useLoop = 1; // West
      } else {
        useLoop = 0; // East
      }
    } else {
      final viewId = obj.getProp(vm.segManager, selectors.view).toUint16();
      final v = getView(viewId);
      if (v == null || v.loops.length < 4) {
        return vm.acc;
      }
    }

    obj.setProp(vm.segManager, selectors.loop, SciReg.fromInt(useLoop));
    return vm.acc;
  }

  SciReg _kCanBeHere(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return const SciReg.fromInt(0);
    final obj = vm.segManager.getObject(argv[0]);
    if (obj == null) return const SciReg.fromInt(0);

    final brLeft = obj.getProp(vm.segManager, selectors.brLeft).toSint16();
    final brTop = obj.getProp(vm.segManager, selectors.brTop).toSint16();
    final brRight = obj.getProp(vm.segManager, selectors.brRight).toSint16();
    final brBottom = obj.getProp(vm.segManager, selectors.brBottom).toSint16();
    final illegalBits = obj.getProp(vm.segManager, selectors.illegalBits).toUint16();
    final signal = obj.getProp(vm.segManager, selectors.signal).toUint16();

    final hitControl = onControl(4, brLeft, brTop, brRight, brBottom);
    if ((hitControl & illegalBits) != 0) {
      return const SciReg.fromInt(0);
    }

    // If ignore actor or remove view is set, don't check actor collisions
    if ((signal & 0x4080) == 0 && argc >= 2) {
      SciList? list = vm.segManager.lookupList(argv[1]);
      if (list == null) {
        final listObj = vm.segManager.getObject(argv[1]);
        if (listObj != null) {
          final elemReg = listObj.getProp(vm.segManager, selectors.elements);
          list = vm.segManager.lookupList(elemReg);
        }
      }
      if (list != null) {
        for (final otherReg in vm.segManager.listElements(list)) {
          if (otherReg == obj.pos) continue;
          final other = vm.segManager.getObject(otherReg);
          if (other == null) continue;
          final otherSignal = other.getProp(vm.segManager, selectors.signal).toUint16();
          if ((otherSignal & 0x408D) != 0) continue; // ignore actor / hidden / removeView / stopUpd / noUpd

          final oLeft = other.getProp(vm.segManager, selectors.brLeft).toSint16();
          final oTop = other.getProp(vm.segManager, selectors.brTop).toSint16();
          final oRight = other.getProp(vm.segManager, selectors.brRight).toSint16();
          final oBottom = other.getProp(vm.segManager, selectors.brBottom).toSint16();

          if (oRight > brLeft && oLeft < brRight && oBottom > brTop && oTop < brBottom) {
            return const SciReg.fromInt(0); // Blocked by actor
          }
        }
      }
    }

    return const SciReg.fromInt(1); // Can be here!
  }

  SciReg _kInitBresen(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return vm.acc;
    final mover = vm.segManager.getObject(argv[0]);
    if (mover == null) return vm.acc;
    final clientReg = mover.getProp(vm.segManager, selectors.client);
    final client = vm.segManager.getObject(clientReg);
    if (client == null) return vm.acc;
    final stepFactor = argc >= 2 ? argv[1].toUint16() : 1;
    var clientXStep = client.getProp(vm.segManager, selectors.xStep).toSint16() * stepFactor;
    var clientYStep = client.getProp(vm.segManager, selectors.yStep).toSint16() * stepFactor;
    final moverX = mover.getProp(vm.segManager, selectors.x).toSint16();
    final moverY = mover.getProp(vm.segManager, selectors.y).toSint16();
    final deltaX = moverX - client.getProp(vm.segManager, selectors.x).toSint16();
    final deltaY = moverY - client.getProp(vm.segManager, selectors.y).toSint16();
    var clientStep = (clientXStep < clientYStep ? clientYStep : clientXStep) * 2;
    var moverDx = 0, moverDy = 0, moverI1 = 0, moverI2 = 0, moverDi = 0, moverIncr = 0, moverXAxis = 0;

    while (true) {
      moverDx = clientXStep;
      moverDy = clientYStep;
      moverIncr = 1;
      if (deltaX.abs() >= deltaY.abs()) {
        moverXAxis = 1;
        if (deltaX < 0) moverDx = -moverDx;
        moverDy = deltaX != 0 ? moverDx * deltaY ~/ deltaX : 0;
        moverI1 = ((moverDx * deltaY) - (moverDy * deltaX)) * 2;
        if (deltaY < 0) {
          moverIncr = -1;
          moverI1 = -moverI1;
        }
        moverI2 = moverI1 - (deltaX * 2);
        moverDi = moverI1 - deltaX;
        if (deltaX < 0) {
          moverI1 = -moverI1;
          moverI2 = -moverI2;
          moverDi = -moverDi;
        }
        if (clientXStep <= clientYStep) break;
        if (clientXStep == 0) break;
        if (clientYStep >= (moverDy + moverIncr).abs()) break;
        clientStep--;
        if (clientStep == 0) break;
        clientXStep--;
      } else {
        moverXAxis = 0;
        if (deltaY < 0) moverDy = -moverDy;
        moverDx = deltaY != 0 ? moverDy * deltaX ~/ deltaY : 0;
        moverI1 = ((moverDy * deltaX) - (moverDx * deltaY)) * 2;
        if (deltaX < 0) {
          moverIncr = -1;
          moverI1 = -moverI1;
        }
        moverI2 = moverI1 - (deltaY * 2);
        moverDi = moverI1 - deltaY;
        if (deltaY < 0) {
          moverI1 = -moverI1;
          moverI2 = -moverI2;
          moverDi = -moverDi;
        }
        break;
      }
    }

    void set(int sel, int v) {
      if (sel >= 0) mover.setProp(vm.segManager, sel, SciReg.fromInt(v));
    }

    set(selectors.dx, moverDx);
    set(selectors.dy, moverDy);
    set(selectors.bI1, moverI1);
    set(selectors.bI2, moverI2);
    set(selectors.bDi, moverDi);
    set(selectors.bIncr, moverIncr);
    set(selectors.bXAxis, moverXAxis);
    return vm.acc;
  }

  SciReg _kDoBresen(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return vm.acc;
    final mover = vm.segManager.getObject(argv[0]);
    if (mover == null) return vm.acc;
    final clientReg = mover.getProp(vm.segManager, selectors.client);
    final client = vm.segManager.getObject(clientReg);
    if (client == null) return vm.acc;

    final handleMoveCount = selectors.bMovCnt >= 0 && selectors.moveSpeed >= 0;
    var moverMoveCnt = 1;
    var clientMoveSpeed = 0;
    if (handleMoveCount) {
      moverMoveCnt = mover.getProp(vm.segManager, selectors.bMovCnt).toSint16() + 1;
      clientMoveSpeed = client.getProp(vm.segManager, selectors.moveSpeed).toSint16();
    }

    if (clientMoveSpeed < moverMoveCnt) {
      moverMoveCnt = 0;
      var clientX = client.getProp(vm.segManager, selectors.x).toSint16();
      var clientY = client.getProp(vm.segManager, selectors.y).toSint16();
      final moverX = mover.getProp(vm.segManager, selectors.x).toSint16();
      final moverY = mover.getProp(vm.segManager, selectors.y).toSint16();
      final xAxis = selectors.bXAxis >= 0 ? mover.getProp(vm.segManager, selectors.bXAxis).toSint16() : 1;
      final dx = mover.getProp(vm.segManager, selectors.dx).toSint16();
      final dy = mover.getProp(vm.segManager, selectors.dy).toSint16();
      final incr = selectors.bIncr >= 0 ? mover.getProp(vm.segManager, selectors.bIncr).toSint16() : 1;
      var i1 = selectors.bI1 >= 0 ? mover.getProp(vm.segManager, selectors.bI1).toSint16() : 0;
      var i2 = selectors.bI2 >= 0 ? mover.getProp(vm.segManager, selectors.bI2).toSint16() : 0;
      var di = selectors.bDi >= 0 ? mover.getProp(vm.segManager, selectors.bDi).toSint16() : 0;
      final orgI1 = i1, orgI2 = i2, orgDi = di;

      final backup = List<SciReg>.from(client.variables);
      var completed = false;
      if (xAxis != 0) {
        completed = (moverX - clientX).abs() < dx.abs();
      } else {
        completed = (moverY - clientY).abs() < dy.abs();
      }
      if (completed) {
        clientX = moverX;
        clientY = moverY;
      } else {
        clientX += dx;
        clientY += dy;
        if (di < 0) {
          di += i1;
        } else {
          di += i2;
          if (xAxis == 0) {
            clientX += incr;
          } else {
            clientY += incr;
          }
        }
      }
      client.setProp(vm.segManager, selectors.x, SciReg.fromInt(clientX));
      client.setProp(vm.segManager, selectors.y, SciReg.fromInt(clientY));

      vm.acc = SciReg.nullReg;
      var collision = false;
      if (selectors.cantBeHere >= 0) {
        vm.sendSelector(client.pos, selectors.cantBeHere, []);
        collision = !vm.acc.isNull;
      } else if (selectors.canBeHere >= 0) {
        vm.sendSelector(client.pos, selectors.canBeHere, []);
        collision = vm.acc.isNull;
      }
      if (collision) {
        for (var i = 0; i < backup.length && i < client.variables.length; i++) {
          client.variables[i] = backup[i];
        }
        i1 = orgI1;
        i2 = orgI2;
        di = orgDi;
        final sig = client.getProp(vm.segManager, selectors.signal).toUint16();
        client.setProp(vm.segManager, selectors.signal, SciReg.fromInt(sig | SciSignal.hitObstacle));
      }
      if (selectors.bI1 >= 0) mover.setProp(vm.segManager, selectors.bI1, SciReg.fromInt(i1));
      if (selectors.bI2 >= 0) mover.setProp(vm.segManager, selectors.bI2, SciReg.fromInt(i2));
      if (selectors.bDi >= 0) mover.setProp(vm.segManager, selectors.bDi, SciReg.fromInt(di));
    }

    if (handleMoveCount) {
      mover.setProp(vm.segManager, selectors.bMovCnt, SciReg.fromInt(moverMoveCnt));
    }
    return vm.acc;
  }

  SciReg _kSetJump(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 4) return vm.acc;
    final mover = vm.segManager.getObject(argv[0]);
    if (mover == null) return vm.acc;

    var dx = argv[1].toSint16();
    final dy = argv[2].toSint16();
    final gy = argv[3].toSint16();

    int c;
    int tmp;
    var vx = 0;
    var vy = 0;

    final dxWasNegative = dx < 0;
    dx = dx.abs();

    if (dx == 0) {
      c = 1;
    } else {
      if (dx + dy < 0) {
        c = (2 * dy.abs()) ~/ dx;
      } else {
        c = (dx * 3 ~/ 2 - dy) ~/ dx;
        if (c < 1) c = 1;
      }
    }

    tmp = c * dx + dy;
    if (tmp > 0 && dx != 0 && gy >= 0) {
      final val = gy / (2.0 * tmp);
      if (val > 0) {
        vx = (dx * sqrt(val)).toInt();
      } else {
        vx = 0;
      }
    } else {
      vx = 0;
    }

    if (dxWasNegative) {
      vx = -vx;
    }

    if (dy < 0 && vx == 0) {
      final val = gy * (2 * dy).abs();
      vy = (val > 0 ? sqrt(val).toInt() : 0) + 1;
    } else {
      vy = c * vx;
    }

    vy = -vy.abs();

    final xStepSel = selectors.xStep;
    final yStepSel = selectors.yStep;
    if (xStepSel >= 0) mover.setProp(vm.segManager, xStepSel, SciReg.fromInt(vx));
    if (yStepSel >= 0) mover.setProp(vm.segManager, yStepSel, SciReg.fromInt(vy));

    return vm.acc;
  }

  SciReg _kOnControl(SciVM vm, int argc, List<SciReg> argv) {
    int screenMask = 4; // default CONTROL
    int argBase = 0;
    if (argc == 2 || argc == 4) {
      screenMask = 4;
      argBase = 0;
    } else if (argc >= 3) {
      screenMask = argv[0].toUint16();
      argBase = 1;
    }
    int left = argv[argBase].toSint16();
    int top = argv[argBase + 1].toSint16();
    int right = (argc > 3) ? argv[argBase + 2].toSint16() : left + 1;
    int bottom = (argc > 3) ? argv[argBase + 3].toSint16() : top + 1;
    return SciReg.fromInt(onControl(screenMask, left, top, right, bottom));
  }

  SciReg _kCoordPri(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return const SciReg.fromInt(0);
    final y = argv[0].toSint16();
    return SciReg.fromInt(coordinateToPriority(y));
  }

  SciReg _kMapKeyToDir(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return vm.acc;
    final eventObj = vm.segManager.getObject(argv[0]);
    if (eventObj == null) return vm.acc;

    final typeSel = selectors.type >= 0 ? selectors.type : (vm.selectors.findSelector('type') ?? 83);
    final messageSel = selectors.message >= 0 ? selectors.message : (vm.selectors.findSelector('message') ?? 84);

    final type = eventObj.getProp(vm.segManager, typeSel).toUint16();
    if (type == SciEventType.keyDown) {
      final msg = eventObj.getProp(vm.segManager, messageSel).toUint16();
      int? dir;
      switch (msg) {
        case 0x4700: dir = 8; break; // Home (Up-Left)
        case 0x4800: dir = 1; break; // Up
        case 0x4900: dir = 2; break; // PgUp (Up-Right)
        case 0x4B00: dir = 7; break; // Left
        case 0x4C00: dir = 0; break; // Center (Stop)
        case 0x4D00: dir = 3; break; // Right
        case 0x4F00: dir = 6; break; // End (Down-Left)
        case 0x5000: dir = 5; break; // Down
        case 0x5100: dir = 4; break; // PgDown (Down-Right)
      }
      if (dir != null) {
        eventObj.setProp(vm.segManager, typeSel, const SciReg.fromInt(0x40)); // kSciEventDirection16
        eventObj.setProp(vm.segManager, messageSel, SciReg.fromInt(dir));
        return const SciReg.fromInt(1);
      }
      return const SciReg.fromInt(0);
    }
    return vm.acc;
  }

  // --- Trig (fixed-point scaled by 1000) ---

  SciReg _kSinMult(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return const SciReg.fromInt(0);
    final angle = argv[0].toSint16();
    final val = argv[1].toSint16();
    return SciReg.fromInt((sin(angle * pi / 180) * val).round());
  }

  SciReg _kCosMult(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return const SciReg.fromInt(0);
    final angle = argv[0].toSint16();
    final val = argv[1].toSint16();
    return SciReg.fromInt((cos(angle * pi / 180) * val).round());
  }

  SciReg _kSinDiv(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return const SciReg.fromInt(0);
    final angle = argv[0].toSint16();
    final val = argv[1].toSint16();
    final s = sin(angle * pi / 180);
    if (s.abs() < 0.0001) return const SciReg.fromInt(0);
    return SciReg.fromInt((val / s).round());
  }

  SciReg _kCosDiv(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return const SciReg.fromInt(0);
    final angle = argv[0].toSint16();
    final val = argv[1].toSint16();
    final c = cos(angle * pi / 180);
    if (c.abs() < 0.0001) return const SciReg.fromInt(0);
    return SciReg.fromInt((val / c).round());
  }

  /// TimesTan: `-(tan(angle - 90°) * scale)`, truncated toward zero
  /// (the reference errors at the asymptote; we return 0 like the
  /// division kernels above instead of aborting the script).
  SciReg _kTimesTan(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return const SciReg.fromInt(0);
    final param = argv[0].toSint16() - 90;
    final scale = argc > 1 ? argv[1].toSint16() : 1;
    if (param % 90 == 0) return const SciReg.fromInt(0);
    return SciReg.fromInt((-(tan(param * pi / 180) * scale)).toInt());
  }

  /// TimesCot: `tan(angle°) * scale`, truncated toward zero (the
  /// scripts pre-transform the angle; the name is historical).
  SciReg _kTimesCot(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 1) return const SciReg.fromInt(0);
    final param = argv[0].toSint16();
    final scale = argc > 1 ? argv[1].toSint16() : 1;
    if (param % 90 == 0) return const SciReg.fromInt(0);
    return SciReg.fromInt((tan(param * pi / 180) * scale).toInt());
  }

  /// `ATan` (SCI01 0x79, name-only): arctangent of the rise/run ratio in
  /// degrees, truncated toward zero (C cast semantics, like TimesTan).
  /// ScummVM leaves this kernel a MAP_DUMMY ("never called?"), so the
  /// convention is inferred: `ATan(y, x)` = `atan(y / x)` in degrees,
  /// `atan2(y, x)` argument order. `x == 0` yields ±90 by the sign of
  /// `y` (0 when both are zero).
  SciReg _kATan(SciVM vm, int argc, List<SciReg> argv) {
    if (argc < 2) return const SciReg.fromInt(0);
    final y = argv[0].toSint16();
    final x = argv[1].toSint16();
    if (x == 0) {
      if (y == 0) return const SciReg.fromInt(0);
      return SciReg.fromInt(y > 0 ? 90 : -90);
    }
    return SciReg.fromInt((atan(y / x) * 180 / pi).toInt());
  }
}
