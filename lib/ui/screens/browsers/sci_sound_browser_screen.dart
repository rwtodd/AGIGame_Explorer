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
import 'package:flutter_agigame/audio/opl/sci_adlib_patch.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_pcm_source.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_renderer.dart';
import 'package:flutter_agigame/audio/pcm_synthesizer.dart';
import 'package:flutter_agigame/audio/sci_midi_file_builder.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';
import 'package:flutter_agigame/sci/engine/sci_sound.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/ui/core/theme.dart';
import 'package:flutter_agigame/ui/providers/game_launcher_provider.dart';
import 'package:flutter_agigame/ui/providers/settings_provider.dart';

/// Playback/export renditions offered by the SCI sound browser.
enum SciSoundConfig { adLib, mt32, legacy }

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
  SciSoundConfig _selectedConfig = SciSoundConfig.adLib;

  late final AgiSoundPlayer _player;

  // Per-screen cached globals (bank / MT-32 patch / ROMs), loaded once.
  bool _globalsLoaded = false;
  SciAdlibBank? _adLibBank;
  SciMt32Patch? _mt32Patch;
  String? _mt32PatchReason;
  Mt32RomSet? _mt32Roms;

  // Lazily opened MT-32 session for this screen's lifetime.
  Mt32SynthSession? _mt32Session;
  SciMt32Driver? _mt32Driver;
  String? _mt32SessionError;

  // Parse cache keyed by (soundNumber, config); failures cached as reasons.
  final Map<(int, SciSoundConfig), SciParsedSound?> _parseCache = {};
  final Map<(int, SciSoundConfig), String> _parseErrors = {};

  @override
  void initState() {
    super.initState();
    _player = widget.soundPlayer ?? AgiSoundPlayer();
    _player.setVolume(0.8);
    _player.onFinished = () {
      if (mounted) setState(() {});
    };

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
      _selectedConfig = _firstAvailableConfig(vol, _selectedSoundNumber) ??
          SciSoundConfig.legacy;
    }
  }

  @override
  void dispose() {
    _player.stop();
    if (widget.soundPlayer == null) {
      _player.dispose();
    }
    try {
      _mt32Session?.dispose();
    } catch (_) {
      // Session already torn down; nothing else to release.
    }
    _mt32Session = null;
    _mt32Driver = null;
    super.dispose();
  }

  List<int> _soundNumbers(SciVolumeManager vol) => vol.resourceMap
      .entriesForType(SciResourceType.sound)
      .map((e) => e.id.number)
      .toList()
    ..sort();

  // ---- settings helpers (guarded; the browser must build without them) ----

  SciMt32Backend _mt32Backend() {
    try {
      return SciMt32Backend.fromName(
          ref.read(settingsProvider).audio.mt32Backend);
    } catch (_) {
      return SciMt32Backend.dart;
    }
  }

  String _mt32RomDirectory() {
    try {
      return ref.read(settingsProvider).audio.mt32RomDirectory;
    } catch (_) {
      return '';
    }
  }

  String _mt32Label() =>
      'MT-32 (${_mt32Backend().name.toUpperCase()})';

  String _configLabel(SciSoundConfig config) => switch (config) {
        SciSoundConfig.adLib => 'AdLib / Sound Blaster (OPL2)',
        SciSoundConfig.mt32 => _mt32Label(),
        SciSoundConfig.legacy => 'Legacy (tone synth)',
      };

  // ---- cached globals ----

  void _ensureGlobals(SciVolumeManager vol) {
    if (_globalsLoaded) return;
    _globalsLoaded = true;
    try {
      _adLibBank = sciLoadAdlibBank(vol).bank;
    } catch (_) {
      _adLibBank = null;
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
      SciVolumeManager vol, int number, SciSoundConfig config) {
    final key = (number, config);
    if (_parseCache.containsKey(key)) return _parseCache[key];
    SciParsedSound? parsed;
    if (config == SciSoundConfig.legacy) {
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
      final trackType = config == SciSoundConfig.mt32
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
    switch (config) {
      case SciSoundConfig.adLib:
        if (_adLibBank == null) {
          return 'No AdLib patch bank (patch.003) in this game';
        }
        return _parsedFor(vol, number, config) == null
            ? (_parseErrors[(number, config)] ?? 'AdLib rendition unavailable')
            : null;
      case SciSoundConfig.mt32:
        if (_mt32Patch == null) {
          return _mt32PatchReason ?? 'No MT-32 patch in this game';
        }
        if (_mt32Roms == null) {
          return 'MT-32 ROMs not found (set the ROM directory in A/V settings)';
        }
        return _parsedFor(vol, number, config) == null
            ? (_parseErrors[(number, config)] ?? 'MT-32 rendition unavailable')
            : null;
      case SciSoundConfig.legacy:
        return _parsedFor(vol, number, config) == null
            ? (_parseErrors[(number, config)] ?? 'Legacy rendition unavailable')
            : null;
    }
  }

  SciSoundConfig? _firstAvailableConfig(SciVolumeManager vol, int number) {
    for (final config in SciSoundConfig.values) {
      if (_unavailableReason(vol, number, config) == null) return config;
    }
    return null;
  }

  // ---- MT-32 session ----

  bool _ensureMt32Session() {
    if (_mt32Session != null && _mt32Driver != null) return true;
    final vol = ref.read(launcherProvider).sciVolumeManager;
    if (vol == null) return false;
    _ensureGlobals(vol);
    final patch = _mt32Patch;
    final roms = _mt32Roms;
    if (patch == null) {
      _mt32SessionError = _mt32PatchReason ?? 'No MT-32 patch in this game';
      _showError('MT-32 unavailable: $_mt32SessionError');
      return false;
    }
    if (roms == null) {
      _mt32SessionError =
          'MT-32 ROMs not found (set the ROM directory in A/V settings)';
      _showError('MT-32 unavailable: $_mt32SessionError');
      return false;
    }
    Mt32SynthSession? session;
    try {
      session = switch (_mt32Backend()) {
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
      _mt32Session = session;
      _mt32Driver = driver;
      _mt32SessionError = null;
      return true;
    } catch (e) {
      _mt32SessionError = '$e';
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
      if (_unavailableReason(vol, number, _selectedConfig) != null) {
        _selectedConfig =
            _firstAvailableConfig(vol, number) ?? _selectedConfig;
      }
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
        case SciSoundConfig.adLib:
          final track = parsed.track;
          final bank = _adLibBank;
          if (track == null || bank == null) return;
          await _player.playPcmSource(
            SciAdLibPcmSource(track, bank),
            totalTicks: track.totalTicks,
          );
        case SciSoundConfig.mt32:
          final track = parsed.track;
          if (track == null) return;
          if (!_ensureMt32Session()) {
            if (mounted) setState(() {});
            return;
          }
          await _player.playPcmSource(
            SciMt32PcmSource(track, driver: _mt32Driver!, synth: _mt32Session!),
            totalTicks: track.totalTicks,
          );
        case SciSoundConfig.legacy:
          await _player.play(parsed.sound);
      }
    } catch (e) {
      _showError('Play failed: $e');
    }
    if (mounted) setState(() {});
  }

  // ---- exports ----

  Future<void> _exportWav() async {
    final vol = ref.read(launcherProvider).sciVolumeManager;
    if (vol == null) return;
    final parsed = _parsedFor(vol, _selectedSoundNumber, _selectedConfig);
    if (parsed == null) return;
    try {
      final Uint8List wavBytes;
      switch (_selectedConfig) {
        case SciSoundConfig.adLib:
          final track = parsed.track;
          final bank = _adLibBank;
          if (track == null || bank == null) return;
          wavBytes = sciAdLibRenderToWav(sciAdLibRenderTrack(track, bank));
        case SciSoundConfig.mt32:
          final track = parsed.track;
          final patch = _mt32Patch;
          if (track == null || patch == null) return;
          if (!_ensureMt32Session()) {
            if (mounted) setState(() {});
            return;
          }
          wavBytes =
              sciMt32RenderToWav(sciMt32RenderTrack(track, patch, _mt32Session!));
        case SciSoundConfig.legacy:
          wavBytes =
              PcmSynthesizer(const SynthesizerConfig()).renderWav(parsed.sound);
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
    final reasons = {
      for (final c in SciSoundConfig.values)
        c: _unavailableReason(vol, _selectedSoundNumber, c),
    };
    final selectedReason = reasons[_selectedConfig];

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
                  for (final config in SciSoundConfig.values)
                    _configOption(config, reasons[config] == null),
                  const SizedBox(height: 4),
                  for (final config in SciSoundConfig.values)
                    if (reasons[config] != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Text(
                          '${_configLabel(config)}: ${reasons[config]}',
                          style: const TextStyle(
                              fontSize: 11, color: AgiTheme.egaRed),
                        ),
                      ),
                  if (_selectedConfig == SciSoundConfig.mt32 &&
                      _mt32SessionError != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      _mt32SessionError!,
                      style: const TextStyle(
                          fontSize: 11, color: AgiTheme.egaRed),
                    ),
                  ],
                  const SizedBox(height: 20),
                  _sectionTitle('TRACK INFO'),
                  const SizedBox(height: 8),
                  if (track != null)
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
                    onPressed: track != null ? _exportMidi : null,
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
                child: track != null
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

  Widget _configOption(SciSoundConfig config, bool enabled) {
    final selected = config == _selectedConfig;
    final color = !enabled
        ? AgiTheme.egaMuted
        : selected
            ? AgiTheme.egaCyan
            : AgiTheme.egaWhite;
    return InkWell(
      onTap: enabled ? () => _selectConfig(config) : null,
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
