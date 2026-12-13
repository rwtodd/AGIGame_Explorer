import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_agigame/audio/agi_sound_player.dart';
import 'package:flutter_agigame/audio/midi/dart_mt32_session.dart';
import 'package:flutter_agigame/audio/midi/mt32_roms.dart';
import 'package:flutter_agigame/audio/midi/mt32_synth_session.dart';
import 'package:flutter_agigame/audio/midi/mt32emu_ffi.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_audition.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_driver.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_patch.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_pcm_source.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_renderer.dart';
import 'package:flutter_agigame/audio/pcm_buffer_source.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/ui/core/theme.dart';
import 'package:flutter_agigame/ui/providers/game_launcher_provider.dart';
import 'package:flutter_agigame/ui/providers/settings_provider.dart';
import 'package:mt32emu_dart/mt32emu_dart.dart'
    show TimbreParam, PartialParam;

/// Browses the SCI patch data: the AdLib instrument bank and the
/// MT-32 patch (timbres), with per-item detail and audition playback.
class SciPatchBrowserScreen extends ConsumerStatefulWidget {
  final AgiSoundPlayer? soundPlayer;

  const SciPatchBrowserScreen({super.key, this.soundPlayer});

  @override
  ConsumerState<SciPatchBrowserScreen> createState() =>
      _SciPatchBrowserScreenState();
}

enum _PatchSource { adLib, mt32 }

class _SciPatchBrowserScreenState extends ConsumerState<SciPatchBrowserScreen> {
  _PatchSource _source = _PatchSource.adLib;
  int _selectedAdLib = 0;
  int _selectedTimbre = 0;
  bool _hexView = false;
  bool _auditionPlaying = false;
  bool _playerInitialized = false;

  late final AgiSoundPlayer _player;

  // Loaded once in initState and cached for the screen's lifetime.
  SciAdlibLoadResult? _adLibResult;
  SciMt32Patch? _mt32Patch;
  String? _mt32PatchReason;
  Mt32RomSet? _mt32Roms;

  // Lazily opened, screen-owned MT-32 session (never shared).
  Mt32SynthSession? _mt32Session;
  String? _mt32Error;

  SciVolumeManager? get _volumeNow {
    try {
      return ref.read(launcherProvider).sciVolumeManager;
    } catch (_) {
      return null;
    }
  }

  String _mt32RomDirectory() {
    try {
      return ref.read(settingsProvider).audio.mt32RomDirectory;
    } catch (_) {
      return '';
    }
  }

  SciMt32Backend _mt32Backend() {
    try {
      return SciMt32Backend.fromName(
        ref.read(settingsProvider).audio.mt32Backend,
      );
    } catch (_) {
      return SciMt32Backend.dart;
    }
  }

  @override
  void initState() {
    super.initState();
    _player = widget.soundPlayer ?? AgiSoundPlayer();
    _player.onFinished = () {
      if (mounted) setState(() => _auditionPlaying = false);
    };
    final vol = _volumeNow;
    if (vol != null) _loadGlobals(vol);
  }

  void _loadGlobals(SciVolumeManager vol) {
    try {
      _adLibResult = sciLoadAdlibBank(vol);
    } catch (e) {
      _adLibResult = SciAdlibLoadResult(
        bank: null,
        provenance: SciAdlibBankProvenance.unavailable,
        reason: '$e',
      );
    }
    final result = sciLoadMt32Patch(vol);
    _mt32Patch = result.patch;
    _mt32PatchReason = result.reason;
    if (_mt32Patch != null) {
      _mt32Roms = findMt32Roms(
        configuredDir: _mt32RomDirectory(),
        gameDirectory: vol.gameDirectory,
      );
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
      // Session already torn down.
    }
    _mt32Session = null;
    super.dispose();
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AgiTheme.egaRed),
    );
  }

  Future<void> _ensurePlayerInitialized() async {
    if (_playerInitialized) return;
    _playerInitialized = true;
    try {
      await _player.initialize(sampleRate: 44100);
    } catch (_) {
      // Sink may already be usable (injected test player).
    }
  }

  // ---- audition ----

  Future<void> _startAdLibAudition() async {
    final bank = _adLibResult?.bank;
    final vol = _volumeNow;
    if (bank == null || vol == null) return;
    final patch = _selectedAdLib;
    if (patch < 0 || patch >= bank.instrumentCount) return;
    await _ensurePlayerInitialized();
    if (!mounted) return;
    final track = sciAdLibPatchAuditionTrack(patch);
    final source = SciAdLibPcmSource(
      track,
      bank,
      outputSampleRate: 44100,
      masterVolume: 15,
      profile: vol.isEarlySci0
          ? SciAdlibProfile.sci0Early
          : SciAdlibProfile.sci0Late,
      stereoDualOpl2: true,
    );
    setState(() => _auditionPlaying = true);
    await _player.playPcmSource(source, totalTicks: track.totalTicks);
    if (mounted && _player.isStopped) {
      setState(() => _auditionPlaying = false);
    }
  }

  bool _ensureMt32Session() {
    if (_mt32Session != null) return true;
    if (_mt32Error != null) return false;
    final vol = _volumeNow;
    if (vol == null) return false;
    final roms = _mt32Roms;
    if (_mt32Patch == null) {
      _mt32Error = _mt32PatchReason ?? 'No MT-32 patch in this game';
      return false;
    }
    if (roms == null) {
      _mt32Error =
          'MT-32 ROMs not found (set the ROM directory in A/V settings)';
      return false;
    }
    try {
      _mt32Session = switch (_mt32Backend()) {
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
      return true;
    } catch (e) {
      _mt32Error = '$e';
      _showError('MT-32 session failed: $e');
      return false;
    }
  }

  Future<void> _startMt32Audition() async {
    final patch = _mt32Patch;
    if (patch == null) return;
    final index = _selectedTimbre;
    if (index < 0 || index >= patch.timbres.length) return;
    if (!_ensureMt32Session()) {
      if (mounted) setState(() {});
      return;
    }
    final session = _mt32Session!;
    await _ensurePlayerInitialized();
    if (!mounted) return;
    // Synchronous offline render (~2.5 s of audio) on tap.
    final samples = renderSciMt32TimbreAudition(session, patch.timbres[index]);
    final rate = session.nativeSampleRate;
    final source = PcmBufferSource(samples, sampleRate: rate, channels: 2);
    final totalTicks = ((samples.length ~/ 2) / rate * 60).round();
    setState(() => _auditionPlaying = true);
    await _player.playPcmSource(
      source,
      totalTicks: totalTicks > 0 ? totalTicks : 1,
    );
    if (mounted && _player.isStopped) {
      setState(() => _auditionPlaying = false);
    }
  }

  void _stopAudition() {
    _player.stop();
    if (mounted) setState(() => _auditionPlaying = false);
  }

  String? get _mt32UnavailableReason {
    if (_mt32Patch == null) {
      return _mt32PatchReason ?? 'No MT-32 patch in this game';
    }
    if (_mt32Error != null) return _mt32Error;
    if (_mt32Roms == null) {
      return 'MT-32 ROMs not found (set the ROM directory in A/V settings)';
    }
    return null;
  }

  // ---- build ----

  @override
  Widget build(BuildContext context) {
    final vol = ref.watch(launcherProvider).sciVolumeManager;
    return Scaffold(
      backgroundColor: AgiTheme.egaBlack,
      appBar: _buildAppBar(),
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

  PreferredSizeWidget _buildAppBar() {
    return AppBar(
      backgroundColor: AgiTheme.egaDarkSurface,
      elevation: 0,
      titleSpacing: 0,
      leading: IconButton(
        icon: const Icon(Icons.arrow_back, color: AgiTheme.egaCyan),
        onPressed: () => Navigator.of(context).pop(),
        tooltip: 'Back to Overview',
      ),
      title: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: const Color(0xFF443300),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: AgiTheme.egaAmber),
        ),
        child: const Text(
          'SCI PATCH BROWSER',
          style: TextStyle(
            color: AgiTheme.egaAmber,
            fontWeight: FontWeight.bold,
            fontSize: 12,
            letterSpacing: 1.0,
          ),
        ),
      ),
    );
  }

  Widget _buildBody(SciVolumeManager vol) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: 340, child: _buildLeftPanel(vol)),
        const VerticalDivider(width: 1, color: AgiTheme.egaBorder),
        Expanded(child: _buildDetailPanel(vol)),
      ],
    );
  }

  Widget _buildLeftPanel(SciVolumeManager vol) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: SegmentedButton<_PatchSource>(
            segments: const [
              ButtonSegment(
                value: _PatchSource.adLib,
                label: Text('AdLib Bank'),
                icon: Icon(Icons.graphic_eq, size: 14),
              ),
              ButtonSegment(
                value: _PatchSource.mt32,
                label: Text('MT-32 Patch'),
                icon: Icon(Icons.piano, size: 14),
              ),
            ],
            selected: {_source},
            onSelectionChanged: (selection) {
              _player.stop();
              setState(() {
                _source = selection.first;
                _auditionPlaying = false;
              });
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text(
            _source == _PatchSource.adLib
                ? _adLibHeaderLine()
                : _mt32HeaderLine(),
            style: const TextStyle(color: AgiTheme.egaMuted, fontSize: 11),
          ),
        ),
        const Divider(height: 12, color: AgiTheme.egaBorder),
        Expanded(
          child: _source == _PatchSource.adLib
              ? _buildAdLibList()
              : _buildMt32List(),
        ),
      ],
    );
  }

  String _adLibHeaderLine() {
    final result = _adLibResult;
    final bank = result?.bank;
    if (bank == null) return 'AdLib bank unavailable';
    return '${result!.provenance.name} - ${bank.instrumentCount} instruments';
  }

  String _mt32HeaderLine() {
    final patch = _mt32Patch;
    if (patch == null) return 'MT-32 patch unavailable';
    return '${patch.variant.name} - ${patch.timbreCount} timbres';
  }

  Widget _buildAdLibList() {
    final bank = _adLibResult?.bank;
    if (bank == null) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          'No AdLib bank available: ${_adLibResult?.reason ?? 'unavailable'}',
          style: const TextStyle(color: AgiTheme.egaMuted, fontSize: 12),
        ),
      );
    }
    return ListView.builder(
      itemCount: bank.instrumentCount,
      itemBuilder: (context, i) {
        final instrument = bank.instruments[i];
        return ListTile(
          dense: true,
          selected: i == _selectedAdLib,
          title: Text('Patch $i'),
          subtitle: Text(
            instrument.debugString(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 10, color: AgiTheme.egaMuted),
          ),
          onTap: () {
            _player.stop();
            setState(() {
              _selectedAdLib = i;
              _auditionPlaying = false;
            });
          },
        );
      },
    );
  }

  String _timbreDisplayName(Uint8List record, int index) {
    final name = TimbreParam(record, 0).common.name.trim();
    final printable = name.isNotEmpty &&
        name.codeUnits.every((c) => c >= 32 && c < 127);
    return printable ? name : 'Timbre $index';
  }

  Widget _buildMt32List() {
    final patch = _mt32Patch;
    if (patch == null) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          'No MT-32 patch available: ${_mt32PatchReason ?? 'unavailable'}',
          style: const TextStyle(color: AgiTheme.egaMuted, fontSize: 12),
        ),
      );
    }
    if (patch.timbres.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(12),
        child: Text(
          'This patch carries no timbres.',
          style: TextStyle(color: AgiTheme.egaMuted, fontSize: 12),
        ),
      );
    }
    return ListView.builder(
      itemCount: patch.timbres.length,
      itemBuilder: (context, i) {
        return ListTile(
          dense: true,
          selected: i == _selectedTimbre,
          title: Text('Timbre $i: ${_timbreDisplayName(patch.timbres[i], i)}'),
          onTap: () {
            _player.stop();
            setState(() {
              _selectedTimbre = i;
              _auditionPlaying = false;
            });
          },
        );
      },
    );
  }

  Widget _buildDetailPanel(SciVolumeManager vol) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: _source == _PatchSource.adLib
          ? _buildAdLibDetail(vol)
          : _buildMt32Detail(vol),
    );
  }

  Widget _sectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 6),
      child: Text(
        title,
        style: const TextStyle(
          color: AgiTheme.egaAmber,
          fontWeight: FontWeight.bold,
          fontSize: 13,
        ),
      ),
    );
  }

  Widget _fieldRow(String label, Object value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 230,
            child: Text(
              label,
              style: const TextStyle(color: AgiTheme.egaMuted, fontSize: 12),
            ),
          ),
          Expanded(
            child: SelectableText(
              '$value',
              style: const TextStyle(
                color: AgiTheme.egaWhite,
                fontFamily: 'Courier',
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _auditionButton({required bool enabled, required VoidCallback onPlay}) {
    return ElevatedButton.icon(
      onPressed: !enabled && !_auditionPlaying
          ? null
          : (_auditionPlaying ? _stopAudition : onPlay),
      icon: Icon(_auditionPlaying ? Icons.stop : Icons.play_arrow, size: 16),
      label: Text(_auditionPlaying ? 'Stop' : 'Play'),
    );
  }

  Widget _buildAdLibDetail(SciVolumeManager vol) {
    final result = _adLibResult;
    final bank = result?.bank;
    if (bank == null) {
      return Text(
        'No AdLib bank available: ${result?.reason ?? 'unavailable'}',
        style: const TextStyle(color: AgiTheme.egaMuted),
      );
    }
    final index = _selectedAdLib.clamp(0, bank.instrumentCount - 1);
    final instrument = bank.instruments[index];
    final op0 = instrument.operator0;
    final op1 = instrument.operator1;
    final mod = instrument.modulator;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Patch $index',
          style: const TextStyle(
            color: AgiTheme.egaWhite,
            fontWeight: FontWeight.bold,
            fontSize: 16,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Provenance: ${result!.provenance.name} - '
          '${bank.instrumentCount} instruments (${bank.kind.name}, '
          '${bank.containerSize} bytes)',
          style: const TextStyle(color: AgiTheme.egaMuted, fontSize: 12),
        ),
        const SizedBox(height: 8),
        _auditionButton(enabled: true, onPlay: _startAdLibAudition),
        _sectionTitle('Operator 0'),
        _fieldRow('kbScaleLevel', op0.kbScaleLevel),
        _fieldRow('frequencyMult', op0.frequencyMult),
        _fieldRow('attackRate', op0.attackRate),
        _fieldRow('sustainLevel', op0.sustainLevel),
        _fieldRow('envelopeType', op0.envelopeType),
        _fieldRow('decayRate', op0.decayRate),
        _fieldRow('releaseRate', op0.releaseRate),
        _fieldRow('totalLevel', op0.totalLevel),
        _fieldRow('amplitudeMod', op0.amplitudeMod),
        _fieldRow('vibrato', op0.vibrato),
        _fieldRow('kbScaleRate', op0.kbScaleRate),
        _fieldRow('waveForm', op0.waveForm),
        _sectionTitle('Operator 1'),
        _fieldRow('kbScaleLevel', op1.kbScaleLevel),
        _fieldRow('frequencyMult', op1.frequencyMult),
        _fieldRow('attackRate', op1.attackRate),
        _fieldRow('sustainLevel', op1.sustainLevel),
        _fieldRow('envelopeType', op1.envelopeType),
        _fieldRow('decayRate', op1.decayRate),
        _fieldRow('releaseRate', op1.releaseRate),
        _fieldRow('totalLevel', op1.totalLevel),
        _fieldRow('amplitudeMod', op1.amplitudeMod),
        _fieldRow('vibrato', op1.vibrato),
        _fieldRow('kbScaleRate', op1.kbScaleRate),
        _fieldRow('waveForm', op1.waveForm),
        _sectionTitle('Modulator'),
        _fieldRow('feedback', mod.feedback),
        _fieldRow('algorithm', mod.algorithm),
        _sectionTitle('Raw record (28 bytes)'),
        SelectableText(
          instrument.rawBytes
              .map((b) => b.toRadixString(16).padLeft(2, '0'))
              .join(' '),
          style: const TextStyle(
            color: AgiTheme.egaMuted,
            fontFamily: 'Courier',
            fontSize: 11,
          ),
        ),
      ],
    );
  }

  String _decodeLcd(Uint8List bytes) {
    final buf = StringBuffer();
    for (final b in bytes) {
      buf.writeCharCode(b >= 32 && b < 127 ? b : 32);
    }
    return buf.toString().trimRight();
  }

  String _humanize(String getterName) {
    final spaced = getterName.replaceAllMapped(
      RegExp(r'(?<=[a-z0-9])(?=[A-Z])'),
      (_) => ' ',
    );
    if (spaced.isEmpty) return spaced;
    return spaced[0].toUpperCase() + spaced.substring(1);
  }

  List<Widget> _partialRows(PartialParam partial) {
    final rows = <Widget>[];
    void add(String label, int value) =>
        rows.add(_fieldRow(_humanize(label), value));
    void subTitle(String title) => rows.add(
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: Text(
              title,
              style: const TextStyle(
                color: AgiTheme.egaCyan,
                fontWeight: FontWeight.bold,
                fontSize: 12,
              ),
            ),
          ),
        );

    final wg = partial.wg;
    subTitle('WG');
    add('pitchCoarse', wg.pitchCoarse);
    add('pitchFine', wg.pitchFine);
    add('pitchKeyfollow', wg.pitchKeyfollow);
    add('pitchBenderEnabled', wg.pitchBenderEnabled);
    add('waveform', wg.waveform);
    add('pcmWave', wg.pcmWave);
    add('pulseWidth', wg.pulseWidth);
    add('pulseWidthVeloSensitivity', wg.pulseWidthVeloSensitivity);

    final pitchEnv = partial.pitchEnv;
    subTitle('Pitch env');
    add('depth', pitchEnv.depth);
    add('veloSensitivity', pitchEnv.veloSensitivity);
    add('timeKeyfollow', pitchEnv.timeKeyfollow);
    for (var i = 0; i < 4; i++) {
      add('time[$i]', pitchEnv.time(i));
    }
    for (var i = 0; i < 5; i++) {
      add('level[$i]', pitchEnv.level(i));
    }

    final pitchLfo = partial.pitchLFO;
    subTitle('Pitch LFO');
    add('rate', pitchLfo.rate);
    add('depth', pitchLfo.depth);
    add('modSensitivity', pitchLfo.modSensitivity);

    final tvf = partial.tvf;
    subTitle('TVF');
    add('cutoff', tvf.cutoff);
    add('resonance', tvf.resonance);
    add('keyfollow', tvf.keyfollow);
    add('biasPoint', tvf.biasPoint);
    add('biasLevel', tvf.biasLevel);
    add('envDepth', tvf.envDepth);
    add('envVeloSensitivity', tvf.envVeloSensitivity);
    add('envDepthKeyfollow', tvf.envDepthKeyfollow);
    add('envTimeKeyfollow', tvf.envTimeKeyfollow);
    for (var i = 0; i < 5; i++) {
      add('envTime[$i]', tvf.envTime(i));
    }
    for (var i = 0; i < 4; i++) {
      add('envLevel[$i]', tvf.envLevel(i));
    }

    final tva = partial.tva;
    subTitle('TVA');
    add('level', tva.level);
    add('veloSensitivity', tva.veloSensitivity);
    add('biasPoint1', tva.biasPoint1);
    add('biasLevel1', tva.biasLevel1);
    add('biasPoint2', tva.biasPoint2);
    add('biasLevel2', tva.biasLevel2);
    add('envTimeKeyfollow', tva.envTimeKeyfollow);
    add('envTimeVeloSensitivity', tva.envTimeVeloSensitivity);
    for (var i = 0; i < 5; i++) {
      add('envTime[$i]', tva.envTime(i));
    }
    for (var i = 0; i < 4; i++) {
      add('envLevel[$i]', tva.envLevel(i));
    }
    return rows;
  }

  String _hexDump(Uint8List bytes) {
    final lines = <String>[];
    for (var offset = 0; offset < bytes.length; offset += 16) {
      final end = offset + 16 > bytes.length ? bytes.length : offset + 16;
      final hex = bytes
          .sublist(offset, end)
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join(' ');
      lines.add('${offset.toRadixString(16).padLeft(4, '0')}  $hex');
    }
    return lines.join('\n');
  }

  Widget _buildMt32Detail(SciVolumeManager vol) {
    final patch = _mt32Patch;
    if (patch == null) {
      return Text(
        'No MT-32 patch available: ${_mt32PatchReason ?? 'unavailable'}',
        style: const TextStyle(color: AgiTheme.egaMuted),
      );
    }
    final unavailable = _mt32UnavailableReason;
    final hasTimbre = patch.timbres.isNotEmpty;
    final index = hasTimbre
        ? _selectedTimbre.clamp(0, patch.timbres.length - 1)
        : 0;
    final record = hasTimbre ? patch.timbres[index] : Uint8List(246);
    final timbre = TimbreParam(record, 0);
    final common = timbre.common;
    final muteBits = common.partialMute.toRadixString(2).padLeft(4, '0');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'MT-32 Patch',
          style: TextStyle(
            color: AgiTheme.egaWhite,
            fontWeight: FontWeight.bold,
            fontSize: 16,
          ),
        ),
        const SizedBox(height: 4),
        _fieldRow('Variant', patch.variant.name),
        _fieldRow('Before text', _decodeLcd(patch.beforeTextBytes)),
        _fieldRow('After text', _decodeLcd(patch.afterTextBytes)),
        _fieldRow('Goodbye text', _decodeLcd(patch.goodbyeTextBytes)),
        _fieldRow('Master volume (raw)', patch.masterVolumeRaw),
        _fieldRow(
          'Default reverb index',
          '${patch.defaultReverbIndex} '
              '(${patch.reverbConfigs.length} reverb configs)',
        ),
        _fieldRow('Timbre count', patch.timbreCount),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          children: [
            Chip(
              label: Text(
                patch.hasPatches49To96 ? 'patches 49-96' : 'no patches 49-96',
              ),
            ),
            Chip(
              label: Text(patch.hasRhythmSection ? 'rhythm' : 'no rhythm'),
            ),
          ],
        ),
        if (unavailable != null) ...[
          const SizedBox(height: 8),
          Text(
            'Audition unavailable: $unavailable',
            style: const TextStyle(color: AgiTheme.egaRed, fontSize: 12),
          ),
        ],
        const SizedBox(height: 8),
        _auditionButton(
          enabled: unavailable == null && hasTimbre,
          onPlay: _startMt32Audition,
        ),
        if (!hasTimbre)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'This patch carries no timbres to inspect.',
              style: TextStyle(color: AgiTheme.egaMuted, fontSize: 12),
            ),
          ),
        _sectionTitle('Timbre $index - common'),
        _fieldRow('Name', common.name.trim()),
        _fieldRow(
          'Partial structure 12',
          '${common.partialStructure12} '
              '(${common.partialStructure12 + 1} in 1-based)',
        ),
        _fieldRow(
          'Partial structure 34',
          '${common.partialStructure34} '
              '(${common.partialStructure34 + 1} in 1-based)',
        ),
        _fieldRow('Partial mute', '$muteBits (binary, value ${common.partialMute})'),
        _fieldRow('No sustain', common.noSustain),
        for (var p = 0; p < 4; p++)
          ExpansionTile(
            title: Text('Partial ${p + 1}'),
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 16, bottom: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: _partialRows(timbre.partial(p)),
                ),
              ),
            ],
          ),
        Row(
          children: [
            Switch(
              value: _hexView,
              onChanged: (v) => setState(() => _hexView = v),
            ),
            const Text('Hex view'),
          ],
        ),
        if (_hexView)
          SelectableText(
            _hexDump(record),
            style: const TextStyle(
              color: AgiTheme.egaWhite,
              fontFamily: 'Courier',
              fontSize: 11,
            ),
          ),
      ],
    );
  }
}
