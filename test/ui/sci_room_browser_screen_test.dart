import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/ui/core/theme.dart';
import 'package:flutter_agigame/ui/providers/game_launcher_provider.dart';
import 'package:flutter_agigame/ui/screens/browsers/sci_room_browser_screen.dart';

import '../support/reference_games.dart';

void main() {
  group('SciRoomBrowserScreen', skip: referenceGameSkip('police-quest-2'), () {
    testWidgets('shows world map and detail for first PQ2 room', (
      tester,
    ) async {
      if (skipIfPathMissing('reference_games/police-quest-2')) return;

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final vol = SciVolumeManager.fromDirectory(
        'reference_games/police-quest-2',
      );
      addTearDown(vol.close);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(launcherProvider.notifier);
      notifier.state = notifier.state.copyWith(
        status: LauncherStatus.loaded,
        sciVolumeManager: vol,
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AgiTheme.darkTheme,
            home: const SciRoomBrowserScreen(),
          ),
        ),
      );
      await tester.pump();

      // Bounded real-async pump loop until the lazy index build lands
      // and the detail panel shows the first (lowest-script) room.
      // The first PQ2 room is script 1 (asserted in the index test).
      var loaded = false;
      for (var i = 0; i < 3000; i++) {
        // buildSciCodeIndex yields on zero-delay timers every few
        // scripts; advancing the fake clock with pump() lets those
        // timers fire and the synchronous chunks run.
        await tester.pump(const Duration(milliseconds: 16));
        if (find.byKey(const ValueKey('sciRoomMap')).evaluate().isNotEmpty &&
            find.text('1').evaluate().isNotEmpty) {
          loaded = true;
          break;
        }
      }
      expect(loaded, isTrue, reason: 'index build finished within bound');
      expect(tester.takeException(), isNull);

      expect(find.byKey(const ValueKey('sciRoomMap')), findsOneWidget);
      expect(
        tester.widget(find.byKey(const ValueKey('sciRoomMap'))),
        isA<CustomPaint>(),
      );
      // Detail panel: script row for the first room, EXITS section.
      expect(find.text('Script'), findsOneWidget);
      expect(find.text('1'), findsWidgets);
      expect(find.text('EXITS'), findsOneWidget);
      // PQ2 rm1 (script 1) sends newRoom with constant targets
      // (verified in sci_code_index_test: rm1Targets non-empty).
      expect(find.text('LEADS TO (newRoom)'), findsOneWidget);
      expect(
        find.text('bright = declared exits • dim = newRoom sends'),
        findsOneWidget,
      );
      expect(find.text('CONNECTED FROM'), findsOneWidget);

      // Layout helper sanity (pure-function check alongside the UI).
      expect(computeSciRoomLayout(const []), isEmpty);
    }, timeout: const Timeout(Duration(minutes: 5)));

    testWidgets('shows empty message without a game', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(launcherProvider.notifier).state = const LauncherState();

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AgiTheme.darkTheme,
            home: const SciRoomBrowserScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('No SCI game loaded'), findsOneWidget);
    });
  });
}
