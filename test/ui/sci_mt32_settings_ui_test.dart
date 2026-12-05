// Stage M4: MT-32 device option is enabled (Munt backend, M3).
//
// Sidebar and AV dialog tiles select mt32 like their siblings
// (session + settings persist; AV dialog is settings-only, the SCI
// engine follows via GameScreen's settings listener). Selecting
// MT-32 with no ROMs/library stays safe: the kernel falls back with
// a recorded reason (M3 behavior; the sidebar status line surfaces
// it). The AV dialog ROM-directory field is visible only while
// mt32 is selected.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/engine/agi_game_engine.dart';
import 'package:flutter_agigame/sci/engine/sci_game_engine.dart';
import 'package:flutter_agigame/sci/engine/sci_sound.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/ui/providers/settings_provider.dart';
import 'package:flutter_agigame/ui/widgets/agi_picture_canvas.dart';
import 'package:flutter_agigame/ui/widgets/av_settings_dialog.dart';
import 'package:flutter_agigame/ui/widgets/sidebar_slideout_panel.dart';

void main() {
  group('Stage M4 MT-32 device option', () {
    Future<ProviderContainer> pumpSidebar(
      WidgetTester tester,
      SciGameEngine engine,
      AgiGameEngine coreEngine,
    ) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      late ProviderContainer container;
      await tester.pumpWidget(
        ProviderScope(
          child: Consumer(
            builder: (context, ref, _) {
              container = ProviderScope.containerOf(context);
              return MaterialApp(
                home: Scaffold(
                  body: ListenableBuilder(
                    listenable: engine,
                    builder: (context, _) => SidebarSlideoutPanel(
                      isOpen: true,
                      activeTab: SidebarPanelTab.audio,
                      engine: coreEngine,
                      session: engine,
                      onTabChanged: (_) {},
                      onClose: () {},
                      showCrtShader: false,
                      onCrtShaderChanged: (_) {},
                      showPixelGrid: false,
                      onPixelGridChanged: (_) {},
                      renderBlackTextBackgrounds: false,
                      onRenderBlackTextBackgroundsChanged: (_) {},
                      correctAspectRatio: true,
                      onAspectRatioChanged: (_) {},
                      strictIntegerScaling: false,
                      onStrictIntegerScalingChanged: (_) {},
                      renderMode: AgiPictureRenderMode.shaderComposited,
                      onRenderModeChanged: (_) {},
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      return container;
    }

    Future<ProviderContainer> pumpAvDialog(
      WidgetTester tester,
      AgiGameEngine engine,
    ) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      late ProviderContainer container;
      await tester.pumpWidget(
        ProviderScope(
          child: Consumer(
            builder: (context, ref, _) {
              container = ProviderScope.containerOf(context);
              return MaterialApp(
                home: Scaffold(
                  body: AvSettingsDialog(engine: engine),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      return container;
    }

    testWidgets('sidebar MT-32 tile tap selects mt32 (session + settings)',
        (tester) async {
      final engine = SciGameEngine(volumeManager: SciVolumeManager.empty());
      addTearDown(() => engine.dispose());
      final coreEngine = AgiGameEngine();
      addTearDown(() => coreEngine.dispose());

      final container = await pumpSidebar(tester, engine, coreEngine);

      expect(find.text('MT-32'), findsOneWidget);
      expect(
        find.text('Roland MT-32 via Munt — needs ROMs'),
        findsOneWidget,
      );

      await tester.ensureVisible(find.text('MT-32'));
      await tester.tap(find.text('MT-32'));
      await tester.pumpAndSettle();

      expect(engine.sciMusicDevice, SciMusicDevice.mt32);
      expect(
        container.read(settingsProvider).audio.sciMusicDevice,
        SciMusicDevice.mt32,
      );
      // No sound has played: the status line reports lazy init, and
      // nothing was eager-started by the render.
      expect(
        find.text('MT-32: will initialize on next sound'),
        findsOneWidget,
      );
      expect(engine.mt32SynthOpen, isFalse);
    });

    testWidgets('sidebar SCI devices still work for other devices',
        (tester) async {
      final engine = SciGameEngine(volumeManager: SciVolumeManager.empty());
      addTearDown(() => engine.dispose());
      final coreEngine = AgiGameEngine();
      addTearDown(() => coreEngine.dispose());

      final container = await pumpSidebar(tester, engine, coreEngine);

      await tester.ensureVisible(find.text('AdLib OPL2'));
      await tester.tap(find.text('AdLib OPL2'));
      await tester.pumpAndSettle();

      expect(engine.sciMusicDevice, SciMusicDevice.adLibOpl2);
      expect(
        container.read(settingsProvider).audio.sciMusicDevice,
        SciMusicDevice.adLibOpl2,
      );
      expect(find.text('MT-32: will initialize on next sound'), findsNothing);
    });

    testWidgets('AV dialog MT-32 option tap selects mt32', (tester) async {
      final engine = AgiGameEngine();
      addTearDown(() => engine.dispose());

      final container = await pumpAvDialog(tester, engine);

      expect(find.text('Roland MT-32'), findsOneWidget);
      expect(
        find.text('Roland MT-32 via Munt — needs ROMs'),
        findsOneWidget,
      );

      await tester.ensureVisible(find.text('Roland MT-32'));
      await tester.tap(find.text('Roland MT-32'));
      await tester.pumpAndSettle();

      expect(
        container.read(settingsProvider).audio.sciMusicDevice,
        SciMusicDevice.mt32,
      );
    });

    testWidgets(
        'AV dialog ROM field visible only when mt32 selected; '
        'shows persisted value and Clear clears it', (tester) async {
      final engine = AgiGameEngine();
      addTearDown(() => engine.dispose());

      final container = await pumpAvDialog(tester, engine);

      // Hidden while another device is selected.
      expect(find.text('MT-32 ROM DIRECTORY'), findsNothing);
      expect(find.byType(TextField), findsNothing);

      container
          .read(settingsProvider.notifier)
          .setMt32RomDirectory('/roms/mt32');
      await tester.ensureVisible(find.text('Roland MT-32'));
      await tester.tap(find.text('Roland MT-32'));
      await tester.pumpAndSettle();

      expect(find.text('MT-32 ROM DIRECTORY'), findsOneWidget);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller?.text, '/roms/mt32');
      expect(field.decoration?.hintText, 'Not set — game folder is searched');
      expect(find.text('Browse'), findsOneWidget);

      await tester.ensureVisible(find.text('Clear'));
      await tester.tap(find.text('Clear'));
      await tester.pumpAndSettle();

      expect(container.read(settingsProvider).audio.mt32RomDirectory, '');
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        '',
      );
    });
  });
}
