import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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
import 'package:flutter_agigame/audio/pcm_synthesizer.dart';
import 'package:flutter_agigame/audio/sci_digital_sample_source.dart';
import 'package:flutter_agigame/audio/sci_midi_file_builder.dart';
import 'package:flutter_agigame/audio/wav_encoder.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';
import 'package:flutter_agigame/sci/engine/sci_sound.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/ui/core/theme.dart';
import 'package:flutter_agigame/ui/models/user_settings.dart';
import 'package:flutter_agigame/ui/providers/game_launcher_provider.dart';
import 'package:flutter_agigame/ui/providers/settings_provider.dart';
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
  legacyEnhancedReverb,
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

  // Browser-local FM state (initialized from settings in initState,
  // never written back), mirroring the AGI sound browser.
  String _fmPresetId = 'neutralKeys';
  double _fmGain = 1.0;
  double _fmNoiseGain = 1.0;
  AgiFmNoiseSource _fmNoiseSource = AgiFmNoiseSource.tandy;
  List<double> _voiceGains = List<double>.from(kDefaultVoiceGains);
  List<double> _voicePans = List<double>.from(kDefaultVoicePans);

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
    _player.setVolume(0.8);
    _player.onFinished = () {
      if (mounted) setState(() {});
    };

    // Initialize browser-local FM state from global settings once
    // (local copy only), mirroring the AGI sound browser.
    try {
      final audio = ref.read(settingsProvider).audio;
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
    _player.stop();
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

  List<int> _soundNumbers(SciVolumeManager vol) => vol.resourceMap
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
        SciSoundConfig.legacyEnhancedReverb => 'Legacy — Enhanced + Reverb',
        SciSoundConfig.legacyFm => 'Legacy — FM Presets (OPL2)',
      };

  _RenditionGroup _groupFor(SciSoundConfig config) => switch (config) {
        SciSoundConfig.adLibStereo ||
        SciSoundConfig.adLibMono =>
          _RenditionGroup.adLib,
        SciSoundConfig.digitalSample => _RenditionGroup.digital,
        SciSoundConfig.mt32Dart ||
        SciSoundConfig.mt32Ffi =>
          _RenditionGroup.mt32,
        SciSoundConfig.legacyTandy ||
        SciSoundConfig.legacyPcSpeaker ||
        SciSoundConfig.legacyEnhanced ||
        SciSoundConfig.legacyEnhancedReverb ||
        SciSoundConfig.legacyFm =>
          _RenditionGroup.legacy,
      };

  SciMt32Backend _backendFor(SciSoundConfig config) =>
      config == SciSoundConfig.mt32Ffi
          ? SciMt32Backend.ffi
          : SciMt32Backend.dart;

  bool get _isMt32 =>
      _groupFor(_selectedConfig) == _RenditionGroup.mt32;
  bool get _isDigital => _selectedConfig == SciSoundConfig.digitalSample;

  /// Kernel AdLib profile rule (`SciKernel._startSlotAudio`): early
  /// SCI0 volumes use the early profile, everything else late.
  SciAdlibProfile _adLibProfile(SciVolumeManager vol) =>
      vol.isEarlySci0 ? SciAdlibProfile.sci0Early : SciAdlibProfile.sci0Late;

  SoundRenderMethod _legacyMethod(SciSoundConfig config) => switch (config) {
        SciSoundConfig.legacyTandy => SoundRenderMethod.tandy3VoiceNoise,
        SciSoundConfig.legacyPcSpeaker =>
          SoundRenderMethod.ibmPcSingleChannel,
        SciSoundConfig.legacyEnhanced ||
        SciSoundConfig.legacyEnhancedReverb =>
          SoundRenderMethod.enhanced,
        SciSoundConfig.legacyFm => SoundRenderMethod.fmPresets,
        _ => SoundRenderMethod.tandy3VoiceNoise,
      };

  SynthesizerConfig _legacyConfig(SciSoundConfig config) =>
      buildSoundBrowserConfig(
        method: _legacyMethod(config),
        enableReverb: config == SciSoundConfig.legacyEnhancedReverb,
        reverbMix: 0.28,
        masterVolume: 0.8,
        fmPresetId: _fmPresetId,
        fmGain: _fmGain,
        fmNoiseGain: _fmNoiseGain,
        fmNoiseSource: _fmNoiseSource,
        voiceGains: _voiceGains,
        voicePans: _voicePans,
      );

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
          SciVolumeManager vol, int number, SciSoundConfig config) =>
      _parsedForGroup(vol, number, _groupFor(config));

  SciParsedSound? _parsedForGroup(
      SciVolumeManager vol, int number, _RenditionGroup group) {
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
      SciVolumeManager vol, int number, SciSoundConfig config) {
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
    setState(() {
      _selectedSoundNumber = number;
      // The selected config deliberately persists: availability is
      // per-sound, selection is the user's.
    });
  }

  void _selectConfig(SciSoundConfig config) {
    _player.stop();
    setState(() {
      _selectedConfig = config;
    });
  }

  void _stopPlayback() {
    _player.stop();
    if (mounted) setState(() {});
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
    try {
      switch (_selectedConfig) {
        case SciSoundConfig.adLibStereo:
        case SciSoundConfig.adLibMono:
          final track = parsed.track;
          final bank = _adLibBank;
          if (track == null || bank == null) return;
          // Mirror the kernel: explicit profile from the volume,
          // stereo dual-OPL2 for the as-in-game rendition.
          await _player.playPcmSource(
            SciAdLibPcmSource(
              track,
              bank,
              profile: _adLibProfile(vol),
              stereoDualOpl2:
                  _selectedConfig == SciSoundConfig.adLibStereo,
            ),
            totalTicks: track.totalTicks,
          );
        case SciSoundConfig.digitalSample:
          final sample = parsed.track?.sample;
          if (sample == null || !sample.isPlayable) return;
          await _player.playPcmSource(
            SciDigitalSamplePcmSource(sample),
            totalTicks: sample.durationTicks,
          );
        case SciSoundConfig.mt32Dart:
        case SciSoundConfig.mt32Ffi:
          final track = parsed.track;
          if (track == null) return;
          final backend = _backendFor(_selectedConfig);
          if (!_ensureMt32Session(backend)) {
            if (mounted) setState(() {});
            return;
          }
          final slot = _slotFor(backend);
          await _player.playPcmSource(
            SciMt32PcmSource(track, driver: slot.driver!, synth: slot.session!),
            totalTicks: track.totalTicks,
          );
        case SciSoundConfig.legacyTandy:
        case SciSoundConfig.legacyPcSpeaker:
        case SciSoundConfig.legacyEnhanced:
        case SciSoundConfig.legacyEnhancedReverb:
        case SciSoundConfig.legacyFm:
          await _player.play(parsed.sound,
              config: _legacyConfig(_selectedConfig));
      }
    } catch (e) {
      _showError('Play failed: $e');
    }
    if (mounted) setState(() {});
  }

  // ---- exports ----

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
          final track = parsed.track;
          final bank = _adLibBank;
          if (track == null || bank == null) return;
          wavBytes = sciAdLibRenderToWav(sciAdLibRenderTrack(
            track,
            bank,
            stereo: _selectedConfig == SciSoundConfig.adLibStereo,
            profile: _adLibProfile(vol),
          ));
        case SciSoundConfig.digitalSample:
          final sample = parsed.track?.sample;
          if (sample == null || !sample.isPlayable) return;
          wavBytes = _renderDigitalWav(sample);
        case SciSoundConfig.mt32Dart:
        case SciSoundConfig.mt32Ffi:
          final track = parsed.track;
          final patch = _mt32Patch;
          if (track == null || patch == null) return;
          final backend = _backendFor(_selectedConfig);
          if (!_ensureMt32Session(backend)) {
            if (mounted) setState(() {});
            return;
          }
          wavBytes = sciMt32RenderToWav(
              sciMt32RenderTrack(track, patch, _slotFor(backend).session!));
        case SciSoundConfig.legacyTandy:
        case SciSoundConfig.legacyPcSpeaker:
        case SciSoundConfig.legacyEnhanced:
        case SciSoundConfig.legacyEnhancedReverb:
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
    final track = parsed?.track;
    if (track == null) return;
    try {
      final midiBytes =
          buildSciMidiFile(track, soundNumber: _selectedSoundNumber);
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
    return Scaffold(
      backgroundColor: AgiTheme.egaBlack,
      appBar: vol == null ? _buildAppBar(const []) : _buildAppBar(_soundNumbers(vol)),
      body: vol == null
          ? const Center(
              child: Text(
                'No SCI game loaded',
                style: TextStyle(color: AgiTheme.egaWhite, fontSize: 16),
              ),
            )
          : _buildBody(vol),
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
    );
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
      ('LEGACY SYNTH', [
        SciSoundConfig.legacyTandy,
        SciSoundConfig.legacyPcSpeaker,
        SciSoundConfig.legacyEnhanced,
        SciSoundConfig.legacyEnhancedReverb,
        SciSoundConfig.legacyFm,
      ]),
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
                          fontSize: 11, color: AgiTheme.egaRed),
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
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: track != null && selectedReason == null
                              ? _togglePlayPause
                              : null,
                          icon: Icon(_player.isPlaying
                              ? Icons.pause
                              : Icons.play_arrow),
                          label:
                              Text(_player.isPlaying ? 'Pause' : 'Play'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _stopPlayback,
                          icon: const Icon(Icons.stop),
                          label: const Text('Stop'),
                        ),
                      ),
                    ],
                  ),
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
                    onPressed:
                        track != null && !_isDigital ? _exportMidi : null,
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
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: sample != null && sample.isPlayable
                    ? Text(
                        'SOUND $_selectedSoundNumber\n${_configLabel(_selectedConfig)}\n${sample.durationTicks} ticks',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: AgiTheme.egaWhite,
                          fontSize: 18,
                          height: 1.6,
                        ),
                      )
                    : track != null && !_isDigital
                        ? Text(
                            'SOUND $_selectedSoundNumber\n${_configLabel(_selectedConfig)}\n${track.totalTicks} ticks',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: AgiTheme.egaWhite,
                          fontSize: 18,
                          height: 1.6,
                        ),
                      )
                    : Text(
                        selectedReason ??
                            'Sound $_selectedSoundNumber unavailable',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: AgiTheme.egaMuted, fontSize: 14),
                      ),
              ),
            ),
          ),
        ),
      ],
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
      ],
    );
  }

  Widget _sampleInfo(SciMidiSample sample) {
    final seconds =
        sample.isPlayable ? (sample.durationTicks / 60).toStringAsFixed(1) : '0.0';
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
                style:
                    const TextStyle(fontSize: 12, color: AgiTheme.egaWhite),
              ),
            ),
          ],
        ),
      );

  Widget _trackInfo(SciMidiTrack track) {
    final channels = track.events
        .map((e) => e.channel)
        .where((c) => c >= 0)
        .toSet()
        .toList()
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
        _trackInfoRow(
            'Digital sample', track.hasDigitalSample ? 'yes' : 'no'),
      ],
    );
  }
}
