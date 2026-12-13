import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/agi_sound_player.dart';
import 'package:flutter_agigame/audio/audio_output_sink.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/ui/core/theme.dart';
import 'package:flutter_agigame/ui/providers/game_launcher_provider.dart';
import 'package:flutter_agigame/ui/screens/browsers/sci_sound_browser_screen.dart';

/// Sound with a channel-1 note (late header): CC7 127, program 0,
/// note on at tick 30, cue 42 at tick 30, note off at tick 60,
/// end of track at tick 70. Copied from
/// test/sci/sci_mt32_kernel_streaming_test.dart.
Uint8List mt32Sound() {
  final header = Uint8List(33);
  header[0] = 0;
  header[3] = 0;
  header[4] = 0x01; // channel 1 play mask (MT-32 bit).
  return (BytesBuilder()
        ..add(header)
        ..add([
          0x00, 0xB1, 7, 127, // CC7
          0x00, 0xC1, 0, // program 0
          30, 0x91, 60, 100, // note on @tick 30
          0x00, 0xCF, 42, // cue 42 @tick 30 (ch 15)
          30, 0x81, 60, 0, // note off @tick 60
          0x0A, 0xFC, // end of track @tick 70
        ]))
      .toBytes();
}

/// Hand-built RESOURCE.MAP/RESOURCE.000 with sound resources numbered
/// 1..n in order, based on the fixture copied from
/// test/sci/sci_mt32_kernel_streaming_test.dart.
Directory makeVolumeDirForSounds(List<Uint8List> sounds) {
  final dir = Directory.systemTemp.createTempSync('sci_sound_browser_test_');
  final mapData = Uint8List(sounds.length * 6 + 6);
  final mbd = ByteData.sublistView(mapData);
  var volOffset = 0;
  for (var i = 0; i < sounds.length; i++) {
    mbd.setUint16(
      i * 6,
      (SciResourceType.sound.typeCode << 11) | (i + 1),
      Endian.little,
    );
    mbd.setUint32(i * 6 + 2, volOffset, Endian.little);
    volOffset += 8 + sounds[i].length;
  }
  mbd.setUint32(sounds.length * 6 + 2, 0xFFFFFFFF, Endian.little);
  File('${dir.path}/RESOURCE.MAP').writeAsBytesSync(mapData);
  final volData = Uint8List(volOffset);
  final vbd = ByteData.sublistView(volData);
  var at = 0;
  for (var i = 0; i < sounds.length; i++) {
    final soundBytes = sounds[i];
    vbd.setUint16(
      at,
      (SciResourceType.sound.typeCode << 11) | (i + 1),
      Endian.little,
    );
    vbd.setUint16(at + 2, soundBytes.length + 4, Endian.little);
    vbd.setUint16(at + 4, soundBytes.length, Endian.little);
    vbd.setUint16(at + 6, 0, Endian.little);
    volData.setRange(at + 8, at + 8 + soundBytes.length, soundBytes);
    at += 8 + soundBytes.length;
  }
  File('${dir.path}/RESOURCE.000').writeAsBytesSync(volData);
  return dir;
}

Directory makeVolumeDir(Uint8List soundBytes) =>
    makeVolumeDirForSounds([soundBytes]);

/// Minimal synthetic AdLib bank (48 sine records, 1344 bytes) as a
/// loose `patch.003` file: 2-byte patch header (extra-header length
/// 0) followed by the bank. Mirrors makeSineBank in
/// test/audio/sci_adlib_pcm_source_test.dart.
Uint8List syntheticPatch003() {
  final record = Uint8List.fromList([
    0, 1, 0, 15, 0, 1, 8, 8, 63, 0, 0, 0, 0, 0, //
    1, 0, 15, 0, 1, 8, 8, 0, 0, 0, 0, 0, 0, 0,
  ]);
  final bank = Uint8List(1344);
  for (var i = 0; i < 48; i++) {
    bank.setRange(28 * i, 28 * i + 28, record);
  }
  return Uint8List.fromList([0, 0, ...bank]);
}

const _configLabels = [
  'AdLib / Sound Blaster (OPL2 stereo — as in game)',
  'AdLib (OPL2 mono)',
  'Digital sample (Sound Blaster)',
  'MT-32 (Dart port)',
  'MT-32 (FFI munt)',
  'Legacy — Tandy 3-Voice + Noise',
  'Legacy — IBM PC Speaker',
  'Legacy — Enhanced (PWM)',
  'Legacy — FM Presets (OPL2)',
];

void main() {
  late Directory dir;
  late SciVolumeManager vol;
  late ProviderContainer container;
  late AgiSoundPlayer player;

  setUp(() {
    dir = makeVolumeDir(mt32Sound());
    vol = SciVolumeManager.fromDirectory(dir.path);
    container = ProviderContainer();
    final notifier = container.read(launcherProvider.notifier);
    notifier.state = notifier.state.copyWith(
      status: LauncherStatus.loaded,
      sciVolumeManager: vol,
    );
    player = AgiSoundPlayer(sink: NullAudioSink());
  });

  tearDown(() {
    player.dispose();
    try {
      vol.close();
    } catch (_) {}
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<void> pumpBrowser(WidgetTester tester, {int? initial}) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AgiTheme.darkTheme,
          home: SciSoundBrowserScreen(
            initialSoundNumber: initial,
            soundPlayer: player,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tapConfig(WidgetTester tester, String label) async {
    final finder = find.text(label);
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  IconData radioIconFor(WidgetTester tester, String label) {
    final inkWell = find.ancestor(
      of: find.text(label, skipOffstage: false),
      matching: find.byType(InkWell, skipOffstage: false),
    );
    return tester
        .widget<Icon>(
          find.descendant(
            of: inkWell,
            matching: find.byType(Icon, skipOffstage: false),
          ),
        )
        .icon!;
  }

  testWidgets(
    'SciSoundBrowserScreen renders selector, configs, info, exports',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AgiTheme.darkTheme,
            home: SciSoundBrowserScreen(
              initialSoundNumber: 1,
              soundPlayer: player,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);

      // Sound selector shows the (only) sound number.
      expect(find.text('SOUND 1'), findsOneWidget);

      // All nine configuration labels render (skipOffstage: the config
      // list lives in a scroll view taller than the test viewport).
      for (final label in _configLabels) {
        expect(
          find.text(label, skipOffstage: false),
          findsOneWidget,
          reason: label,
        );
      }
      // Group subheadings render too.
      for (final group in ['FM', 'SAMPLE', 'MT-32', 'LEGACY SYNTH']) {
        expect(
          find.text(group, skipOffstage: false),
          findsOneWidget,
          reason: group,
        );
      }

      // Track info shows the tick count (end of track at tick 70).
      // Below the fold now; skipOffstage false keeps this a render check.
      expect(find.text('Total ticks', skipOffstage: false), findsOneWidget);
      expect(find.text('70', skipOffstage: false), findsOneWidget);

      // Export buttons exist.
      expect(find.text('EXPORT WAV', skipOffstage: false), findsOneWidget);
      expect(find.text('EXPORT MIDI', skipOffstage: false), findsOneWidget);
    },
  );

  testWidgets('unavailable AdLib config stays selectable with real reason', (
    tester,
  ) async {
    await pumpBrowser(tester, initial: 1);
    expect(tester.takeException(), isNull);

    // Default selection is AdLib stereo even though it is unavailable
    // in the synthetic volume (no patch.003 / ADL.DRV).
    const stereoLabel = 'AdLib / Sound Blaster (OPL2 stereo — as in game)';
    expect(radioIconFor(tester, stereoLabel), Icons.radio_button_checked);

    // Move selection away, then back: the unavailable option must
    // still accept the tap (selection never auto-switches away).
    await tapConfig(tester, 'Legacy — Tandy 3-Voice + Noise');
    expect(radioIconFor(tester, stereoLabel), Icons.radio_button_unchecked);

    await tapConfig(tester, stereoLabel);
    expect(radioIconFor(tester, stereoLabel), Icons.radio_button_checked);

    // The loader's real reason shows under both AdLib options (never
    // doubles as a playback attempt: nothing was played).
    expect(
      find.textContaining('Missing patch resource 3', skipOffstage: false),
      findsWidgets,
    );
    expect(find.textContaining('Missing patch resource 3'), findsWidgets);

    // Play and Export WAV stay disabled for the unavailable config.
    final play = tester.widget<ElevatedButton>(
      find.widgetWithText(ElevatedButton, 'Play', skipOffstage: false),
    );
    expect(play.onPressed, isNull);
    final wav = tester.widget<ElevatedButton>(
      find.widgetWithText(ElevatedButton, 'EXPORT WAV', skipOffstage: false),
    );
    expect(wav.onPressed, isNull);
  });

  testWidgets('config selection persists across sound change', (tester) async {
    final dir2 = makeVolumeDirForSounds([mt32Sound(), mt32Sound()]);
    final vol2 = SciVolumeManager.fromDirectory(dir2.path);
    addTearDown(() {
      try {
        vol2.close();
      } catch (_) {}
      if (dir2.existsSync()) dir2.deleteSync(recursive: true);
    });
    final notifier = container.read(launcherProvider.notifier);
    notifier.state = notifier.state.copyWith(sciVolumeManager: vol2);

    await pumpBrowser(tester, initial: 1);
    expect(tester.takeException(), isNull);
    expect(find.text('SOUND 1'), findsOneWidget);

    await tapConfig(tester, 'MT-32 (Dart port)');
    expect(
      radioIconFor(tester, 'MT-32 (Dart port)'),
      Icons.radio_button_checked,
    );

    // Next-sound button: selection must not auto-switch.
    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pumpAndSettle();

    expect(find.text('SOUND 2'), findsOneWidget);
    expect(
      radioIconFor(tester, 'MT-32 (Dart port)'),
      Icons.radio_button_checked,
    );
    expect(
      radioIconFor(tester, 'AdLib / Sound Blaster (OPL2 stereo — as in game)'),
      Icons.radio_button_unchecked,
    );
  });

  testWidgets('SciSoundBrowserScreen shows empty message without a game', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    container.read(launcherProvider.notifier).state = const LauncherState();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AgiTheme.darkTheme,
          home: SciSoundBrowserScreen(soundPlayer: player),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('No SCI game loaded'), findsOneWidget);
  });

  testWidgets('piano roll renders and ruler tap scrubs the readout', (
    tester,
  ) async {
    await pumpBrowser(tester, initial: 1);
    expect(tester.takeException(), isNull);

    // Piano-roll canvas is present (default AdLib config, track parsed).
    // The key sits on the CustomPaint itself.
    final roll = find.byKey(const ValueKey('sciPianoRoll'));
    expect(roll, findsOneWidget);
    expect(tester.widget(roll), isA<CustomPaint>());

    // Tick readout starts at zero.
    expect(find.textContaining('Tick: 0 / 70'), findsOneWidget);

    // Tap at 3/4 width of the ruler: readout moves to a non-zero tick.
    final ruler = find.byKey(const ValueKey('sciTimeRuler'));
    final box = tester.getSize(ruler);
    final origin = tester.getTopLeft(ruler);
    await tester.tapAt(origin + Offset(box.width * 0.75, box.height / 2));
    await tester.pumpAndSettle();

    expect(find.textContaining('Tick: 0 / 70'), findsNothing);
    expect(find.textContaining('Tick:'), findsOneWidget);
    final readout = tester.widget<Text>(find.textContaining('Tick:'));
    final match = RegExp(r'Tick: (\d+) / 70').firstMatch(readout.data!);
    expect(match, isNotNull);
    expect(int.parse(match!.group(1)!), greaterThan(0));
  });

  testWidgets('Enhanced submenu shows waveform and reverb controls', (
    tester,
  ) async {
    await pumpBrowser(tester, initial: 1);
    expect(tester.takeException(), isNull);

    await tapConfig(tester, 'Legacy — Enhanced (PWM)');
    expect(find.text('PWM Square Wave'), findsOneWidget);
    expect(find.text('Reverb DSP: '), findsOneWidget);
    expect(
      find.text('Legacy — Enhanced + Reverb', skipOffstage: false),
      findsNothing,
    );
  });

  testWidgets('FM submenu shows the default preset dropdown', (tester) async {
    await pumpBrowser(tester, initial: 1);
    expect(tester.takeException(), isNull);

    await tapConfig(tester, 'Legacy — FM Presets (OPL2)');
    // Default preset id is neutralKeys -> 'Neutral Keys'.
    expect(find.textContaining('Neutral Keys'), findsWidgets);
    expect(find.text('FM Preset:'), findsOneWidget);
  });

  testWidgets(
    'generic AdLib Play starts progressive playback instantly, '
    'buffers in background, scrubbing works',
    (tester) async {
      // Fixture extension: a loose patch.003 makes the default AdLib
      // stereo config available without a real game bank.
      final dir2 = makeVolumeDir(mt32Sound());
      File('${dir2.path}/patch.003').writeAsBytesSync(syntheticPatch003());
      final vol2 = SciVolumeManager.fromDirectory(dir2.path);
      addTearDown(() {
        try {
          vol2.close();
        } catch (_) {}
        if (dir2.existsSync()) dir2.deleteSync(recursive: true);
      });
      final notifier = container.read(launcherProvider.notifier);
      notifier.state = notifier.state.copyWith(sciVolumeManager: vol2);

      await pumpBrowser(tester, initial: 1);
      expect(tester.takeException(), isNull);

      final playFinder = find.widgetWithText(ElevatedButton, 'Play');
      expect(playFinder, findsOneWidget);
      expect(tester.widget<ElevatedButton>(playFinder).onPressed, isNotNull);

      await tester.ensureVisible(playFinder);
      await tester.tap(playFinder);
      // Playback starts promptly on the progressive source without
      // waiting for the whole track to buffer. (pumpAndSettle would
      // spin on the streaming player's periodic timer once playing.)
      for (var i = 0; i < 10 && !player.isPlaying; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.takeException(), isNull);
      expect(player.isPlaying, isTrue);

      // The background render-ahead loop uses zero-duration delays;
      // pumping lets it finish this short (70-tick) sound, after
      // which the buffered indicator disappears.
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        if (find.textContaining('Buffered').evaluate().isEmpty) break;
      }
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Buffered'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      // Scrubbing the ruler while playing moves the tick readout.
      final tickBefore = RegExp(r'Tick: (\d+) / 70')
          .firstMatch(
            tester.widget<Text>(find.textContaining('Tick:')).data!,
          )
          ?.group(1);
      final ruler = find.byKey(const ValueKey('sciTimeRuler'));
      await tester.ensureVisible(ruler);
      final box = tester.getSize(ruler);
      final origin = tester.getTopLeft(ruler);
      await tester.tapAt(origin + Offset(box.width * 0.75, box.height / 2));
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        final readout =
            tester.widget<Text>(find.textContaining('Tick:')).data!;
        if (RegExp(r'Tick: (\d+) / 70').firstMatch(readout)?.group(1) !=
            tickBefore) {
          break;
        }
      }
      final readout =
          tester.widget<Text>(find.textContaining('Tick:')).data!;
      final scrubbed = int.parse(
        RegExp(r'Tick: (\d+) / 70').firstMatch(readout)!.group(1)!,
      );
      expect(scrubbed, greaterThan(0));

      // Stop (through the button, so the transport rebuilds), then
      // Play again: the single-entry progressive cache hits and
      // playback restarts immediately.
      await tester.tap(find.widgetWithText(OutlinedButton, 'Stop'));
      await tester.pump();
      expect(player.isPlaying, isFalse);
      await tester.ensureVisible(find.widgetWithText(ElevatedButton, 'Play'));
      await tester.tap(find.widgetWithText(ElevatedButton, 'Play'));
      for (var i = 0; i < 10 && !player.isPlaying; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(player.isPlaying, isTrue);
      expect(find.textContaining('Buffered'), findsNothing);

      player.stop();
      await tester.pump();
    },
  );

  testWidgets('channel chip renders with count and toggles muted', (
    tester,
  ) async {
    await pumpBrowser(tester, initial: 1);
    expect(tester.takeException(), isNull);

    // Synthetic sound: one note on channel 1 (0-based) -> 'CH 2'.
    final chip = find.textContaining('CH 2');
    expect(chip, findsOneWidget);
    expect(find.textContaining('muted'), findsNothing);

    await tester.tap(chip);
    await tester.pumpAndSettle();

    expect(find.textContaining('muted'), findsOneWidget);
    // 'All' reset chip appears while any channel is muted.
    expect(find.text('All'), findsOneWidget);
  });
}
