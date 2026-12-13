import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/agi_sound_player.dart';
import 'package:flutter_agigame/audio/audio_output_sink.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/ui/core/theme.dart';
import 'package:flutter_agigame/ui/providers/game_launcher_provider.dart';
import 'package:flutter_agigame/ui/screens/browsers/sci_patch_browser_screen.dart';

/// Minimal synthetic AdLib bank (48 sine records, 1344 bytes) as a
/// loose `patch.003` file: 2-byte patch header (extra-header length
/// 0) followed by the bank. Mirrors the sound-browser fixture.
Uint8List syntheticPatch003() {
  final record = Uint8List.fromList([
    0, 1, 0, 15, 0, 1, 8, 8, 63, 0, 0, 0, 0, 0,
    1, 0, 15, 0, 1, 8, 8, 0, 0, 0, 0, 0, 0, 0,
  ]);
  final bank = Uint8List(1344);
  for (var i = 0; i < 48; i++) {
    bank.setRange(28 * i, 28 * i + 28, record);
  }
  return Uint8List.fromList([0, 0, ...bank]);
}

/// Minimal 2-timbre MT-32 patch (streaming-test builder shape).
Uint8List patch001Bytes() {
  const timbres = 2;
  final size = kSciMt32HeaderSize + kSciMt32TimbreRecordSize * timbres;
  final buf = Uint8List(size);
  buf[60] = 42;
  buf[61] = 0;
  buf[62] = 3;
  for (var j = 0; j < 3; j++) {
    for (var i = 0; i < 11; i++) {
      buf[74 + j * 11 + i] = (i * 20 + j) & 0xFF;
    }
  }
  for (var k = 0; k < 256; k++) {
    buf[107 + k] = k & 0xFF;
  }
  for (var k = 0; k < 128; k++) {
    buf[107 + 256 + k] = (0x80 + k) & 0xFF;
  }
  buf[491] = timbres;
  for (var t = 0; t < timbres; t++) {
    for (var k = 0; k < kSciMt32TimbreRecordSize; k++) {
      buf[492 + 246 * t + k] = (t * 7 + k) & 0xFF;
    }
  }
  assert(SciMt32Patch.classify(buf) == SciMt32PatchKind.mt32);
  return buf;
}

/// Volume dir: empty resource map + loose patch.003 / patch.001
/// (patch.001 carries the 4-byte extra header the loose loader
/// strips, mirroring sci_mt32_kernel_streaming_test.dart).
Directory makeVolumeDir() {
  final dir = Directory.systemTemp.createTempSync('sci_patch_browser_test_');
  final mapData = Uint8List(6);
  final mbd = ByteData.sublistView(mapData);
  mbd.setUint32(2, 0xFFFFFFFF, Endian.little);
  File('${dir.path}/RESOURCE.MAP').writeAsBytesSync(mapData);
  File('${dir.path}/RESOURCE.000').writeAsBytesSync(Uint8List(0));
  File('${dir.path}/patch.003').writeAsBytesSync(syntheticPatch003());
  final loose = Uint8List(2 + 4 + patch001Bytes().length);
  loose[0] = 0x89;
  loose[1] = 4;
  loose.setRange(6, 6 + patch001Bytes().length, patch001Bytes());
  File('${dir.path}/patch.001').writeAsBytesSync(loose);
  return dir;
}

void main() {
  late Directory dir;
  late SciVolumeManager vol;
  late ProviderContainer container;
  late AgiSoundPlayer player;

  setUp(() {
    dir = makeVolumeDir();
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

  Future<void> pumpBrowser(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AgiTheme.darkTheme,
          home: SciPatchBrowserScreen(soundPlayer: player),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('both tabs render; AdLib rows and operator fields show', (
    tester,
  ) async {
    await pumpBrowser(tester);
    expect(tester.takeException(), isNull);

    expect(find.text('SCI PATCH BROWSER'), findsOneWidget);
    expect(find.text('AdLib Bank'), findsOneWidget);
    expect(find.text('MT-32 Patch'), findsOneWidget);

    // AdLib list rows (title in list + detail heading).
    expect(find.text('Patch 0'), findsWidgets);
    expect(find.text('Patch 1', skipOffstage: false), findsWidgets);

    // Structured operator/modulator fields for the selected patch.
    expect(find.text('kbScaleLevel', skipOffstage: false), findsWidgets);
    expect(find.text('frequencyMult', skipOffstage: false), findsWidgets);
    expect(find.text('feedback', skipOffstage: false), findsOneWidget);
    expect(find.text('algorithm', skipOffstage: false), findsOneWidget);
    expect(find.textContaining('loosePatch'), findsWidgets);
    expect(find.textContaining('48 instruments'), findsWidgets);

    // Selecting Patch 1 updates the detail heading.
    await tester.ensureVisible(find.text('Patch 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Patch 1'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Patch 1'), findsWidgets);
  });

  testWidgets('MT-32 tab shows variant, timbre rows and common params', (
    tester,
  ) async {
    await pumpBrowser(tester);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('MT-32 Patch'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Header: variant value + timbre count.
    expect(find.text('patchResource', skipOffstage: false), findsOneWidget);
    expect(find.text('Timbre count', skipOffstage: false), findsOneWidget);

    // Timbre rows (synthetic records have blank names -> fallback).
    expect(find.textContaining('Timbre 0'), findsWidgets);
    expect(find.textContaining('Timbre 1'), findsWidgets);

    // Common params of the selected timbre.
    expect(find.text('Partial structure 12', skipOffstage: false),
        findsOneWidget);
    expect(
        find.text('Partial structure 34', skipOffstage: false), findsOneWidget);
    expect(find.text('Partial mute', skipOffstage: false), findsOneWidget);
    expect(find.text('No sustain', skipOffstage: false), findsOneWidget);
    expect(find.textContaining('1100', skipOffstage: false), findsWidgets);
  });

  testWidgets('shows empty message without a game', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    container.read(launcherProvider.notifier).state = const LauncherState();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AgiTheme.darkTheme,
          home: SciPatchBrowserScreen(soundPlayer: player),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('No SCI game loaded'), findsOneWidget);
  });
}
