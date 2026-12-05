import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_agigame/audio/agi_fm_adapter.dart';
import 'package:flutter_agigame/audio/agi_sound_player.dart';
import 'package:flutter_agigame/audio/pcm_synthesizer.dart';
import 'package:flutter_agigame/domain/sierra_game_session.dart';
import 'package:flutter_agigame/domain/sound.dart';
import 'package:flutter_agigame/engine/agi_game_engine.dart';
import 'package:flutter_agigame/sci/engine/sci_game_engine.dart';
import 'package:flutter_agigame/sci/engine/sci_sound.dart';
import 'package:flutter_agigame/ui/core/theme.dart';
import 'package:flutter_agigame/ui/providers/settings_provider.dart';
import 'package:flutter_agigame/ui/widgets/agi_picture_canvas.dart';

/// Available tabs in the sidebar slideout panel.
enum SidebarPanelTab {
  audio,
  video,
  ai,
}

/// Slide-out options panel docked next to the left sidebar in [GameScreen].
class SidebarSlideoutPanel extends ConsumerStatefulWidget {
  final bool isOpen;
  final SidebarPanelTab activeTab;
  final AgiGameEngine? engine;
  final SierraGameSession? session;
  final ValueChanged<SidebarPanelTab> onTabChanged;
  final VoidCallback onClose;

  // Video options callbacks/state
  final bool showCrtShader;
  final ValueChanged<bool> onCrtShaderChanged;
  final bool showPixelGrid;
  final ValueChanged<bool> onPixelGridChanged;
  final bool renderBlackTextBackgrounds;
  final ValueChanged<bool> onRenderBlackTextBackgroundsChanged;
  final bool correctAspectRatio;
  final ValueChanged<bool> onAspectRatioChanged;
  final bool strictIntegerScaling;
  final ValueChanged<bool> onStrictIntegerScalingChanged;
  final AgiPictureRenderMode renderMode;
  final ValueChanged<AgiPictureRenderMode> onRenderModeChanged;

  const SidebarSlideoutPanel({
    super.key,
    required this.isOpen,
    required this.activeTab,
    this.engine,
    this.session,
    required this.onTabChanged,
    required this.onClose,
    required this.showCrtShader,
    required this.onCrtShaderChanged,
    required this.showPixelGrid,
    required this.onPixelGridChanged,
    required this.renderBlackTextBackgrounds,
    required this.onRenderBlackTextBackgroundsChanged,
    required this.correctAspectRatio,
    required this.onAspectRatioChanged,
    required this.strictIntegerScaling,
    required this.onStrictIntegerScalingChanged,
    required this.renderMode,
    required this.onRenderModeChanged,
  });

  @override
  ConsumerState<SidebarSlideoutPanel> createState() => _SidebarSlideoutPanelState();
}

class _SidebarSlideoutPanelState extends ConsumerState<SidebarSlideoutPanel> {
  AgiSoundPlayer? _previewPlayer;
  bool _isPlayingPreview = false;

  SierraGameSession? get _effectiveSession => widget.session ?? widget.engine;

  final TextEditingController _endpointController = TextEditingController();
  bool _isTestingServer = false;
  String? _serverTestResult;
  bool _serverTestSuccess = false;

  @override
  void initState() {
    super.initState();
    _endpointController.text = widget.engine?.sidecarManager.endpoint.toString() ?? '';

    // Initialize preview player for synthesizer testing
    _previewPlayer = AgiSoundPlayer();
    _previewPlayer!.initialize();
    _previewPlayer!.onFinished = () {
      if (mounted) {
        setState(() {
          _isPlayingPreview = false;
        });
      }
    };
  }

  @override
  void dispose() {
    _previewPlayer?.dispose();
    _endpointController.dispose();
    super.dispose();
  }

  void _safeSetSoundMode(AgiSoundMode mode) {
    try {
      ref.read(settingsProvider.notifier).setSoundMode(mode);
    } catch (_) {
      // Safe fallback if mounted without ProviderScope in unit tests
    }
  }

  void _safeSetSciMusicDevice(SciMusicDevice device) {
    try {
      ref.read(settingsProvider.notifier).setSciMusicDevice(device);
    } catch (_) {
      // Safe fallback if mounted without ProviderScope in unit tests
    }
  }

  void _safeSetSynthesizerConfig(SynthesizerConfig config) {
    try {
      ref.read(settingsProvider.notifier).setSynthesizerConfig(config);
    } catch (_) {
      // Safe fallback if mounted without ProviderScope in unit tests
    }
  }

  /// Applies a synthesizer config the same way every other synth setting
  /// does: live to the session and persisted via the settings notifier
  /// (which also syncs the FM fields from the config).
  void _applySynthConfig(SynthesizerConfig config) {
    _effectiveSession?.setSynthesizerConfig(config);
    _safeSetSynthesizerConfig(config);
  }

  /// Synthesizes and plays a short preview arpeggio/melody using the active synthesizer config.
  Future<void> _playTestSound() async {
    if (_previewPlayer == null) return;
    final session = _effectiveSession;
    if (session == null) return;

    if (_isPlayingPreview) {
      _previewPlayer!.stop();
      setState(() {
        _isPlayingPreview = false;
      });
      return;
    }

    AgiSound soundToPlay;

    // Check if the loaded game has sounds to preview
    if (widget.engine?.resourceLoader != null &&
        widget.engine!.resourceLoader!.presentSoundNumbers.isNotEmpty) {
      final soundNum = widget.engine!.resourceLoader!.presentSoundNumbers.first;
      soundToPlay = widget.engine!.resourceLoader!.loadSound(soundNum);
    } else {
      // Generate a dynamic preview sound (3-voice C Major fanfare)
      soundToPlay = _generatePreviewFanfare();
    }

    final config = session.synthesizerConfig;
    setState(() {
      _isPlayingPreview = true;
    });

    try {
      await _previewPlayer!.play(soundToPlay, config: config);
    } catch (e) {
      if (mounted) {
        setState(() {
          _isPlayingPreview = false;
        });
      }
    }
  }

  /// Generates a synthetic 3-voice fanfare [AgiSound] for previewing synthesizer modes.
  AgiSound _generatePreviewFanfare() {
    final track0 = ToneChannel(notes: const [
      AgiNote(startTime: 0, duration: 12, frequencyCount: 852, attenuation: 2), // C4
      AgiNote(startTime: 12, duration: 12, frequencyCount: 676, attenuation: 2), // E4
      AgiNote(startTime: 24, duration: 12, frequencyCount: 569, attenuation: 2), // G4
      AgiNote(startTime: 36, duration: 30, frequencyCount: 426, attenuation: 1), // C5
      AgiNote(startTime: 66, duration: 6, frequencyCount: 0, attenuation: 15),   // rest
    ]);
    final track1 = ToneChannel(notes: const [
      AgiNote(startTime: 0, duration: 24, frequencyCount: 1704, attenuation: 3), // C3
      AgiNote(startTime: 24, duration: 24, frequencyCount: 1138, attenuation: 3), // G3
      AgiNote(startTime: 48, duration: 24, frequencyCount: 852, attenuation: 2),  // C4
    ]);
    final track2 = ToneChannel(notes: const [
      AgiNote(startTime: 0, duration: 12, frequencyCount: 0, attenuation: 15),
      AgiNote(startTime: 12, duration: 12, frequencyCount: 852, attenuation: 3),
      AgiNote(startTime: 24, duration: 12, frequencyCount: 676, attenuation: 3),
      AgiNote(startTime: 36, duration: 30, frequencyCount: 569, attenuation: 2),
      AgiNote(startTime: 66, duration: 6, frequencyCount: 0, attenuation: 15),
    ]);

    return AgiSound(
      voices: [track0, track1, track2],
    );
  }

  @override
  Widget build(BuildContext context) {
    const panelWidth = 330.0;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeInOutCubic,
      width: widget.isOpen ? panelWidth : 0.0,
      decoration: const BoxDecoration(
        color: AgiTheme.egaDarkSurface,
        border: Border(
          right: BorderSide(color: AgiTheme.egaBorder, width: 1.5),
        ),
      ),
      child: widget.isOpen
          ? ClipRect(
              child: OverflowBox(
                minWidth: panelWidth,
                maxWidth: panelWidth,
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: panelWidth,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildHeader(),
                      _buildTabBar(),
                      Expanded(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          child: switch (widget.activeTab) {
                            SidebarPanelTab.audio => _buildAudioOptions(),
                            SidebarPanelTab.video => _buildVideoOptions(),
                            SidebarPanelTab.ai => _buildAiOptions(),
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )
          : const SizedBox.shrink(),
    );
  }

  Widget _buildHeader() {
    IconData headerIcon;
    String headerTitle;
    switch (widget.activeTab) {
      case SidebarPanelTab.audio:
        headerIcon = Icons.volume_up;
        headerTitle = 'AUDIO OPTIONS';
        break;
      case SidebarPanelTab.video:
        headerIcon = Icons.tv;
        headerTitle = 'VIDEO & DISPLAY';
        break;
      case SidebarPanelTab.ai:
        headerIcon = Icons.auto_awesome;
        headerTitle = 'AI COMMAND PARSER';
        break;
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: const BoxDecoration(
        color: Color(0xFF0F172A),
        border: Border(bottom: BorderSide(color: AgiTheme.egaBorder)),
      ),
      child: Row(
        children: [
          Icon(
            headerIcon,
            size: 18,
            color: AgiTheme.egaCyan,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              headerTitle,
              style: const TextStyle(
                fontFamily: 'Courier',
                fontWeight: FontWeight.bold,
                fontSize: 13,
                letterSpacing: 0.8,
                color: AgiTheme.egaWhite,
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 16, color: AgiTheme.egaMuted),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            onPressed: widget.onClose,
            tooltip: 'Close Panel (Esc)',
          ),
        ],
      ),
    );
  }

  Widget _buildTabBar() {
    return Container(
      color: const Color(0xFF131D31),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        children: [
          if (_effectiveSession?.soundPlayer != null) ...[
            Expanded(
              child: _buildTabButton(
                tab: SidebarPanelTab.audio,
                icon: Icons.music_note,
                label: 'Audio',
              ),
            ),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: _buildTabButton(
              tab: SidebarPanelTab.video,
              icon: Icons.monitor,
              label: 'Video',
            ),
          ),
          if (widget.engine != null) ...[
            const SizedBox(width: 4),
            Expanded(
              child: _buildTabButton(
                tab: SidebarPanelTab.ai,
                icon: Icons.auto_awesome,
                label: 'AI',
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTabButton({
    required SidebarPanelTab tab,
    required IconData icon,
    required String label,
  }) {
    final isActive = widget.activeTab == tab;

    return InkWell(
      onTap: () => widget.onTabChanged(tab),
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 6),
        decoration: BoxDecoration(
          color: isActive ? const Color(0xFF1E3A5F) : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: isActive ? AgiTheme.egaCyan : Colors.transparent,
            width: 1,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: isActive ? AgiTheme.egaCyan : AgiTheme.egaMuted,
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: 'Courier',
                  fontWeight: isActive ? FontWeight.bold : FontWeight.normal,
                  fontSize: 12,
                  color: isActive ? AgiTheme.egaWhite : AgiTheme.egaMuted,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ==========================================
  // AUDIO TAB
  // ==========================================

  Widget _buildAudioOptions() {
    final session = _effectiveSession;
    if (session == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(16.0),
          child: Text(
            'Audio options are planned for Stage 12.',
            textAlign: TextAlign.center,
            style: TextStyle(fontFamily: 'Courier', color: AgiTheme.egaMuted),
          ),
        ),
      );
    }
    final currentMode = session.soundMode;
    final synthConfig = session.synthesizerConfig;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (session is SciGameEngine) ...[
          _buildSciMusicDeviceSection(session),
          const SizedBox(height: 18),
          const Divider(color: AgiTheme.egaBorder, height: 1),
          const SizedBox(height: 14),
        ],
        _buildSectionTitle('OUTPUT MODE'),
        const SizedBox(height: 6),

        _buildSoundModeTile(
          mode: AgiSoundMode.off,
          title: 'Sound Off',
          subtitle: 'Mute all game sounds (Flag %f9 = 0)',
          icon: Icons.volume_off,
          isSelected: currentMode == AgiSoundMode.off,
          onTap: () {
            session.setSoundMode(AgiSoundMode.off);
            _safeSetSoundMode(AgiSoundMode.off);
          },
        ),
        const SizedBox(height: 6),

        _buildSoundModeTile(
          mode: AgiSoundMode.ibmPc,
          title: 'IBM PC Speaker',
          subtitle: 'Authentic 1-channel square wave (%v22 = 1)',
          icon: Icons.speaker,
          isSelected: currentMode == AgiSoundMode.ibmPc,
          onTap: () {
            session.setSoundMode(AgiSoundMode.ibmPc);
            _safeSetSoundMode(AgiSoundMode.ibmPc);
          },
        ),
        const SizedBox(height: 6),

        _buildSoundModeTile(
          mode: AgiSoundMode.pcJr,
          title: 'PCjr / Tandy 3-Voice',
          subtitle: 'Authentic 3-voice + noise SN76489 (%v22 = 3)',
          icon: Icons.volume_down,
          isSelected: currentMode == AgiSoundMode.pcJr,
          onTap: () {
            session.setSoundMode(AgiSoundMode.pcJr);
            _safeSetSoundMode(AgiSoundMode.pcJr);
          },
        ),
        const SizedBox(height: 6),

        _buildSoundModeTile(
          mode: AgiSoundMode.enhanced,
          title: 'Enhanced Mode',
          subtitle: 'Modern synth with custom waveforms & DSP reverb',
          icon: Icons.auto_awesome,
          isSelected: currentMode == AgiSoundMode.enhanced,
          onTap: () {
            session.setSoundMode(AgiSoundMode.enhanced);
            _safeSetSoundMode(AgiSoundMode.enhanced);
          },
        ),
        const SizedBox(height: 6),

        _buildSoundModeTile(
          mode: AgiSoundMode.fm,
          title: 'FM Presets (OPL2)',
          subtitle: 'Modern FM enhancement: project-authored FM instruments + Tandy noise (%v22 = 3)',
          icon: Icons.graphic_eq,
          isSelected: currentMode == AgiSoundMode.fm,
          onTap: () {
            session.setSoundMode(AgiSoundMode.fm);
            _safeSetSoundMode(AgiSoundMode.fm);
          },
        ),

        if (currentMode == AgiSoundMode.enhanced) ...[
          const SizedBox(height: 16),
          const Divider(color: AgiTheme.egaBorder, height: 1),
          const SizedBox(height: 14),

          _buildSectionTitle('ENHANCED WAVEFORM'),
          const SizedBox(height: 8),
          _buildWaveformSelector(synthConfig),

          const SizedBox(height: 16),
          _buildSectionTitle('DSP ROOM REVERB'),
          const SizedBox(height: 8),
          _buildReverbControls(synthConfig),
        ],

        if (currentMode == AgiSoundMode.fm) ...[
          const SizedBox(height: 16),
          const Divider(color: AgiTheme.egaBorder, height: 1),
          const SizedBox(height: 14),

          _buildSectionTitle('FM PRESETS'),
          const SizedBox(height: 8),
          _buildFmPresetSelector(synthConfig),

          const SizedBox(height: 12),
          _buildFmGainSlider(
            label: 'FM Gain',
            value: synthConfig.fmGain,
            onChanged: (val) =>
                _applySynthConfig(synthConfig.copyWith(fmGain: val)),
          ),
          _buildFmGainSlider(
            label: 'Noise Gain',
            value: synthConfig.fmNoiseGain,
            onChanged: (val) =>
                _applySynthConfig(synthConfig.copyWith(fmNoiseGain: val)),
          ),
          _buildFmNoiseSourceSelector(synthConfig),

          const SizedBox(height: 12),
          _buildSectionTitle('FM VOICES'),
          const SizedBox(height: 6),
          _buildFmVoiceRow(
            index: 0,
            gain: synthConfig.voice1Gain,
            pan: synthConfig.voice1Pan,
            onGain: (val) =>
                _applySynthConfig(synthConfig.copyWith(voice1Gain: val)),
            onPan: (val) =>
                _applySynthConfig(synthConfig.copyWith(voice1Pan: val)),
          ),
          _buildFmVoiceRow(
            index: 1,
            gain: synthConfig.voice2Gain,
            pan: synthConfig.voice2Pan,
            onGain: (val) =>
                _applySynthConfig(synthConfig.copyWith(voice2Gain: val)),
            onPan: (val) =>
                _applySynthConfig(synthConfig.copyWith(voice2Pan: val)),
          ),
          _buildFmVoiceRow(
            index: 2,
            gain: synthConfig.voice3Gain,
            pan: synthConfig.voice3Pan,
            onGain: (val) =>
                _applySynthConfig(synthConfig.copyWith(voice3Gain: val)),
            onPan: (val) =>
                _applySynthConfig(synthConfig.copyWith(voice3Pan: val)),
          ),
        ],

        const SizedBox(height: 18),
        const Divider(color: AgiTheme.egaBorder, height: 1),
        const SizedBox(height: 14),

        _buildSectionTitle('MASTER VOLUME'),
        const SizedBox(height: 6),
        _buildVolumeControl(synthConfig),

        const SizedBox(height: 16),
        _buildTestSoundButton(),
      ],
    );
  }

  /// SCI music device selector (Stage 6b setting, Stage 7 live surface).
  ///
  /// Tapping a device persists via [SettingsProvider] and applies to the
  /// next sound start. When AdLib is selected, a stereo-width slider edits
  /// the session debug overrides (leaving all other overrides intact).
  Widget _buildSciMusicDeviceSection(SciGameEngine session) {
    final device = session.sciMusicDevice;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSectionTitle('SCI MUSIC DEVICE'),
        const SizedBox(height: 6),
        _buildSciDeviceTile(
          title: 'Legacy PSG',
          subtitle: 'Translated PC speaker / Tandy playback',
          icon: Icons.speaker,
          isSelected: device == SciMusicDevice.legacyPsg,
          onTap: () {
            session.setSciMusicDevice(SciMusicDevice.legacyPsg);
            _safeSetSciMusicDevice(SciMusicDevice.legacyPsg);
          },
        ),
        const SizedBox(height: 6),
        _buildSciDeviceTile(
          title: 'AdLib OPL2',
          subtitle: 'Sierra FM playback via patch bank (dual-OPL2 stereo)',
          icon: Icons.music_note,
          isSelected: device == SciMusicDevice.adLibOpl2,
          onTap: () {
            session.setSciMusicDevice(SciMusicDevice.adLibOpl2);
            _safeSetSciMusicDevice(SciMusicDevice.adLibOpl2);
          },
        ),
        const SizedBox(height: 6),
        _buildSciDeviceTile(
          title: 'Sound Blaster',
          subtitle: 'OPL2 FM plus digital samples (samples replace MIDI)',
          icon: Icons.speaker,
          isSelected: device == SciMusicDevice.soundBlaster,
          onTap: () {
            session.setSciMusicDevice(SciMusicDevice.soundBlaster);
            _safeSetSciMusicDevice(SciMusicDevice.soundBlaster);
          },
        ),
        const SizedBox(height: 6),
        _buildSciDeviceTile(
          title: 'MT-32',
          subtitle: 'Roland MT-32 via Munt — needs ROMs',
          icon: Icons.piano,
          isSelected: device == SciMusicDevice.mt32,
          onTap: () {
            session.setSciMusicDevice(SciMusicDevice.mt32);
            _safeSetSciMusicDevice(SciMusicDevice.mt32);
          },
        ),
        if (device == SciMusicDevice.mt32) ...[
          const SizedBox(height: 8),
          Text(
            session.mt32SynthOpen
                ? 'MT-32: ready'
                : session.mt32FallbackReason != null
                    ? session.mt32FallbackReason!
                    : 'MT-32: will initialize on next sound',
            style: const TextStyle(
              fontFamily: 'Courier',
              fontSize: 10.5,
              color: AgiTheme.egaMuted,
            ),
          ),
        ],
        if (device == SciMusicDevice.adLibOpl2 ||
            device == SciMusicDevice.soundBlaster) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              const Icon(Icons.graphic_eq, size: 16, color: AgiTheme.egaCyan),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Stereo Width (debug)',
                  style: TextStyle(
                    fontFamily: 'Courier',
                    fontSize: 11.5,
                    color: AgiTheme.egaWhite,
                  ),
                ),
              ),
              Text(
                '${(session.sciAdLibDebugOverrides.stereoWidth * 100).round()}%',
                style: const TextStyle(
                  fontFamily: 'Courier',
                  fontWeight: FontWeight.bold,
                  fontSize: 11,
                  color: AgiTheme.egaCyan,
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: AgiTheme.egaCyan,
              inactiveTrackColor: const Color(0xFF27354A),
              thumbColor: AgiTheme.egaCyan,
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            ),
            child: Slider(
              value: session.sciAdLibDebugOverrides.stereoWidth,
              min: 0.0,
              max: 1.0,
              divisions: 20,
              onChanged: (val) {
                session.setSciAdLibDebugOverrides(
                  session.sciAdLibDebugOverrides.copyWith(stereoWidth: val),
                );
              },
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildSciDeviceTile({
    required String title,
    required String subtitle,
    required IconData icon,
    required bool isSelected,
    required VoidCallback onTap,
    bool enabled = true,
  }) {
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFF1E3A5F) : const Color(0xFF131D31),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: isSelected ? AgiTheme.egaCyan : const Color(0xFF27354A),
            width: isSelected ? 1.5 : 1.0,
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 20,
              color: isSelected ? AgiTheme.egaCyan : AgiTheme.egaMuted,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontFamily: 'Courier',
                      fontWeight: FontWeight.bold,
                      fontSize: 12.5,
                      color: isSelected ? AgiTheme.egaWhite : const Color(0xFFCBD5E1),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontFamily: 'Courier',
                      fontSize: 10.5,
                      color: AgiTheme.egaMuted,
                    ),
                  ),
                ],
              ),
            ),
            if (isSelected)
              const Icon(Icons.check_circle, size: 16, color: AgiTheme.egaCyan),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionTitle(String title) {
    return Text(
      title,
      style: const TextStyle(
        fontFamily: 'Courier',
        fontWeight: FontWeight.bold,
        fontSize: 11,
        letterSpacing: 0.8,
        color: AgiTheme.egaAmber,
      ),
    );
  }

  Widget _buildSoundModeTile({
    required AgiSoundMode mode,
    required String title,
    required String subtitle,
    required IconData icon,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFF1E3A5F) : const Color(0xFF131D31),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: isSelected ? AgiTheme.egaCyan : const Color(0xFF27354A),
            width: isSelected ? 1.5 : 1.0,
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 20,
              color: isSelected ? AgiTheme.egaCyan : AgiTheme.egaMuted,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontFamily: 'Courier',
                      fontWeight: FontWeight.bold,
                      fontSize: 12.5,
                      color: isSelected ? AgiTheme.egaWhite : const Color(0xFFCBD5E1),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontFamily: 'Courier',
                      fontSize: 10.5,
                      color: AgiTheme.egaMuted,
                    ),
                  ),
                ],
              ),
            ),
            if (isSelected)
              const Icon(
                Icons.check_circle,
                size: 16,
                color: AgiTheme.egaCyan,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildWaveformSelector(SynthesizerConfig config) {
    const waveOptions = [
      (WaveformType.square, 'Square', '8-bit classic'),
      (WaveformType.pulseWidthModulation, 'PWM', 'Chorus pulse'),
      (WaveformType.sawtooth, 'Sawtooth', 'Bright lead'),
      (WaveformType.triangle, 'Triangle', 'Warm bass'),
      (WaveformType.sine, 'Sine', 'Smooth organ'),
    ];

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: waveOptions.map((opt) {
        final isSelected = config.waveform == opt.$1;
        return ChoiceChip(
          label: Text(
            opt.$2,
            style: TextStyle(
              fontFamily: 'Courier',
              fontSize: 11,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
              color: isSelected ? Colors.black : AgiTheme.egaWhite,
            ),
          ),
          selected: isSelected,
          selectedColor: AgiTheme.egaCyan,
          backgroundColor: const Color(0xFF131D31),
          side: BorderSide(
            color: isSelected ? AgiTheme.egaCyan : const Color(0xFF27354A),
          ),
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          onSelected: (selected) {
            if (selected) {
              final newConfig = config.copyWith(waveform: opt.$1);
              _effectiveSession?.setSynthesizerConfig(newConfig);
              _safeSetSynthesizerConfig(newConfig);
            }
          },
        );
      }).toList(),
    );
  }

  Widget _buildReverbControls(SynthesizerConfig config) {
    final reverbMixPercent = (config.reverbMix * 100).toInt();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                SizedBox(
                  height: 24,
                  width: 24,
                  child: Checkbox(
                    value: config.enableReverb,
                    activeColor: AgiTheme.egaCyan,
                    checkColor: Colors.black,
                    onChanged: (val) {
                      final newConfig = config.copyWith(
                        enableReverb: val ?? false,
                        reverbMix: (val ?? false) && config.reverbMix == 0.0 ? 0.28 : config.reverbMix,
                      );
                      _effectiveSession?.setSynthesizerConfig(newConfig);
                      _safeSetSynthesizerConfig(newConfig);
                    },
                  ),
                ),
                const SizedBox(width: 6),
                const Text(
                  'Enable Reverb',
                  style: TextStyle(
                    fontFamily: 'Courier',
                    fontSize: 11.5,
                    color: AgiTheme.egaWhite,
                  ),
                ),
              ],
            ),
            Text(
              config.enableReverb ? '$reverbMixPercent%' : 'OFF',
              style: TextStyle(
                fontFamily: 'Courier',
                fontWeight: FontWeight.bold,
                fontSize: 12,
                color: config.enableReverb ? AgiTheme.egaCyan : AgiTheme.egaMuted,
              ),
            ),
          ],
        ),
        if (config.enableReverb) ...[
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: AgiTheme.egaCyan,
              inactiveTrackColor: const Color(0xFF27354A),
              thumbColor: AgiTheme.egaCyan,
              overlayColor: AgiTheme.egaCyan.withValues(alpha: 0.2),
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            ),
            child: Slider(
              value: config.reverbMix,
              min: 0.05,
              max: 0.90,
              divisions: 17,
              onChanged: (val) {
                final newConfig = config.copyWith(reverbMix: val, enableReverb: true);
                _effectiveSession?.setSynthesizerConfig(newConfig);
                _safeSetSynthesizerConfig(newConfig);
              },
            ),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              _buildReverbPresetButton('Dry (0%)', 0.0, config),
              _buildReverbPresetButton('Light (15%)', 0.15, config),
              _buildReverbPresetButton('Hall (30%)', 0.30, config),
              _buildReverbPresetButton('Cathedral (60%)', 0.60, config),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildReverbPresetButton(String label, double amount, SynthesizerConfig config) {
    final isSelected = (config.reverbMix - amount).abs() < 0.05 && config.enableReverb;

    return InkWell(
      onTap: () {
        final newConfig = config.copyWith(
          reverbMix: amount,
          enableReverb: true,
        );
        _effectiveSession?.setSynthesizerConfig(newConfig);
        _safeSetSynthesizerConfig(newConfig);
      },
      borderRadius: BorderRadius.circular(3),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFF1E3A5F) : const Color(0xFF131D31),
          borderRadius: BorderRadius.circular(3),
          border: Border.all(
            color: isSelected ? AgiTheme.egaCyan : const Color(0xFF27354A),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: 'Courier',
            fontSize: 9.5,
            color: isSelected ? AgiTheme.egaCyan : AgiTheme.egaMuted,
          ),
        ),
      ),
    );
  }

  Widget _buildFmPresetSelector(SynthesizerConfig config) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: kAgiFmPresets.map((preset) {
        final isSelected = config.fmPresetId == preset.id;
        return ChoiceChip(
          label: Text(
            preset.displayName,
            style: TextStyle(
              fontFamily: 'Courier',
              fontSize: 11,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
              color: isSelected ? Colors.black : AgiTheme.egaWhite,
            ),
          ),
          selected: isSelected,
          selectedColor: AgiTheme.egaCyan,
          backgroundColor: const Color(0xFF131D31),
          side: BorderSide(
            color: isSelected ? AgiTheme.egaCyan : const Color(0xFF27354A),
          ),
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          onSelected: (selected) {
            if (selected) {
              _applySynthConfig(config.copyWith(fmPresetId: preset.id));
            }
          },
        );
      }).toList(),
    );
  }

  Widget _buildFmGainSlider({
    required String label,
    required double value,
    required ValueChanged<double> onChanged,
  }) {
    return Row(
      children: [
        SizedBox(
          width: 84,
          child: Text(
            label,
            style: const TextStyle(
              fontFamily: 'Courier',
              fontSize: 11.5,
              color: AgiTheme.egaWhite,
            ),
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: AgiTheme.egaCyan,
              inactiveTrackColor: const Color(0xFF27354A),
              thumbColor: AgiTheme.egaCyan,
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            ),
            child: Slider(
              value: value.clamp(0.0, 2.0),
              min: 0.0,
              max: 2.0,
              divisions: 40,
              onChanged: onChanged,
            ),
          ),
        ),
        SizedBox(
          width: 40,
          child: Text(
            '${value.toStringAsFixed(2)}x',
            textAlign: TextAlign.end,
            style: const TextStyle(
              fontFamily: 'Courier',
              fontWeight: FontWeight.bold,
              fontSize: 11,
              color: AgiTheme.egaCyan,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFmNoiseSourceSelector(SynthesizerConfig config) {
    const options = [
      (AgiFmNoiseSource.tandy, 'Tandy noise'),
      (AgiFmNoiseSource.off, 'Off'),
    ];
    return Row(
      children: [
        const SizedBox(
          width: 84,
          child: Text(
            'Noise',
            style: TextStyle(
              fontFamily: 'Courier',
              fontSize: 11.5,
              color: AgiTheme.egaWhite,
            ),
          ),
        ),
        Expanded(
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: options.map((opt) {
              final isSelected = config.fmNoiseSource == opt.$1;
              return ChoiceChip(
                label: Text(
                  opt.$2,
                  style: TextStyle(
                    fontFamily: 'Courier',
                    fontSize: 11,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                    color: isSelected ? Colors.black : AgiTheme.egaWhite,
                  ),
                ),
                selected: isSelected,
                selectedColor: AgiTheme.egaCyan,
                backgroundColor: const Color(0xFF131D31),
                side: BorderSide(
                  color: isSelected ? AgiTheme.egaCyan : const Color(0xFF27354A),
                ),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                onSelected: (selected) {
                  if (selected) {
                    _applySynthConfig(
                        config.copyWith(fmNoiseSource: opt.$1));
                  }
                },
              );
            }).toList(),
          ),
        ),
      ],
    );
  }

  /// One compact per-voice row: gain slider (0..2) stacked over a pan
  /// slider (0..1) with L-C-R ticks.
  Widget _buildFmVoiceRow({
    required int index,
    required double gain,
    required double pan,
    required ValueChanged<double> onGain,
    required ValueChanged<double> onPan,
  }) {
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
              width: 28,
              child: Text(
                'V${index + 1}',
                style: const TextStyle(
                  fontFamily: 'Courier',
                  fontWeight: FontWeight.bold,
                  fontSize: 11.5,
                  color: AgiTheme.egaCyan,
                ),
              ),
            ),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: AgiTheme.egaCyan,
                  inactiveTrackColor: const Color(0xFF27354A),
                  thumbColor: AgiTheme.egaCyan,
                  trackHeight: 3,
                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                ),
                child: Slider(
                  value: gain.clamp(0.0, 2.0),
                  min: 0.0,
                  max: 2.0,
                  divisions: 40,
                  onChanged: onGain,
                ),
              ),
            ),
            SizedBox(
              width: 40,
              child: Text(
                '${gain.toStringAsFixed(2)}x',
                textAlign: TextAlign.end,
                style: const TextStyle(
                  fontFamily: 'Courier',
                  fontSize: 11,
                  color: AgiTheme.egaMuted,
                ),
              ),
            ),
          ],
        ),
        Row(
          children: [
            const SizedBox(width: 28),
            const Text('L', style: TextStyle(fontSize: 10, color: AgiTheme.egaMuted)),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: AgiTheme.egaCyan,
                  inactiveTrackColor: const Color(0xFF27354A),
                  thumbColor: AgiTheme.egaCyan,
                  trackHeight: 3,
                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                ),
                child: Slider(
                  value: pan.clamp(0.0, 1.0),
                  min: 0.0,
                  max: 1.0,
                  divisions: 20,
                  onChanged: onPan,
                ),
              ),
            ),
            const Text('R', style: TextStyle(fontSize: 10, color: AgiTheme.egaMuted)),
            const SizedBox(width: 4),
            SizedBox(
              width: 16,
              child: Text(
                panLabel,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontFamily: 'Courier',
                  fontWeight: FontWeight.bold,
                  fontSize: 11,
                  color: AgiTheme.egaCyan,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildVolumeControl(SynthesizerConfig config) {
    final volPercent = (config.masterVolume * 100).toInt();

    return Row(
      children: [
        Icon(
          volPercent == 0
              ? Icons.volume_mute
              : volPercent < 50
                  ? Icons.volume_down
                  : Icons.volume_up,
          size: 18,
          color: AgiTheme.egaCyan,
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: AgiTheme.egaCyan,
              inactiveTrackColor: const Color(0xFF27354A),
              thumbColor: AgiTheme.egaCyan,
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            ),
            child: Slider(
              value: config.masterVolume,
              min: 0.0,
              max: 1.0,
              divisions: 20,
              onChanged: (val) {
                final newConfig = config.copyWith(masterVolume: val);
                _effectiveSession?.setSynthesizerConfig(newConfig);
                _safeSetSynthesizerConfig(newConfig);
              },
            ),
          ),
        ),
        Text(
          '$volPercent%',
          style: const TextStyle(
            fontFamily: 'Courier',
            fontWeight: FontWeight.bold,
            fontSize: 11,
            color: AgiTheme.egaWhite,
          ),
        ),
      ],
    );
  }

  Widget _buildTestSoundButton() {
    return ElevatedButton.icon(
      onPressed: _playTestSound,
      icon: Icon(
        _isPlayingPreview ? Icons.stop : Icons.play_arrow,
        size: 16,
        color: _isPlayingPreview ? Colors.black : Colors.black,
      ),
      label: Text(
        _isPlayingPreview ? 'STOP PREVIEW' : 'PLAY TEST SOUND',
        style: const TextStyle(
          fontFamily: 'Courier',
          fontWeight: FontWeight.bold,
          fontSize: 12,
          color: Colors.black,
        ),
      ),
      style: ElevatedButton.styleFrom(
        backgroundColor: _isPlayingPreview ? AgiTheme.egaRed : AgiTheme.egaCyan,
        padding: const EdgeInsets.symmetric(vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
    );
  }

  // ==========================================
  // VIDEO TAB
  // ==========================================

  Widget _buildVideoOptions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSectionTitle('ASPECT RATIO & SCALING'),
        const SizedBox(height: 8),

        _buildSwitchTile(
          title: '4:3 CRT Aspect Correction',
          subtitle: widget.correctAspectRatio
              ? 'Authentic 4:3 CRT monitor aspect ratio'
              : '1:1 Square Pixel Aspect Ratio (16:10)',
          value: widget.correctAspectRatio,
          onChanged: widget.onAspectRatioChanged,
          icon: Icons.aspect_ratio,
        ),
        const SizedBox(height: 6),

        _buildSwitchTile(
          title: 'Strict Integer Scaling',
          subtitle: widget.strictIntegerScaling
              ? 'Scale strictly by whole integer multiples (1x, 2x, 3x...)'
              : 'Smoothly fit to window viewport',
          value: widget.strictIntegerScaling,
          onChanged: widget.onStrictIntegerScalingChanged,
          icon: Icons.fit_screen,
        ),

        const SizedBox(height: 16),
        const Divider(color: AgiTheme.egaBorder, height: 1),
        const SizedBox(height: 14),

        _buildSectionTitle('DISPLAY SHADERS & FILTERS'),
        const SizedBox(height: 8),

        _buildSwitchTile(
          title: 'CRT Scanline Shader',
          subtitle: 'Simulate retro CRT phosphor scanlines & curve',
          value: widget.showCrtShader,
          onChanged: widget.onCrtShaderChanged,
          icon: Icons.tv,
        ),
        const SizedBox(height: 6),

        _buildSwitchTile(
          title: 'Pixel Grid Overlay',
          subtitle: 'Draw 160x168 EGA pixel grid lines',
          value: widget.showPixelGrid,
          onChanged: widget.onPixelGridChanged,
          icon: Icons.grid_4x4,
        ),
        const SizedBox(height: 6),

        _buildSwitchTile(
          title: 'Render Black Text Backgrounds',
          subtitle: widget.renderBlackTextBackgrounds
              ? 'Draw authentic solid black box behind text characters (DOS/BIOS style)'
              : 'Render transparent text background (modern clean look)',
          value: widget.renderBlackTextBackgrounds,
          onChanged: widget.onRenderBlackTextBackgroundsChanged,
          icon: Icons.format_color_fill,
        ),

        const SizedBox(height: 16),
        const Divider(color: AgiTheme.egaBorder, height: 1),
        const SizedBox(height: 14),

        _buildSectionTitle('RENDER BUFFER MODE'),
        const SizedBox(height: 8),

        ...AgiPictureRenderMode.values.map((mode) {
          final isSelected = widget.renderMode == mode;
          String label;
          String sub;
          IconData icon;

          switch (mode) {
            case AgiPictureRenderMode.compositedSlices:
              label = 'Priority Slices (Legacy)';
              sub = 'Multi-layer depth compositing fallback';
              icon = Icons.view_in_ar;
              break;
            case AgiPictureRenderMode.flatVisual:
              label = 'Flat Visual Background';
              sub = 'EGA 16-color background screen';
              icon = Icons.palette;
              break;
            case AgiPictureRenderMode.unditheredVisual:
              label = 'Undithered Visual (40-Color)';
              sub = 'Blended EGA color pairs (SCI only)';
              icon = Icons.gradient;
              break;
            case AgiPictureRenderMode.priorityMap:
              label = 'Priority Depth Buffer';
              sub = 'Depth layering map (0..15)';
              icon = Icons.layers;
              break;
            case AgiPictureRenderMode.controlMap:
              label = 'Control Screen';
              sub = 'Collision & trigger control lines';
              icon = Icons.security;
              break;
            case AgiPictureRenderMode.shaderComposited:
              label = 'Priority Shader';
              sub = 'Native-resolution compositing with GPU priority masking';
              icon = Icons.auto_awesome;
              break;
          }

          return Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: InkWell(
              onTap: () => widget.onRenderModeChanged(mode),
              borderRadius: BorderRadius.circular(4),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: isSelected ? const Color(0xFF1E3A5F) : const Color(0xFF131D31),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: isSelected ? AgiTheme.egaCyan : const Color(0xFF27354A),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      icon,
                      size: 18,
                      color: isSelected ? AgiTheme.egaCyan : AgiTheme.egaMuted,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            style: TextStyle(
                              fontFamily: 'Courier',
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                              color: isSelected ? AgiTheme.egaWhite : const Color(0xFFCBD5E1),
                            ),
                          ),
                          Text(
                            sub,
                            style: const TextStyle(
                              fontFamily: 'Courier',
                              fontSize: 10,
                              color: AgiTheme.egaMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (isSelected)
                      const Icon(Icons.check_circle, size: 14, color: AgiTheme.egaCyan),
                  ],
                ),
              ),
            ),
          );
        }),
      ],
    );
  }

  Widget _buildSwitchTile({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
    required IconData icon,
  }) {
    return InkWell(
      onTap: () => onChanged(!value),
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFF131D31),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: const Color(0xFF27354A)),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: value ? AgiTheme.egaCyan : AgiTheme.egaMuted),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontFamily: 'Courier',
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                      color: AgiTheme.egaWhite,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontFamily: 'Courier',
                      fontSize: 10,
                      color: AgiTheme.egaMuted,
                    ),
                  ),
                ],
              ),
            ),
            Switch(
              value: value,
              activeThumbColor: AgiTheme.egaCyan,
              onChanged: onChanged,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAiOptions() {
    final engine = widget.engine;
    if (engine == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(16.0),
          child: Text(
            'AI command translation is currently only available for AGI games.',
            textAlign: TextAlign.center,
            style: TextStyle(fontFamily: 'Courier', color: AgiTheme.egaMuted),
          ),
        ),
      );
    }
    final isEnabled = () {
      try {
        return ref.watch(settingsProvider).ai.enabled;
      } catch (_) {
        return widget.engine!.isAiEnabled;
      }
    }();

    final endpoint = () {
      try {
        return ref.watch(settingsProvider).ai.endpoint;
      } catch (_) {
        return widget.engine!.sidecarManager.endpoint.toString();
      }
    }();

    final model = () {
      try {
        return ref.watch(settingsProvider).ai.model;
      } catch (_) {
        return widget.engine!.aiModel;
      }
    }();

    final similarityThreshold = () {
      try {
        return ref.watch(settingsProvider).ai.similarityThreshold;
      } catch (_) {
        return widget.engine!.aiSimilarityThreshold;
      }
    }();

    if (_endpointController.text.isEmpty && endpoint.isNotEmpty) {
      _endpointController.text = endpoint;
    }

    final selectedModel = model.isNotEmpty ? model : 'embeddinggemma-2-text';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSectionTitle('AI NATURAL LANGUAGE ASSIST'),
        const SizedBox(height: 8),
        _buildSwitchTile(
          title: 'Enable Local AI Assist',
          subtitle: 'Local embeddings translate English into AGI commands (no API key)',
          value: isEnabled,
          icon: Icons.auto_awesome,
          onChanged: (val) {
            try {
              ref.read(settingsProvider.notifier).updateAiSettings(enabled: val);
            } catch (_) {}
            widget.engine!.isAiEnabled = val;
            setState(() {});
          },
        ),
        const SizedBox(height: 14),
        _buildSectionTitle('LOCAL AI SERVER (AUTO-MANAGED)'),
        const SizedBox(height: 8),
        TextField(
          controller: _endpointController,
          style: const TextStyle(
            fontFamily: 'Courier',
            fontSize: 12,
            color: AgiTheme.egaWhite,
          ),
          decoration: InputDecoration(
            hintText: 'http://127.0.0.1:8080',
            hintStyle: const TextStyle(color: AgiTheme.egaMuted, fontSize: 11),
            filled: true,
            fillColor: const Color(0xFF131D31),
            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(4),
              borderSide: const BorderSide(color: Color(0xFF27354A)),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(4),
              borderSide: const BorderSide(color: AgiTheme.egaCyan),
            ),
          ),
          onChanged: (val) {
            try {
              ref.read(settingsProvider.notifier).updateAiSettings(endpoint: val.trim());
            } catch (_) {}
            widget.engine!.sidecarManager.port =
                Uri.tryParse(val.trim())?.port ?? widget.engine!.sidecarManager.port;
          },
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            ElevatedButton.icon(
              onPressed: _isTestingServer
                  ? null
                  : () async {
                      setState(() {
                        _isTestingServer = true;
                        _serverTestResult = null;
                      });

                      final translator = widget.engine!.commandTranslator;
                      final result = await translator.testConnection();

                      if (mounted) {
                        setState(() {
                          _isTestingServer = false;
                          _serverTestSuccess = result.success;
                          _serverTestResult = result.success
                              ? '✓ Connected successfully!'
                              : '✗ Failed: ${result.message}';
                        });
                      }
                    },
              icon: _isTestingServer
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.black,
                      ),
                    )
                  : const Icon(Icons.bolt, size: 14),
              label: const Text(
                'TEST',
                style: TextStyle(
                  fontFamily: 'Courier',
                  fontWeight: FontWeight.bold,
                  fontSize: 11,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: AgiTheme.egaCyan,
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
              ),
            ),
            const SizedBox(width: 8),
            if (_serverTestResult != null)
              Expanded(
                child: Text(
                  _serverTestResult!,
                  style: TextStyle(
                    fontFamily: 'Courier',
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: _serverTestSuccess ? AgiTheme.egaGreen : AgiTheme.egaRed,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
        ),
        const SizedBox(height: 14),
        _buildSectionTitle('EMBEDDING MODEL'),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
          decoration: BoxDecoration(
            color: const Color(0xFF131D31),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: const Color(0xFF27354A)),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: selectedModel,
              dropdownColor: const Color(0xFF131D31),
              isExpanded: true,
              style: const TextStyle(
                fontFamily: 'Courier',
                fontSize: 11,
                color: AgiTheme.egaWhite,
              ),
              items: const [
                DropdownMenuItem(
                  value: 'embeddinggemma-2-text',
                  child: Text('embeddinggemma-2-text (Local)'),
                ),
              ],
              onChanged: (val) {
                if (val != null) {
                  try {
                    ref.read(settingsProvider.notifier).updateAiSettings(model: val);
                  } catch (_) {}
                  widget.engine!.aiModel = val;
                  setState(() {});
                }
              },
            ),
          ),
        ),
        const SizedBox(height: 14),
        _buildSectionTitle('SIMILARITY THRESHOLD (${(similarityThreshold * 100).round()}%)'),
        const SizedBox(height: 4),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: AgiTheme.egaCyan,
            inactiveTrackColor: const Color(0xFF1E293B),
            thumbColor: AgiTheme.egaCyan,
            overlayColor: AgiTheme.egaCyan.withValues(alpha: 0.2),
          ),
          child: Slider(
            value: similarityThreshold.clamp(0.50, 0.95),
            min: 0.50,
            max: 0.95,
            divisions: 9,
            label: '${(similarityThreshold * 100).round()}%',
            onChanged: (val) {
              try {
                ref.read(settingsProvider.notifier).updateAiSettings(similarityThreshold: val);
              } catch (_) {}
              widget.engine!.aiSimilarityThreshold = val;
              setState(() {});
            },
          ),
        ),
        const SizedBox(height: 14),
        _buildSectionTitle('ABOUT AI MATCHING'),
        const SizedBox(height: 6),
        const Text(
          '• Uses on-device EmbeddingGemma 2 text embeddings and local cosine similarity to match natural sentences directly to valid room actions.\n'
          '• Fast & deterministic: Candidate embeddings are cached per room, requiring only ~50ms per command.\n'
          '• Below threshold, falls back to native Sierra vocabulary parsing.\n'
          '• Fully offline after a one-time model download: no account, no API key, no fees.',
          style: TextStyle(
            fontSize: 11,
            color: AgiTheme.egaMuted,
            height: 1.35,
          ),
        ),
      ],
    );
  }
}
