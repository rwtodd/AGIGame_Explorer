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

/// Hand-built RESOURCE.MAP/RESOURCE.000 with a single sound resource
/// (number 1), copied from
/// test/sci/sci_mt32_kernel_streaming_test.dart.
Directory makeVolumeDir(Uint8List soundBytes) {
  final dir = Directory.systemTemp.createTempSync('sci_sound_browser_test_');
  final mapData = Uint8List(12);
  final mbd = ByteData.sublistView(mapData);
  mbd.setUint16(0, (SciResourceType.sound.typeCode << 11) | 1, Endian.little);
  mbd.setUint32(2, 0, Endian.little);
  mbd.setUint32(8, 0xFFFFFFFF, Endian.little);
  File('${dir.path}/RESOURCE.MAP').writeAsBytesSync(mapData);
  final volData = Uint8List(8 + soundBytes.length);
  final vbd = ByteData.sublistView(volData);
  vbd.setUint16(0, (SciResourceType.sound.typeCode << 11) | 1, Endian.little);
  vbd.setUint16(2, soundBytes.length + 4, Endian.little);
  vbd.setUint16(4, soundBytes.length, Endian.little);
  vbd.setUint16(6, 0, Endian.little);
  volData.setRange(8, 8 + soundBytes.length, soundBytes);
  File('${dir.path}/RESOURCE.000').writeAsBytesSync(volData);
  return dir;
}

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

  testWidgets('SciSoundBrowserScreen renders selector, configs, info, exports',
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

    // All three configuration labels render.
    expect(find.text('AdLib / Sound Blaster (OPL2)'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^MT-32 \((DART|FFI)\)$')), findsOneWidget);
    expect(find.text('Legacy (tone synth)'), findsOneWidget);

    // Track info shows the tick count (end of track at tick 70).
    expect(find.text('Total ticks'), findsOneWidget);
    expect(find.text('70'), findsOneWidget);

    // Export buttons exist.
    expect(find.text('EXPORT WAV'), findsOneWidget);
    expect(find.text('EXPORT MIDI'), findsOneWidget);
  });

  testWidgets('SciSoundBrowserScreen shows empty message without a game',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    container.read(launcherProvider.notifier).state =
        const LauncherState();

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
}
