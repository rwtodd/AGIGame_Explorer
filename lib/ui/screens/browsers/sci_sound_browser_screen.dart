import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_agigame/audio/agi_fm_adapter.dart';
import 'package:flutter_agigame/audio/agi_sound_player.dart';
import 'package:flutter_agigame/audio/midi/dart_mt32_session.dart';
import 'package:flutter_agigame/audio/midi/mt32_roms.dart';
import 'package:flutter_agigame/audio/midi/mt32_synth_session.dart';
import 'package:flutter_agigame/audio/midi/mt32emu_ffi.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_driver.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_pcm_source.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_renderer.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_driver.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_patch.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_pcm_source.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_renderer.dart';
import 'package:flutter_agigame/audio/pcm_source.dart';
import 'package:flutter_agigame/audio/progressive_pcm_source.dart';
import 'package:flutter_agigame/audio/pcm_synthesizer.dart';
import 'package:flutter_agigame/audio/sci_digital_sample_source.dart';
import 'package:flutter_agigame/audio/sci_midi_file_builder.dart';
import 'package:flutter_agigame/audio/wav_encoder.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';
import 'package:flutter_agigame/sci/engine/sci_note_spans.dart';
import 'package:flutter_agigame/sci/engine/sci_sound.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/ui/core/theme.dart';
import 'package:flutter_agigame/ui/models/user_settings.dart';
import 'package:flutter_agigame/ui/providers/game_launcher_provider.dart';
import 'package:flutter_agigame/ui/providers/settings_provider.dart';
import 'package:flutter_agigame/ui/screens/browsers/sci_sound_timeline.dart';
import 'package:flutter_agigame/ui/screens/browsers/sound_browser_screen.dart';

/// Playback/export renditions offered by the SCI sound browser.
///
/// Every value is selectable at all times; availability is reported
/// per-sound (see `_unavailableReason`) but never gates selection.
enum SciSoundConfig {
  adLibStereo,
  adLibMono,
  digitalSample,
  mt32Dart,
  mt32Ffi,
  legacyTandy,
  legacyPcSpeaker,
  legacyEnhanced,
  legacyFm,
}

/// Rendition groups that share one parse of a sound resource.
enum _RenditionGroup { adLib, mt32, legacy, digital }

/// One lazily opened MT-32 session (per backend) plus its failure.
class _Mt32Slot {
  Mt32SynthSession? session;
  SciMt32Driver? driver;
  String? error;
}

class SciSoundBrowserScreen extends ConsumerStatefulWidget {
  final int? initialSoundNumber;
  final AgiSoundPlayer? soundPlayer;

  const SciSoundBrowserScreen({
    super.key,
    this.initialSoundNumber,
    this.soundPlayer,
  });

  @override
  ConsumerState<SciSoundBrowserScreen> createState() =>
      _SciSoundBrowserScreenState();
}

class _SciSoundBrowserScreenState extends ConsumerState<SciSoundBrowserScreen> {
  int _selectedSoundNumber = 0;
  // Default and never auto-switched: selection persists across sounds
  // and availability changes; unavailable configs stay selectable.
  SciSoundConfig _selectedConfig = SciSoundConfig.adLibStereo;

  late final AgiSoundPlayer _player;

  // Browser-local enhanced/FM state (initialized from settings in
  // initState, never written back), mirroring the AGI sound browser.
  WaveformType _waveform = WaveformType.pulseWidthModulation;
  bool _enableReverb = false;
  double _reverbMix = 0.28;
  String _fmPresetId = 'neutralKeys';
  double _fmGain = 1.0;
  double _fmNoiseGain = 1.0;
  AgiFmNoiseSource _fmNoiseSource = AgiFmNoiseSource.tandy;
  List<double> _voiceGains = List<double>.from(kDefaultVoiceGains);
  List<double> _voicePans = List<double>.from(kDefaultVoicePans);

  double _volume = 0.8;
  bool _isLooping = false;
  double? _zoomScale; // null = fit-to-width
  bool _followPlayhead = true;
  int _pendingStartTick = 0;
  final Set<int> _mutedChannels = {};
  double _lastTrackWidth = 0;
  double _lastViewportWidth = 0;
  SciMidiTrack? _spansTrack;
  List<SciNoteSpan> _spansCache = const [];

  late final StreamSubscription<SoundPlaybackPosition> _positionSubscription;
  final ValueNotifier<SoundPlaybackPosition> _positionNotifier = ValueNotifier(
    SoundPlaybackPosition.zero,
  );
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode();

  // Single-entry cache for generic configs (AdLib / digital /
  // MT-32): a ProgressivePcmSource wrapping the live source. Play
  // starts immediately from the progressive source (recording as
  // it plays) while a render-ahead loop buffers the rest in the
  // background, so scrubbing behind the buffered frontier is O(1)
  // and scrubbing beyond it renders synchronously only up to the
  // requested window.
  ({String key, ProgressivePcmSource source})? _progressiveCache;
  final ValueNotifier<double?> _renderProgress = ValueNotifier(null);
  int _renderGeneration = 0;

  String get _mutedSignature {
    if (!_muteApplicable) return '';
    return (_mutedChannels.toList()..sort()).join(',');
  }

  String get _bufferKey =>
      '$_selectedSoundNumber|${_selectedConfig.name}|$_mutedSignature';

  /// Stops the render-ahead loop (it observes the generation bump
  /// at its next yield) without clearing the cache: Stop keeps the
  /// recorded buffer so replay is instant.
  void _cancelRenderAhead() {
    _renderGeneration++;
    _renderProgress.value = null;
  }

  /// Sound/config/mute changed: stop the render-ahead loop, dispose
  /// the cached progressive source (it owns the live inner source;
  /// for MT-32 that dispose only sends all-notes-off on the shared
  /// driver and does NOT dispose the shared session), and clear
  /// the cache. Callers stop the player first so its
  /// source.reset() runs before the inner source is disposed.
  void _invalidateCache() {
    _cancelRenderAhead();
    _progressiveCache?.source.dispose();
    _progressiveCache = null;
  }

  // Per-screen cached globals (bank / MT-32 patch / ROMs), loaded once.
  bool _globalsLoaded = false;
  SciAdlibLoadResult? _adLibResult;
  SciMt32Patch? _mt32Patch;
  String? _mt32PatchReason;
  Mt32RomSet? _mt32Roms;

  SciAdlibBank? get _adLibBank => _adLibResult?.bank;

  // Lazily opened MT-32 sessions, one per backend, for this screen.
  final Map<SciMt32Backend, _Mt32Slot> _mt32Slots = {};

  // Parse cache keyed by (soundNumber, rendition group); failures
  // cached as reasons.
  final Map<(int, _RenditionGroup), SciParsedSound?> _parseCache = {};
  final Map<(int, _RenditionGroup), String> _parseErrors = {};

  @override
  void initState() {
    super.initState();
    _player = widget.soundPlayer ?? AgiSoundPlayer();
    _player.setVolume(_volume);
    _player.setLooping(_isLooping);
    _player.onFinished = () {
      if (mounted) setState(() {});
    };
    _positionSubscription = _player.positionStream.listen((pos) {
      _positionNotifier.value = pos;
      _followPlayheadIfNeeded(pos);
    });

    // Initialize browser-local FM state from global settings once
    // (local copy only), mirroring the AGI sound browser.
    try {
      final audio = ref.read(settingsProvider).audio;
      // Like the AGI browser, waveform/reverb keep their browser
      // defaults (PWM, reverb off, mix 0.28); only FM state is read.
      _fmPresetId = audio.fmPresetId;
      _fmGain = audio.fmGain;
      _fmNoiseGain = audio.fmNoiseGain;
      _fmNoiseSource = audio.fmNoiseSource;
      _voiceGains = List<double>.from(audio.voiceGains);
      _voicePans = List<double>.from(audio.voicePans);
    } catch (_) {
      // No settings provider in this mount; keep the defaults.
    }

    final vol = ref.read(launcherProvider).sciVolumeManager;
    if (vol != null) {
      _ensureGlobals(vol);
      final sounds = _soundNumbers(vol);
      if (widget.initialSoundNumber != null &&
          sounds.contains(widget.initialSoundNumber)) {
        _selectedSoundNumber = widget.initialSoundNumber!;
      } else if (sounds.isNotEmpty) {
        _selectedSoundNumber = sounds.first;
      }
      // _selectedConfig deliberately stays adLibStereo: selection is
      // never auto-switched based on availability.
    }
  }

  @override
  void dispose() {
    _cancelRenderAhead();
    _renderProgress.dispose();
    _positionSubscription.cancel();
    _positionNotifier.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    _player.stop();
    _progressiveCache?.source.dispose();
    _progressiveCache = null;
    if (widget.soundPlayer == null) {
      _player.dispose();
    }
    for (final slot in _mt32Slots.values) {
      try {
        slot.session?.dispose();
      } catch (_) {
        // Session already torn down; nothing else to release.
      }
      slot.session = null;
      slot.driver = null;
    }
    _mt32Slots.clear();
    super.dispose();
  }

  List<int> _soundNumbers(SciVolumeManager vol) =>
      vol.resourceMap
          .entriesForType(SciResourceType.sound)
          .map((e) => e.id.number)
          .toList()
        ..sort();

  // ---- settings helpers (guarded; the browser must build without them) ----

  String _mt32RomDirectory() {
    try {
      return ref.read(settingsProvider).audio.mt32RomDirectory;
    } catch (_) {
      return '';
    }
  }

  String _configLabel(SciSoundConfig config) => switch (config) {
    SciSoundConfig.adLibStereo =>
      'AdLib / Sound Blaster (OPL2 stereo — as in game)',
    SciSoundConfig.adLibMono => 'AdLib (OPL2 mono)',
    SciSoundConfig.digitalSample => 'Digital sample (Sound Blaster)',
    SciSoundConfig.mt32Dart => 'MT-32 (Dart port)',
    SciSoundConfig.mt32Ffi => 'MT-32 (FFI munt)',
    SciSoundConfig.legacyTandy => 'Legacy — Tandy 3-Voice + Noise',
    SciSoundConfig.legacyPcSpeaker => 'Legacy — IBM PC Speaker',
    SciSoundConfig.legacyEnhanced => 'Legacy — Enhanced (PWM)',
    SciSoundConfig.legacyFm => 'Legacy — FM Presets (OPL2)',
  };

  _RenditionGroup _groupFor(SciSoundConfig config) => switch (config) {
    SciSoundConfig.adLibStereo ||
    SciSoundConfig.adLibMono => _RenditionGroup.adLib,
    SciSoundConfig.digitalSample => _RenditionGroup.digital,
    SciSoundConfig.mt32Dart || SciSoundConfig.mt32Ffi => _RenditionGroup.mt32,
    SciSoundConfig.legacyTandy ||
    SciSoundConfig.legacyPcSpeaker ||
    SciSoundConfig.legacyEnhanced ||
    SciSoundConfig.legacyFm => _RenditionGroup.legacy,
  };

  SciMt32Backend _backendFor(SciSoundConfig config) =>
      config == SciSoundConfig.mt32Ffi
      ? SciMt32Backend.ffi
      : SciMt32Backend.dart;

  bool get _isMt32 => _groupFor(_selectedConfig) == _RenditionGroup.mt32;
  bool get _isDigital => _selectedConfig == SciSoundConfig.digitalSample;

  /// Kernel AdLib profile rule (`SciKernel._startSlotAudio`): early
  /// SCI0 volumes use the early profile, everything else late.
  SciAdlibProfile _adLibProfile(SciVolumeManager vol) =>
      vol.isEarlySci0 ? SciAdlibProfile.sci0Early : SciAdlibProfile.sci0Late;

  SoundRenderMethod _legacyMethod(SciSoundConfig config) => switch (config) {
    SciSoundConfig.legacyTandy => SoundRenderMethod.tandy3VoiceNoise,
    SciSoundConfig.legacyPcSpeaker => SoundRenderMethod.ibmPcSingleChannel,
    SciSoundConfig.legacyEnhanced => SoundRenderMethod.enhanced,
    SciSoundConfig.legacyFm => SoundRenderMethod.fmPresets,
    _ => SoundRenderMethod.tandy3VoiceNoise,
  };

  SynthesizerConfig _legacyConfig(SciSoundConfig config) =>
      buildSoundBrowserConfig(
        method: _legacyMethod(config),
        waveform: _waveform,
        enableReverb: config == SciSoundConfig.legacyEnhanced
            ? _enableReverb
            : false,
        reverbMix: config == SciSoundConfig.legacyEnhanced ? _reverbMix : 0.28,
        masterVolume: _volume,
        fmPresetId: _fmPresetId,
        fmGain: _fmGain,
        fmNoiseGain: _fmNoiseGain,
        fmNoiseSource: _fmNoiseSource,
        voiceGains: _voiceGains,
        voicePans: _voicePans,
      );

  bool get _isLegacy => _groupFor(_selectedConfig) == _RenditionGroup.legacy;

  /// Channel mute is only meaningful for the channel-addressed
  /// renditions (AdLib/MT-32); legacy and digital ignore it.
  bool get _muteApplicable =>
      _groupFor(_selectedConfig) == _RenditionGroup.adLib ||
      _groupFor(_selectedConfig) == _RenditionGroup.mt32;

  /// [track] with muted channels' events removed (every other field
  /// preserved); the raw track when nothing is muted. No copyWith
  /// exists on SciMidiTrack, so all fields are passed explicitly.
  SciMidiTrack _effectiveTrack(SciMidiTrack track) {
    if (_mutedChannels.isEmpty) return track;
    return SciMidiTrack(
      variant: track.variant,
      headerSize: track.headerSize,
      flagsByte: track.flagsByte,
      soundFormat: track.soundFormat,
      sci1TrackType: track.sci1TrackType,
      hasDigitalSample: track.hasDigitalSample,
      sampleFlagSetButNoData: track.sampleFlagSetButNoData,
      sample: track.sample,
      channels: track.channels,
      events: track.events
          .where((e) => !_mutedChannels.contains(e.channel))
          .toList(),
      cues: track.cues,
      loopTick: track.loopTick,
      totalTicks: track.totalTicks,
      hasEndOfTrack: track.hasEndOfTrack,
      isTruncated: track.isTruncated,
      truncatedTail: track.truncatedTail,
    );
  }

  List<SciNoteSpan> _spansFor(SciMidiTrack track) {
    if (!identical(_spansTrack, track)) {
      _spansTrack = track;
      _spansCache = sciNoteSpans(track);
    }
    return _spansCache;
  }

  int _displayTotalTicks(SciMidiTrack? track) {
    if (_isDigital) {
      return track?.sample?.durationTicks ?? track?.totalTicks ?? 0;
    }
    return track?.totalTicks ?? 0;
  }

  void _followPlayheadIfNeeded(SoundPlaybackPosition pos) {
    if (!_followPlayhead || !_scrollController.hasClients) return;
    if (pos.status != SoundPlayerStatus.playing) return;
    final total = pos.totalTicks;
    if (total <= 0 || _lastTrackWidth <= 0) return;
    // Scroll content has 20px padding left of the track.
    final x = 20 + (pos.currentTick / total) * _lastTrackWidth;
    final offset = _scrollController.offset;
    final viewport = _lastViewportWidth > 0
        ? _lastViewportWidth
        : _scrollController.position.viewportDimension;
    if (x < offset || x > offset + viewport) {
      final target = (x - 40).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController.jumpTo(target);
    }
  }

  /// Scrub target shared by ruler, roll, and the progress slider.
  Future<void> _seekScrub(int tick, int totalTicks) async {
    final clamped = tick.clamp(0, totalTicks < 0 ? 0 : totalTicks);
    if (_player.isPlaying || _player.isPaused) {
      await _player.seekToTick(clamped);
      _pendingStartTick = clamped;
    } else {
      _pendingStartTick = clamped;
      final totalSeconds = totalTicks / 60.0;
      _positionNotifier.value = SoundPlaybackPosition(
        currentTick: clamped,
        totalTicks: totalTicks,
        currentSeconds: clamped / 60.0,
        totalSeconds: totalSeconds,
        progressFraction: totalTicks > 0 ? clamped / totalTicks : 0.0,
        status: SoundPlayerStatus.stopped,
      );
    }
  }

  /// Restart legacy playback at the current tick after a submenu
  /// control changes (only while playing).
  Future<void> _applyLegacyLive() async {
    if (!_isLegacy || !_player.isPlaying) return;
    final vol = ref.read(launcherProvider).sciVolumeManager;
    if (vol == null) return;
    final parsed = _parsedFor(vol, _selectedSoundNumber, _selectedConfig);
    if (parsed == null) return;
    try {
      await _player.play(
        parsed.sound,
        config: _legacyConfig(_selectedConfig),
        startTick: _positionNotifier.value.currentTick,
      );
    } catch (e) {
      _showError('Play failed: $e');
    }
    if (mounted) setState(() {});
  }

  void _onKey(KeyEvent event) {
    if (event is KeyDownEvent) {
      if (event.logicalKey == LogicalKeyboardKey.space) {
        _togglePlayPause();
      } else if (event.logicalKey == LogicalKeyboardKey.keyS) {
        _stopPlayback();
      }
    }
  }

  _Mt32Slot _slotFor(SciMt32Backend backend) =>
      _mt32Slots.putIfAbsent(backend, _Mt32Slot.new);

  // ---- cached globals ----

  void _ensureGlobals(SciVolumeManager vol) {
    if (_globalsLoaded) return;
    _globalsLoaded = true;
    try {
      _adLibResult = sciLoadAdlibBank(vol);
    } catch (e) {
      _adLibResult = SciAdlibLoadResult(
        bank: null,
        provenance: SciAdlibBankProvenance.unavailable,
        reason: '$e',
      );
    }
    final patchResult = sciLoadMt32Patch(vol);
    _mt32Patch = patchResult.patch;
    _mt32PatchReason = patchResult.reason;
    if (_mt32Patch != null) {
      _mt32Roms = findMt32Roms(
        configuredDir: _mt32RomDirectory(),
        gameDirectory: vol.gameDirectory,
      );
    }
  }

  // ---- parsing (mirrors SciKernel._loadSound) ----

  SciParsedSound _parseAs(SciVolumeManager vol, int number, int trackType) {
    final isSci1 = vol.usesPostSci01Compression;
    return Sci0SoundParser.parseSound(
      vol.getResource(SciResourceType.sound, number),
      headerSize: isSci1
          ? null
          : (vol.isEarlySci0
                ? Sci0SoundParser.headerEarly
                : Sci0SoundParser.headerLate),
      soundFormat: isSci1
          ? SciMidiSoundFormat.sci1MultiTrack
          : SciMidiSoundFormat.sci0,
      sci1TrackType: trackType,
    );
  }

  SciParsedSound? _parsedFor(
    SciVolumeManager vol,
    int number,
    SciSoundConfig config,
  ) => _parsedForGroup(vol, number, _groupFor(config));

  SciParsedSound? _parsedForGroup(
    SciVolumeManager vol,
    int number,
    _RenditionGroup group,
  ) {
    final key = (number, group);
    if (_parseCache.containsKey(key)) return _parseCache[key];
    SciParsedSound? parsed;
    if (group == _RenditionGroup.legacy) {
      // Legacy plays the AdLib rendition when present, else the MT-32
      // rendition's legacy translation (kernel fallback behavior).
      try {
        parsed = _parseAs(vol, number, Sci1TrackType.adLib);
      } catch (e) {
        _parseErrors[key] = '$e';
        try {
          parsed = _parseAs(vol, number, Sci1TrackType.mt32);
          _parseErrors.remove(key);
        } catch (_) {
          parsed = null;
        }
      }
    } else {
      // Digital mirrors the kernel's Sound Blaster routing: the
      // sample is read from the track parsed with the non-MT-32
      // (AdLib) rendition — SCI0 splits it from the single stream,
      // SCI1 carries it as a descriptor of that track.
      final trackType = group == _RenditionGroup.mt32
          ? Sci1TrackType.mt32
          : Sci1TrackType.adLib;
      try {
        parsed = _parseAs(vol, number, trackType);
      } catch (e) {
        _parseErrors[key] = '$e';
        parsed = null;
      }
    }
    _parseCache[key] = parsed;
    return parsed;
  }

  /// Null when [config] is available for [number]; otherwise the reason.
  String? _unavailableReason(
    SciVolumeManager vol,
    int number,
    SciSoundConfig config,
  ) {
    _ensureGlobals(vol);
    switch (_groupFor(config)) {
      case _RenditionGroup.adLib:
        if (_adLibBank == null) {
          return _adLibResult?.reason ??
              'No AdLib patch bank (patch.003) in this game';
        }
        return _parsedFor(vol, number, config) == null
            ? (_parseErrors[(number, _RenditionGroup.adLib)] ??
                  'AdLib rendition unavailable')
            : null;
      case _RenditionGroup.digital:
        final parsed = _parsedFor(vol, number, config);
        if (parsed == null) {
          return _parseErrors[(number, _RenditionGroup.digital)] ??
              'Digital rendition unavailable';
        }
        // Kernel Sound Blaster sample rule (`_startSlotAudio`): a
        // playable sample plays instead of the MIDI rendition.
        final sample = parsed.track?.sample;
        if (sample == null) return 'No digital sample in this sound';
        if (!sample.isPlayable) {
          return 'Digital sample in this sound is not playable';
        }
        return null;
      case _RenditionGroup.mt32:
        if (_mt32Patch == null) {
          return _mt32PatchReason ?? 'No MT-32 patch in this game';
        }
        if (_mt32Roms == null) {
          return 'MT-32 ROMs not found (set the ROM directory in A/V settings)';
        }
        return _parsedFor(vol, number, config) == null
            ? (_parseErrors[(number, _RenditionGroup.mt32)] ??
                  'MT-32 rendition unavailable')
            : null;
      case _RenditionGroup.legacy:
        return _parsedFor(vol, number, config) == null
            ? (_parseErrors[(number, _RenditionGroup.legacy)] ??
                  'Legacy rendition unavailable')
            : null;
    }
  }

  // ---- MT-32 session ----

  bool _ensureMt32Session(SciMt32Backend backend) {
    final slot = _slotFor(backend);
    if (slot.session != null && slot.driver != null) return true;
    final vol = ref.read(launcherProvider).sciVolumeManager;
    if (vol == null) return false;
    _ensureGlobals(vol);
    final patch = _mt32Patch;
    final roms = _mt32Roms;
    if (patch == null) {
      slot.error = _mt32PatchReason ?? 'No MT-32 patch in this game';
      _showError('MT-32 unavailable: ${slot.error}');
      return false;
    }
    if (roms == null) {
      slot.error =
          'MT-32 ROMs not found (set the ROM directory in A/V settings)';
      _showError('MT-32 unavailable: ${slot.error}');
      return false;
    }
    Mt32SynthSession? session;
    try {
      session = switch (backend) {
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
      final driver = SciMt32Driver(patch: patch, sink: session)..open();
      slot.session = session;
      slot.driver = driver;
      slot.error = null;
      return true;
    } catch (e) {
      slot.error = '$e';
      try {
        session?.dispose();
      } catch (_) {}
      _showError('MT-32 session failed: $e');
      return false;
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AgiTheme.egaRed),
    );
  }

  // ---- selection / transport ----

  void _selectSound(SciVolumeManager vol, int number) {
    _player.stop();
    _invalidateCache();
    _pendingStartTick = 0;
    _positionNotifier.value = SoundPlaybackPosition.zero;
    setState(() {
      _zoomScale = null;
      _selectedSoundNumber = number;
      // The selected config deliberately persists: availability is
      // per-sound, selection is the user's.
    });
  }

  void _selectConfig(SciSoundConfig config) {
    _player.stop();
    _invalidateCache();
    _pendingStartTick = 0;
    _positionNotifier.value = SoundPlaybackPosition.zero;
    setState(() {
      _selectedConfig = config;
    });
  }

  void _stopPlayback() {
    _player.stop();
    // Stop halts the render-ahead loop but keeps the cache:
    // replaying the recorded buffer is instant.
    _cancelRenderAhead();
    _pendingStartTick = 0;
    _positionNotifier.value = SoundPlaybackPosition.zero;
    if (mounted) setState(() {});
  }

  void _toggleMute(int channel) {
    if (!_muteApplicable) return;
    _player.stop();
    _invalidateCache();
    _pendingStartTick = 0;
    _positionNotifier.value = SoundPlaybackPosition.zero;
    setState(() {
      if (_mutedChannels.contains(channel)) {
        _mutedChannels.remove(channel);
      } else {
        _mutedChannels.add(channel);
      }
    });
  }

  Future<void> _togglePlayPause() async {
    if (_player.isPlaying) {
      _player.pause();
      setState(() {});
      return;
    }
    if (_player.isPaused) {
      _player.resume();
      setState(() {});
      return;
    }
    final vol = ref.read(launcherProvider).sciVolumeManager;
    if (vol == null) return;
    final parsed = _parsedFor(vol, _selectedSoundNumber, _selectedConfig);
    if (parsed == null) return;
    if (_isLegacy) {
      // Legacy configs keep the live AGI path unchanged.
      try {
        await _player.play(
          parsed.sound,
          config: _legacyConfig(_selectedConfig),
          startTick: _pendingStartTick,
        );
      } catch (e) {
        _showError('Play failed: $e');
      }
      _pendingStartTick = 0;
      if (mounted) setState(() {});
      return;
    }
    await _playGenericProgressive(vol, parsed);
  }

  /// Generic-config playback (AdLib / digital / MT-32) goes through
  /// a [ProgressivePcmSource]: playback starts immediately while a
  /// render-ahead loop records the rest in the background, so later
  /// scrubbing behind the buffered frontier never re-renders a
  /// prefix. A cache hit replays the cached progressive source.
  Future<void> _playGenericProgressive(
    SciVolumeManager vol,
    SciParsedSound parsed,
  ) async {
    SciMidiTrack? track;
    SciMidiSample? sample;
    final int totalTicks;
    switch (_selectedConfig) {
      case SciSoundConfig.adLibStereo:
      case SciSoundConfig.adLibMono:
        if (parsed.track == null) return;
        if (_adLibBank == null) return;
        track = _effectiveTrack(parsed.track!);
        totalTicks = track.totalTicks;
      case SciSoundConfig.digitalSample:
        sample = parsed.track?.sample;
        if (sample == null || !sample.isPlayable) return;
        totalTicks = sample.durationTicks;
      case SciSoundConfig.mt32Dart:
      case SciSoundConfig.mt32Ffi:
        if (parsed.track == null) return;
        track = _effectiveTrack(parsed.track!);
        totalTicks = track.totalTicks;
      case SciSoundConfig.legacyTandy:
      case SciSoundConfig.legacyPcSpeaker:
      case SciSoundConfig.legacyEnhanced:
      case SciSoundConfig.legacyFm:
        return; // handled by the caller
    }

    final key = _bufferKey;
    final cache = _progressiveCache;
    if (cache != null && cache.key == key) {
      try {
        // playPcmSource seeks the source to the start frame; for the
        // progressive source that is an O(1) playhead set.
        await _player.playPcmSource(
          cache.source,
          totalTicks: totalTicks,
          startTick: _pendingStartTick,
        );
      } catch (e) {
        _showError('Play failed: $e');
      }
      _pendingStartTick = 0;
      if (mounted) setState(() {});
      // Resume buffering if a previous Stop halted the loop before
      // the track was fully recorded.
      if (!cache.source.isFullyBuffered) {
        final generation = ++_renderGeneration;
        unawaited(_renderAheadLoop(cache.source, generation));
      }
      return;
    }

    // Construct the SAME live source the previous live path built.
    final PcmSource source;
    switch (_selectedConfig) {
      case SciSoundConfig.adLibStereo:
      case SciSoundConfig.adLibMono:
        // Mirror the kernel: explicit profile from the volume,
        // stereo dual-OPL2 for the as-in-game rendition.
        source = SciAdLibPcmSource(
          track!,
          _adLibBank!,
          profile: _adLibProfile(vol),
          stereoDualOpl2: _selectedConfig == SciSoundConfig.adLibStereo,
        );
      case SciSoundConfig.digitalSample:
        source = SciDigitalSamplePcmSource(sample!);
      case SciSoundConfig.mt32Dart:
      case SciSoundConfig.mt32Ffi:
        // Nothing is playing in the Play-press flow, so pulling a
        // dedicated source on the shared session is safe. A cache
        // hit never reaches here and never touches the session.
        final backend = _backendFor(_selectedConfig);
        if (!_ensureMt32Session(backend)) {
          if (mounted) setState(() {});
          return;
        }
        final slot = _slotFor(backend);
        source = SciMt32PcmSource(
          track!,
          driver: slot.driver!,
          synth: slot.session!,
        );
      case SciSoundConfig.legacyTandy:
      case SciSoundConfig.legacyPcSpeaker:
      case SciSoundConfig.legacyEnhanced:
      case SciSoundConfig.legacyFm:
        return; // unreachable: legacy returned earlier
    }
    final ProgressivePcmSource progressive;
    try {
      progressive = ProgressivePcmSource(source);
    } catch (e) {
      source.dispose();
      _showError('Play failed: $e');
      if (mounted) setState(() {});
      return;
    }
    _progressiveCache = (key: key, source: progressive);
    final generation = ++_renderGeneration;
    try {
      await _player.playPcmSource(
        progressive,
        totalTicks: totalTicks,
        startTick: _pendingStartTick,
      );
    } catch (e) {
      _showError('Play failed: $e');
      _pendingStartTick = 0;
      if (mounted) setState(() {});
      return;
    }
    _pendingStartTick = 0;
    if (mounted) setState(() {});
    unawaited(_renderAheadLoop(progressive, generation));
  }

  /// Records the rest of [progressive] ahead of the playhead in
  /// yielded 32768-frame budgets until fully buffered, reporting
  /// the buffered fraction in [_renderProgress]. A generation bump
  /// (sound/config/mute change, Stop, dispose) or unmount ends the
  /// loop at its next check; the cached source itself is left in
  /// place (Stop keeps it for instant replay).
  Future<void> _renderAheadLoop(
    ProgressivePcmSource progressive,
    int generation,
  ) async {
    final totalFrames = progressive.totalFrames;
    try {
      while (generation == _renderGeneration && !progressive.isFullyBuffered) {
        progressive.renderAhead(32768);
        _renderProgress.value = totalFrames == 0
            ? 1.0
            : progressive.bufferedFrames / totalFrames;
        if (progressive.isFullyBuffered) break;
        await Future<void>.delayed(Duration.zero);
        if (!mounted || generation != _renderGeneration) return;
      }
    } catch (e) {
      if (generation == _renderGeneration) {
        _renderProgress.value = null;
        _showError('Play failed: $e');
        if (mounted) setState(() {});
      }
      return;
    }
    if (generation == _renderGeneration) {
      _renderProgress.value = null;
    }
  }

  // ---- exports ----

  /// Exports deliberately stay on the offline renderers below rather
  /// than the single-entry progressive playback cache: the cache is keyed
  /// to the current sound/config/mute selection for scrubbing, while
  /// an export must render exactly the muted-filtered track it names
  /// regardless of cache state.
  ///
  /// Pulls a digital-sample source offline into a WAV at the
  /// source's own rate and channel count (stereo).
  Uint8List _renderDigitalWav(SciMidiSample sample) {
    final source = SciDigitalSamplePcmSource(sample);
    final totalFrames = source.totalFrames ?? 0;
    final samples = Int16List(totalFrames * source.channels);
    var done = 0;
    while (done < totalFrames) {
      final chunk = totalFrames - done > 4096 ? 4096 : totalFrames - done;
      final written = source.renderInto(
        Int16List.sublistView(samples, done * source.channels),
        chunk,
      );
      if (written <= 0) break;
      done += written;
    }
    return WavEncoder.encode(
      samples: samples,
      sampleRate: source.sampleRate,
      numChannels: source.channels,
    );
  }

  Future<void> _exportWav() async {
    final vol = ref.read(launcherProvider).sciVolumeManager;
    if (vol == null) return;
    final parsed = _parsedFor(vol, _selectedSoundNumber, _selectedConfig);
    if (parsed == null) return;
    try {
      final Uint8List wavBytes;
      switch (_selectedConfig) {
        case SciSoundConfig.adLibStereo:
        case SciSoundConfig.adLibMono:
          if (parsed.track == null) return;
          final track = _effectiveTrack(parsed.track!);
          final bank = _adLibBank;
          if (bank == null) return;
          wavBytes = sciAdLibRenderToWav(
            sciAdLibRenderTrack(
              track,
              bank,
              stereo: _selectedConfig == SciSoundConfig.adLibStereo,
              profile: _adLibProfile(vol),
            ),
          );
        case SciSoundConfig.digitalSample:
          final sample = parsed.track?.sample;
          if (sample == null || !sample.isPlayable) return;
          wavBytes = _renderDigitalWav(sample);
        case SciSoundConfig.mt32Dart:
        case SciSoundConfig.mt32Ffi:
          if (parsed.track == null) return;
          final track = _effectiveTrack(parsed.track!);
          final patch = _mt32Patch;
          if (patch == null) return;
          final backend = _backendFor(_selectedConfig);
          if (!_ensureMt32Session(backend)) {
            if (mounted) setState(() {});
            return;
          }
          wavBytes = sciMt32RenderToWav(
            sciMt32RenderTrack(track, patch, _slotFor(backend).session!),
          );
        case SciSoundConfig.legacyTandy:
        case SciSoundConfig.legacyPcSpeaker:
        case SciSoundConfig.legacyEnhanced:
        case SciSoundConfig.legacyFm:
          wavBytes = PcmSynthesizer(_legacyConfig(_selectedConfig))
              .renderWav(parsed.sound);
      }
      final fileName =
          'sci_sound_${_selectedSoundNumber.toString().padLeft(3, '0')}_${_selectedConfig.name}.wav';
      final uri = await FilePickerPlatform.instance.saveFile(
        dialogTitle: 'Save SCI Sound #$_selectedSoundNumber WAV',
        fileName: fileName,
        bytes: wavBytes,
        mimeType: 'audio/wav',
      );
      if (uri != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Exported WAV audio to ${uri.toFilePath()}')),
        );
      }
    } catch (e) {
      _showError('Export WAV failed: $e');
    }
  }

  Future<void> _exportMidi() async {
    final vol = ref.read(launcherProvider).sciVolumeManager;
    if (vol == null) return;
    final parsed = _parsedFor(vol, _selectedSoundNumber, _selectedConfig);
    if (parsed?.track == null) return;
    final track = _effectiveTrack(parsed!.track!);
    try {
      final midiBytes = buildSciMidiFile(
        track,
        soundNumber: _selectedSoundNumber,
      );
      final fileName =
          'sci_sound_${_selectedSoundNumber.toString().padLeft(3, '0')}.mid';
      final uri = await FilePickerPlatform.instance.saveFile(
        dialogTitle: 'Save SCI Sound #$_selectedSoundNumber MIDI',
        fileName: fileName,
        bytes: midiBytes,
        mimeType: 'audio/midi',
      );
      if (uri != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Exported MIDI file to ${uri.toFilePath()}')),
        );
      }
    } catch (e) {
      _showError('Export MIDI failed: $e');
    }
  }

  // ---- build ----

  @override
  Widget build(BuildContext context) {
    final vol = ref.watch(launcherProvider).sciVolumeManager;
    return KeyboardListener(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Scaffold(
        backgroundColor: AgiTheme.egaBlack,
        appBar: vol == null
            ? _buildAppBar(const [])
            : _buildAppBar(_soundNumbers(vol)),
        body: vol == null
            ? const Center(
                child: Text(
                  'No SCI game loaded',
                  style: TextStyle(color: AgiTheme.egaWhite, fontSize: 16),
                ),
              )
            : _buildBody(vol),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(List<int> sounds) {
    final currentIndex = sounds.indexOf(_selectedSoundNumber);
    final hasPrev = currentIndex > 0;
    final hasNext = currentIndex >= 0 && currentIndex < sounds.length - 1;
    final vol = ref.read(launcherProvider).sciVolumeManager;
    SciMidiTrack? track;
    if (vol != null && sounds.isNotEmpty) {
      track = _parsedFor(vol, _selectedSoundNumber, _selectedConfig)?.track;
    }
    return AppBar(
      backgroundColor: AgiTheme.egaDarkSurface,
      elevation: 0,
      titleSpacing: 0,
      leading: IconButton(
        icon: const Icon(Icons.arrow_back, color: AgiTheme.egaCyan),
        onPressed: () => Navigator.of(context).pop(),
        tooltip: 'Back to Overview',
      ),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFF443300),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: AgiTheme.egaAmber),
            ),
            child: const Text(
              'SCI SOUND BROWSER',
              style: TextStyle(
                color: AgiTheme.egaAmber,
                fontWeight: FontWeight.bold,
                fontSize: 12,
                letterSpacing: 1.0,
              ),
            ),
          ),
          const SizedBox(width: 14),
          IconButton(
            icon: const Icon(Icons.chevron_left),
            color: hasPrev ? AgiTheme.egaCyan : AgiTheme.egaMuted,
            onPressed: hasPrev && vol != null
                ? () => _selectSound(vol, sounds[currentIndex - 1])
                : null,
            tooltip: 'Previous Sound',
          ),
          DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              value: sounds.contains(_selectedSoundNumber)
                  ? _selectedSoundNumber
                  : null,
              dropdownColor: AgiTheme.egaCardSurface,
              style: const TextStyle(
                color: AgiTheme.egaWhite,
                fontWeight: FontWeight.bold,
                fontSize: 14,
              ),
              items: sounds.map((soundNum) {
                return DropdownMenuItem<int>(
                  value: soundNum,
                  child: Text('SOUND $soundNum'),
                );
              }).toList(),
              onChanged: (val) {
                if (val != null && vol != null) _selectSound(vol, val);
              },
            ),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            color: hasNext ? AgiTheme.egaCyan : AgiTheme.egaMuted,
            onPressed: hasNext && vol != null
                ? () => _selectSound(vol, sounds[currentIndex + 1])
                : null,
            tooltip: 'Next Sound',
          ),
          if (track != null) ...[
            const SizedBox(width: 12),
            Text(
              '${track.totalTicks} ticks',
              style: const TextStyle(fontSize: 11, color: AgiTheme.egaMuted),
            ),
          ],
        ],
      ),
      actions: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.zoom_in, size: 16, color: AgiTheme.egaMuted),
            const SizedBox(width: 4),
            const Text(
              'Zoom',
              style: TextStyle(color: AgiTheme.egaMuted, fontSize: 12),
            ),
            SizedBox(
              width: 110,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 2,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 6,
                  ),
                ),
                child: Slider(
                  value: (_zoomScale ?? _fitZoomApprox(track)).clamp(
                    0.05,
                    16.0,
                  ),
                  min: 0.05,
                  max: 16.0,
                  activeColor: AgiTheme.egaAmber,
                  inactiveColor: AgiTheme.egaBorder,
                  onChanged: (v) => setState(() => _zoomScale = v),
                ),
              ),
            ),
            TextButton(
              onPressed: track != null
                  ? () => setState(() => _zoomScale = null)
                  : null,
              child: const Text(
                'Fit',
                style: TextStyle(color: AgiTheme.egaCyan, fontSize: 12),
              ),
            ),
            FilterChip(
              label: const Text('Follow', style: TextStyle(fontSize: 11)),
              selected: _followPlayhead,
              onSelected: (v) => setState(() => _followPlayhead = v),
            ),
          ],
        ),
        const SizedBox(width: 16),
      ],
    );
  }

  double _fitZoomApprox(SciMidiTrack? track) {
    final total = _displayTotalTicks(track);
    if (total <= 0) return 1.0;
    final viewport = (MediaQuery.of(context).size.width - 340 - 40).clamp(
      50.0,
      4000.0,
    );
    return (viewport / total).clamp(0.05, 16.0);
  }

  Widget _buildBody(SciVolumeManager vol) {
    final sounds = _soundNumbers(vol);
    if (sounds.isEmpty) {
      return const Center(
        child: Text(
          'No SCI sounds in this game',
          style: TextStyle(color: AgiTheme.egaWhite, fontSize: 16),
        ),
      );
    }
    _ensureGlobals(vol);
    final parsed = _parsedFor(vol, _selectedSoundNumber, _selectedConfig);
    final track = parsed?.track;
    final sample = _isDigital ? track?.sample : null;
    final reasons = {
      for (final c in SciSoundConfig.values)
        c: _unavailableReason(vol, _selectedSoundNumber, c),
    };
    final selectedReason = reasons[_selectedConfig];
    final selectedMt32Error = _isMt32
        ? _slotFor(_backendFor(_selectedConfig)).error
        : null;
    const configGroups = <(String, List<SciSoundConfig>)>[
      ('FM', [SciSoundConfig.adLibStereo, SciSoundConfig.adLibMono]),
      ('SAMPLE', [SciSoundConfig.digitalSample]),
      ('MT-32', [SciSoundConfig.mt32Dart, SciSoundConfig.mt32Ffi]),
      (
        'LEGACY SYNTH',
        [
          SciSoundConfig.legacyTandy,
          SciSoundConfig.legacyPcSpeaker,
          SciSoundConfig.legacyEnhanced,
          SciSoundConfig.legacyFm,
        ],
      ),
    ];

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 340,
          child: Container(
            color: AgiTheme.egaDarkSurface,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _sectionTitle('RENDER CONFIGURATION'),
                  const SizedBox(height: 8),
                  for (final (groupTitle, configs) in configGroups) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 4),
                      child: _sectionTitle(groupTitle),
                    ),
                    for (final config in configs)
                      _configOption(config, reasons[config]),
                  ],
                  if (selectedMt32Error != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      selectedMt32Error,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AgiTheme.egaRed,
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  _sectionTitle('TRACK INFO'),
                  const SizedBox(height: 8),
                  if (sample != null)
                    _sampleInfo(sample)
                  else if (track != null)
                    _trackInfo(track)
                  else
                    const Text(
                      'No track parsed for this configuration.',
                      style: TextStyle(fontSize: 12, color: AgiTheme.egaMuted),
                    ),
                  const SizedBox(height: 20),
                  _sectionTitle('PLAYBACK'),
                  const SizedBox(height: 8),
                  _buildTransport(track, selectedReason == null),
                  const SizedBox(height: 20),
                  _sectionTitle('EXPORT'),
                  const SizedBox(height: 8),
                  ElevatedButton.icon(
                    onPressed: track != null && selectedReason == null
                        ? _exportWav
                        : null,
                    icon: const Icon(Icons.file_download),
                    label: const Text('EXPORT WAV'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: track != null && !_isDigital
                        ? _exportMidi
                        : null,
                    icon: const Icon(Icons.file_download_outlined),
                    label: const Text('EXPORT MIDI'),
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: Container(
            color: const Color(0xFF080B0F),
            child: _buildTimelineArea(track, sample, selectedReason),
          ),
        ),
      ],
    );
  }

  Widget _buildTransport(SciMidiTrack? track, bool available) {
    final totalTicks = _displayTotalTicks(track);
    final totalSeconds = totalTicks / 60.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ValueListenableBuilder<SoundPlaybackPosition>(
          valueListenable: _positionNotifier,
          builder: (context, pos, _) => Text(
            'Tick: ${pos.currentTick} / $totalTicks'
            '  ${pos.currentSeconds.toStringAsFixed(2)} / ${totalSeconds.toStringAsFixed(2)} s',
            style: const TextStyle(
              color: AgiTheme.egaWhite,
              fontSize: 11,
              fontFamily: 'Courier',
            ),
          ),
        ),
        ValueListenableBuilder<SoundPlaybackPosition>(
          valueListenable: _positionNotifier,
          builder: (context, pos, _) => SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
            ),
            child: Slider(
              value: totalTicks > 0
                  ? (pos.currentTick / totalTicks).clamp(0.0, 1.0)
                  : 0.0,
              activeColor: AgiTheme.egaAmber,
              inactiveColor: const Color(0xFF2D333B),
              onChanged: available && totalTicks > 0
                  ? (val) => _seekScrub((val * totalTicks).round(), totalTicks)
                  : null,
            ),
          ),
        ),
        ValueListenableBuilder<double?>(
          valueListenable: _renderProgress,
          builder: (context, progress, _) {
            // Buffered fraction of the progressive source: shown
            // while buffering continues in the background, but Play
            // is never disabled by it (playback already started).
            final buffering = progress != null && progress < 1;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: track != null && available
                            ? _togglePlayPause
                            : null,
                        icon: Icon(
                          _player.isPlaying ? Icons.pause : Icons.play_arrow,
                        ),
                        label: Text(_player.isPlaying ? 'Pause' : 'Play'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        // Stop also halts background buffering (the
                        // recorded buffer is kept for instant replay).
                        onPressed: _stopPlayback,
                        icon: const Icon(Icons.stop),
                        label: const Text('Stop'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      icon: Icon(
                        _isLooping ? Icons.repeat_one : Icons.repeat,
                        color: _isLooping
                            ? AgiTheme.egaAmber
                            : AgiTheme.egaMuted,
                      ),
                      tooltip: _isLooping
                          ? 'Looping Enabled'
                          : 'Looping Disabled',
                      onPressed: () => setState(() {
                        _isLooping = !_isLooping;
                        _player.setLooping(_isLooping);
                      }),
                    ),
                  ],
                ),
                if (buffering) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(value: progress),
                  const SizedBox(height: 4),
                  Text(
                    'Buffered ${(progress * 100).round()}%',
                    style: const TextStyle(
                      color: AgiTheme.egaMuted,
                      fontSize: 11,
                    ),
                  ),
                ],
              ],
            );
          },
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Icon(
              _volume == 0.0 ? Icons.volume_off : Icons.volume_up,
              size: 16,
              color: AgiTheme.egaMuted,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 2,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 5,
                  ),
                ),
                child: Slider(
                  value: _volume,
                  min: 0.0,
                  max: 1.0,
                  activeColor: AgiTheme.egaCyan,
                  inactiveColor: AgiTheme.egaBorder,
                  onChanged: (v) => setState(() {
                    _volume = v;
                    _player.setVolume(v);
                  }),
                ),
              ),
            ),
            Text(
              '${(_volume * 100).round()}%',
              style: const TextStyle(color: AgiTheme.egaMuted, fontSize: 11),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildTimelineArea(
    SciMidiTrack? track,
    SciMidiSample? sample,
    String? selectedReason,
  ) {
    if (track == null && sample == null) {
      return Center(
        child: Text(
          selectedReason ?? 'Sound $_selectedSoundNumber unavailable',
          textAlign: TextAlign.center,
          style: const TextStyle(color: AgiTheme.egaMuted, fontSize: 14),
        ),
      );
    }
    final totalTicks = _displayTotalTicks(track);
    final isWaveform = _isDigital && sample != null;
    final spans = track != null ? _spansFor(track) : const <SciNoteSpan>[];

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportContent = max(50.0, constraints.maxWidth - 40);
        final fitZoom = totalTicks > 0
            ? (viewportContent / totalTicks).clamp(0.05, 16.0)
            : 1.0;
        final effectiveZoom = _zoomScale ?? fitZoom;
        final trackWidth = totalTicks > 0
            ? max(viewportContent, totalTicks * effectiveZoom)
            : viewportContent;
        _lastTrackWidth = trackWidth;
        _lastViewportWidth = constraints.maxWidth;
        final plotWidth = max(10.0, trackWidth - sciPianoRollGutter);

        void scrubFromRuler(Offset local) {
          if (totalTicks <= 0) return;
          final tick = (local.dx / trackWidth * totalTicks).round().clamp(
            0,
            totalTicks,
          );
          _seekScrub(tick, totalTicks);
        }

        void scrubFromRoll(Offset local) {
          if (totalTicks <= 0) return;
          final fraction = isWaveform
              ? (local.dx / trackWidth).clamp(0.0, 1.0)
              : ((local.dx - sciPianoRollGutter) / plotWidth).clamp(0.0, 1.0);
          final tick = (fraction * totalTicks).round().clamp(0, totalTicks);
          _seekScrub(tick, totalTicks);
        }

        final Widget plot;
        if (isWaveform) {
          plot = Container(
            width: trackWidth,
            height: 260,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: AgiTheme.egaBorder),
            ),
            child: Stack(
              children: [
                CustomPaint(
                  key: const ValueKey('sciWaveform'),
                  size: Size(trackWidth, 260),
                  painter: SciWaveformPainter(sample: sample),
                ),
                Positioned.fill(
                  child: IgnorePointer(
                    child: RepaintBoundary(
                      child: ValueListenableBuilder<SoundPlaybackPosition>(
                        valueListenable: _positionNotifier,
                        builder: (context, pos, _) => CustomPaint(
                          painter: SciPlayheadPainter(
                            currentTick: pos.currentTick,
                            totalTicks: totalTicks,
                            trackWidth: trackWidth,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        } else {
          plot = Container(
            width: trackWidth,
            height: 276,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: AgiTheme.egaBorder),
            ),
            child: Stack(
              children: [
                CustomPaint(
                  key: const ValueKey('sciPianoRoll'),
                  size: Size(trackWidth, 276),
                  painter: SciPianoRollPainter(
                    spans: spans,
                    cues: track?.cues ?? const [],
                    loopTick: track?.loopTick,
                    totalTicks: totalTicks,
                    mutedChannels: _mutedChannels,
                  ),
                ),
                Positioned(
                  left: sciPianoRollGutter,
                  top: 0,
                  bottom: 0,
                  width: plotWidth,
                  child: IgnorePointer(
                    child: RepaintBoundary(
                      child: ValueListenableBuilder<SoundPlaybackPosition>(
                        valueListenable: _positionNotifier,
                        builder: (context, pos, _) => CustomPaint(
                          painter: SciPlayheadPainter(
                            currentTick: pos.currentTick,
                            totalTicks: totalTicks,
                            trackWidth: plotWidth,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!isWaveform) _buildChannelLegend(spans),
            Expanded(
              child: SingleChildScrollView(
                controller: _scrollController,
                scrollDirection: Axis.horizontal,
                child: Container(
                  width: trackWidth + 40,
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      GestureDetector(
                        key: const ValueKey('sciTimeRuler'),
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (d) => scrubFromRuler(d.localPosition),
                        onHorizontalDragStart: (d) =>
                            scrubFromRuler(d.localPosition),
                        onHorizontalDragUpdate: (d) =>
                            scrubFromRuler(d.localPosition),
                        child: SizedBox(
                          width: trackWidth,
                          height: 28,
                          child: RepaintBoundary(
                            child:
                                ValueListenableBuilder<SoundPlaybackPosition>(
                                  valueListenable: _positionNotifier,
                                  builder: (context, pos, _) => CustomPaint(
                                    size: Size(trackWidth, 28),
                                    painter: SciTimeRulerPainter(
                                      totalTicks: totalTicks,
                                      zoomScale: effectiveZoom,
                                      currentTick: pos.currentTick,
                                    ),
                                  ),
                                ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (d) => scrubFromRoll(d.localPosition),
                        onHorizontalDragStart: (d) =>
                            scrubFromRoll(d.localPosition),
                        onHorizontalDragUpdate: (d) =>
                            scrubFromRoll(d.localPosition),
                        child: plot,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildChannelLegend(List<SciNoteSpan> spans) {
    final counts = <int, int>{};
    for (final span in spans) {
      counts[span.channel] = (counts[span.channel] ?? 0) + 1;
    }
    final channels = counts.keys.toList()..sort();
    final canMute = _muteApplicable;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final channel in channels)
            FilterChip(
              avatar: CircleAvatar(
                radius: 6,
                backgroundColor: sciChannelColor(channel),
              ),
              label: Text(
                _mutedChannels.contains(channel)
                    ? 'CH ${channel + 1} • ${counts[channel]} muted'
                    : 'CH ${channel + 1} • ${counts[channel]}',
                style: const TextStyle(fontSize: 11),
              ),
              selected: _mutedChannels.contains(channel),
              onSelected: canMute ? (_) => _toggleMute(channel) : null,
            ),
          if (_mutedChannels.isNotEmpty)
            ActionChip(
              label: const Text('All', style: TextStyle(fontSize: 11)),
              onPressed: canMute
                  ? () {
                      _player.stop();
                      _invalidateCache();
                      _pendingStartTick = 0;
                      _positionNotifier.value = SoundPlaybackPosition.zero;
                      setState(() => _mutedChannels.clear());
                    }
                  : null,
            ),
          if (!canMute && channels.isNotEmpty)
            const Text(
              'Channel mute applies to AdLib and MT-32 renditions.',
              style: TextStyle(fontSize: 11, color: AgiTheme.egaMuted),
            ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String title) => Text(
    title,
    style: const TextStyle(
      color: AgiTheme.egaCyan,
      fontSize: 12,
      fontWeight: FontWeight.bold,
      letterSpacing: 1.0,
    ),
  );

  Widget _configOption(SciSoundConfig config, String? unavailableReason) {
    final selected = config == _selectedConfig;
    final unavailable = unavailableReason != null;
    final color = unavailable
        ? AgiTheme.egaMuted
        : selected
        ? AgiTheme.egaCyan
        : AgiTheme.egaWhite;
    // Always tappable: unavailable options stay selectable (muted,
    // with their reason directly underneath) so the user can inspect
    // them; Play/Export gate on the selected config's reason instead.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => _selectConfig(config),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            decoration: BoxDecoration(
              color: selected ? const Color(0xFF003344) : Colors.transparent,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: selected ? AgiTheme.egaCyan : AgiTheme.egaBorder,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  selected
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  size: 18,
                  color: color,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _configLabel(config),
                    style: TextStyle(fontSize: 13, color: color),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (unavailable)
          Padding(
            padding: const EdgeInsets.only(left: 34, top: 2, bottom: 4),
            child: Text(
              unavailableReason,
              style: const TextStyle(fontSize: 11, color: AgiTheme.egaRed),
            ),
          ),
        if (selected) _buildLegacySubmenu(config),
      ],
    );
  }

  Widget _buildLegacySubmenu(SciSoundConfig config) {
    switch (config) {
      case SciSoundConfig.legacyEnhanced:
        return Padding(
          padding: const EdgeInsets.only(left: 34, top: 4, bottom: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Enhanced Waveform:',
                style: TextStyle(color: AgiTheme.egaMuted, fontSize: 11),
              ),
              const SizedBox(height: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFF21262D),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AgiTheme.egaBorder),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<WaveformType>(
                    value: _waveform,
                    isExpanded: true,
                    dropdownColor: AgiTheme.egaCardSurface,
                    style: const TextStyle(
                      color: AgiTheme.egaAmber,
                      fontSize: 12,
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: WaveformType.pulseWidthModulation,
                        child: Text('PWM Square Wave'),
                      ),
                      DropdownMenuItem(
                        value: WaveformType.square,
                        child: Text('Square Wave'),
                      ),
                      DropdownMenuItem(
                        value: WaveformType.sawtooth,
                        child: Text('Sawtooth Wave'),
                      ),
                      DropdownMenuItem(
                        value: WaveformType.sine,
                        child: Text('Sine Wave'),
                      ),
                      DropdownMenuItem(
                        value: WaveformType.triangle,
                        child: Text('Triangle Wave'),
                      ),
                    ],
                    onChanged: (v) {
                      if (v != null) {
                        setState(() => _waveform = v);
                        _applyLegacyLive();
                      }
                    },
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  const Text(
                    'Reverb DSP: ',
                    style: TextStyle(color: AgiTheme.egaMuted, fontSize: 11),
                  ),
                  const Spacer(),
                  Switch(
                    value: _enableReverb,
                    activeThumbColor: AgiTheme.egaAmber,
                    onChanged: (v) {
                      setState(() => _enableReverb = v);
                      _applyLegacyLive();
                    },
                  ),
                ],
              ),
              if (_enableReverb)
                Row(
                  children: [
                    const Text(
                      'Wet Mix:',
                      style: TextStyle(color: AgiTheme.egaMuted, fontSize: 10),
                    ),
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 2,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 5,
                          ),
                        ),
                        child: Slider(
                          value: _reverbMix.clamp(0.05, 0.75),
                          min: 0.05,
                          max: 0.75,
                          activeColor: AgiTheme.egaAmber,
                          inactiveColor: AgiTheme.egaBorder,
                          onChanged: (v) => setState(() => _reverbMix = v),
                          onChangeEnd: (_) => _applyLegacyLive(),
                        ),
                      ),
                    ),
                    Text(
                      '${(_reverbMix * 100).round()}%',
                      style: const TextStyle(
                        color: AgiTheme.egaMuted,
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
            ],
          ),
        );
      case SciSoundConfig.legacyFm:
        return Padding(
          padding: const EdgeInsets.only(left: 34, top: 4, bottom: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'FM Preset:',
                style: TextStyle(color: AgiTheme.egaMuted, fontSize: 11),
              ),
              const SizedBox(height: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFF21262D),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AgiTheme.egaBorder),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: agiFmPresetForId(_fmPresetId).id,
                    isExpanded: true,
                    dropdownColor: AgiTheme.egaCardSurface,
                    style: const TextStyle(
                      color: AgiTheme.egaAmber,
                      fontSize: 12,
                    ),
                    items: kAgiFmPresets.map((preset) {
                      return DropdownMenuItem<String>(
                        value: preset.id,
                        child: Text(preset.displayName),
                      );
                    }).toList(),
                    onChanged: (v) {
                      if (v != null) {
                        setState(() => _fmPresetId = v);
                        _applyLegacyLive();
                      }
                    },
                  ),
                ),
              ),
              const SizedBox(height: 8),
              _buildSciFmSlider(
                label: 'FM Gain:',
                value: _fmGain,
                onChanged: (v) => setState(() => _fmGain = v),
                onChangeEnd: (_) => _applyLegacyLive(),
              ),
              _buildSciFmSlider(
                label: 'Noise Gain:',
                value: _fmNoiseGain,
                onChanged: (v) => setState(() => _fmNoiseGain = v),
                onChangeEnd: (_) => _applyLegacyLive(),
              ),
              Row(
                children: [
                  const Text(
                    'Noise:',
                    style: TextStyle(color: AgiTheme.egaMuted, fontSize: 11),
                  ),
                  const Spacer(),
                  DropdownButtonHideUnderline(
                    child: DropdownButton<AgiFmNoiseSource>(
                      value: _fmNoiseSource,
                      dropdownColor: AgiTheme.egaCardSurface,
                      style: const TextStyle(
                        color: AgiTheme.egaAmber,
                        fontSize: 11,
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: AgiFmNoiseSource.tandy,
                          child: Text('Tandy noise'),
                        ),
                        DropdownMenuItem(
                          value: AgiFmNoiseSource.off,
                          child: Text('Off'),
                        ),
                      ],
                      onChanged: (v) {
                        if (v != null) {
                          setState(() => _fmNoiseSource = v);
                          _applyLegacyLive();
                        }
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                'Per-Voice (gain / pan):',
                style: TextStyle(color: AgiTheme.egaMuted, fontSize: 11),
              ),
              for (var i = 0; i < 3; i++) _buildSciFmVoiceRow(i),
            ],
          ),
        );
      case SciSoundConfig.legacyTandy:
        return Padding(
          padding: const EdgeInsets.only(left: 34, top: 4, bottom: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Per-Voice (gain / pan):',
                style: TextStyle(color: AgiTheme.egaMuted, fontSize: 11),
              ),
              for (var i = 0; i < 3; i++) _buildSciFmVoiceRow(i),
            ],
          ),
        );
      case SciSoundConfig.legacyPcSpeaker:
        return const Padding(
          padding: EdgeInsets.only(left: 34, top: 4, bottom: 8),
          child: Text(
            'Single-channel mixdown — no per-voice controls.',
            style: TextStyle(
              color: AgiTheme.egaMuted,
              fontSize: 11,
              fontStyle: FontStyle.italic,
            ),
          ),
        );
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _buildSciFmSlider({
    required String label,
    required double value,
    required ValueChanged<double> onChanged,
    ValueChanged<double>? onChangeEnd,
  }) {
    return Row(
      children: [
        Text(
          label,
          style: const TextStyle(color: AgiTheme.egaMuted, fontSize: 11),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
            ),
            child: Slider(
              value: value.clamp(0.0, 2.0),
              min: 0.0,
              max: 2.0,
              activeColor: AgiTheme.egaAmber,
              inactiveColor: AgiTheme.egaBorder,
              onChanged: onChanged,
              onChangeEnd: onChangeEnd,
            ),
          ),
        ),
        Text(
          '${value.toStringAsFixed(2)}x',
          style: const TextStyle(color: AgiTheme.egaMuted, fontSize: 10),
        ),
      ],
    );
  }

  Widget _buildSciFmVoiceRow(int index) {
    final pan = _voicePans[index];
    final panLabel = pan < 0.34
        ? 'L'
        : pan > 0.66
        ? 'R'
        : 'C';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            SizedBox(
              width: 24,
              child: Text(
                'V${index + 1}',
                style: const TextStyle(
                  color: AgiTheme.egaCyan,
                  fontWeight: FontWeight.bold,
                  fontSize: 11,
                ),
              ),
            ),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 2,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 5,
                  ),
                ),
                child: Slider(
                  value: _voiceGains[index].clamp(0.0, 2.0),
                  min: 0.0,
                  max: 2.0,
                  activeColor: AgiTheme.egaAmber,
                  inactiveColor: AgiTheme.egaBorder,
                  onChanged: (v) => setState(() => _voiceGains[index] = v),
                  onChangeEnd: (_) => _applyLegacyLive(),
                ),
              ),
            ),
            Text(
              '${_voiceGains[index].toStringAsFixed(2)}x',
              style: const TextStyle(color: AgiTheme.egaMuted, fontSize: 10),
            ),
          ],
        ),
        Row(
          children: [
            const SizedBox(width: 24),
            const Text(
              'L',
              style: TextStyle(fontSize: 10, color: AgiTheme.egaMuted),
            ),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 2,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 5,
                  ),
                ),
                child: Slider(
                  value: pan.clamp(0.0, 1.0),
                  min: 0.0,
                  max: 1.0,
                  activeColor: AgiTheme.egaAmber,
                  inactiveColor: AgiTheme.egaBorder,
                  onChanged: (v) => setState(() => _voicePans[index] = v),
                  onChangeEnd: (_) => _applyLegacyLive(),
                ),
              ),
            ),
            const Text(
              'R',
              style: TextStyle(fontSize: 10, color: AgiTheme.egaMuted),
            ),
            const SizedBox(width: 4),
            SizedBox(
              width: 14,
              child: Text(
                panLabel,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: AgiTheme.egaCyan,
                  fontWeight: FontWeight.bold,
                  fontSize: 11,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _sampleInfo(SciMidiSample sample) {
    final seconds = sample.isPlayable
        ? (sample.durationTicks / 60).toStringAsFixed(1)
        : '0.0';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _trackInfoRow('Sample rate', '${sample.sampleRate ?? 0} Hz'),
        _trackInfoRow('Sample length', '${sample.sampleLength ?? 0}'),
        _trackInfoRow('PCM bytes', '${sample.pcmBytes.length}'),
        _trackInfoRow('Playable bytes', '${sample.playableLength}'),
        _trackInfoRow('Duration', '$seconds s'),
        _trackInfoRow('Playable', sample.isPlayable ? 'yes' : 'no'),
      ],
    );
  }

  Widget _trackInfoRow(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 110,
          child: Text(
            label,
            style: const TextStyle(fontSize: 12, color: AgiTheme.egaMuted),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(fontSize: 12, color: AgiTheme.egaWhite),
          ),
        ),
      ],
    ),
  );

  Widget _trackInfo(SciMidiTrack track) {
    final channels =
        track.events.map((e) => e.channel).where((c) => c >= 0).toSet().toList()
          ..sort();
    final seconds = (track.totalTicks / 60).toStringAsFixed(1);
    final format =
        '${track.soundFormat.name} / ${track.variant.name}'
        '${track.sci1TrackType != null ? ' / type 0x${track.sci1TrackType!.toRadixString(16).padLeft(2, '0').toUpperCase()}' : ''}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _trackInfoRow('Format', format),
        _trackInfoRow('Total ticks', '${track.totalTicks}'),
        _trackInfoRow('Duration', '$seconds s'),
        _trackInfoRow('Events', '${track.events.length}'),
        _trackInfoRow('Channels', channels.join(', ')),
        _trackInfoRow('Cues', '${track.cues.length}'),
        _trackInfoRow('Loop tick', track.loopTick?.toString() ?? 'none'),
        _trackInfoRow('Digital sample', track.hasDigitalSample ? 'yes' : 'no'),
      ],
    );
  }
}
