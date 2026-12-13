import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/sci/engine/sci_seg_manager.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/ui/screens/browsers/sci_script_browser_screen.dart';

import '../support/reference_games.dart';

void main() {
  group(
    'SciScriptBrowserScreen Widget Tests',
    skip: referenceGameSkip('police-quest-2'),
    () {
      late SciVolumeManager vm;

      setUp(() {
        vm = SciVolumeManager.fromDirectory('reference_games/police-quest-2');
      });

      testWidgets(
        'mounts cleanly, displays Decompiled tab, and switches tabs',
        (tester) async {
          tester.view.physicalSize = const Size(1920, 1080);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() => tester.view.resetPhysicalSize());

          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                home: SciScriptBrowserScreen(
                  initialScriptNumber: 0,
                  volumeManager: vm,
                ),
              ),
            ),
          );

          await tester.pumpAndSettle();

          // Verify app bar title
          expect(find.text('SCI Script Browser'), findsOneWidget);
          expect(find.text('Script 0'), findsWidgets);

          // Verify tab titles
          expect(find.text('Decompiled'), findsOneWidget);
          expect(find.text('Disassembly'), findsOneWidget);
          expect(find.textContaining('Objects ('), findsOneWidget);
          expect(find.textContaining('Strings ('), findsOneWidget);
          expect(find.text('Exports & Locals'), findsOneWidget);
          expect(find.text('Hierarchy'), findsOneWidget);
          expect(find.text('References'), findsOneWidget);

          // Switch to Disassembly tab
          await tester.tap(find.text('Disassembly'));
          await tester.pumpAndSettle();

          // Verify disassembly contents
          expect(find.byType(ListView), findsWidgets);

          // Switch to Objects tab
          await tester.tap(find.textContaining('Objects ('));
          await tester.pumpAndSettle();

          // PQ object should be listed
          expect(find.text('PQ'), findsWidgets);
          expect(find.text('INSTANCE'), findsWidgets);

          // Switch to Strings tab
          await tester.tap(find.textContaining('Strings ('));
          await tester.pumpAndSettle();
          expect(find.byType(ListView), findsWidgets);

          // Switch to Exports & Locals tab
          await tester.tap(find.text('Exports & Locals'));
          await tester.pumpAndSettle();
          expect(find.text('Exports Table'), findsOneWidget);
          expect(find.text('Local Variables'), findsOneWidget);
        },
      );

      testWidgets('Hierarchy and References tabs build the code index', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(1920, 1080);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: SciScriptBrowserScreen(
                initialScriptNumber: 0,
                volumeManager: vm,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Hierarchy'));
        await tester.pump();

        // Bounded pump loop: the index build yields every 4 scripts via
        // Future.delayed(Duration.zero), which fake-async pumps flush.
        // Avoid pumpAndSettle while the progress spinner is up.
        var foundGame = false;
        for (var i = 0; i < 600 && !foundGame; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          // 'Obj' is a depth-0 root class near the top of the
          // depth-sorted list; 'Game : Obj' may sit below the fold
          // in the lazy ListView and never be built.
          foundGame =
              find.text('Obj').evaluate().isNotEmpty &&
              find.text('Filter classes and methods...').evaluate().isNotEmpty;
        }
        // In fake async the build can complete between frames (the
        // "Indexing scripts" progress text may never be painted), so
        // the class listing itself is asserted, not the progress text.
        expect(
          foundGame,
          isTrue,
          reason: 'Hierarchy tab should list PQ2 root class Obj after indexing',
        );

        // References tab reuses the cached index.
        await tester.tap(find.text('References'));
        // Index is cached (no spinner), so settle the tab animation.
        await tester.pumpAndSettle();

        final refSearch = find.ancestor(
          of: find.text('Filter selectors...'),
          matching: find.byType(TextField),
        );
        expect(refSearch, findsOneWidget);
        await tester.enterText(refSearch, 'init');
        await tester.pump();

        // The search field's own editable text also matches 'init';
        // target the selector row specifically.
        final initTile = find.descendant(
          of: find.byType(ListTile),
          matching: find.text('init'),
        );
        expect(initTile, findsWidgets);
        await tester.tap(initTile.first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.textContaining('Implemented by ('), findsOneWidget);
        // The detail list is long (128 implementations); scroll down
        // until the references header is built.
        final detailScrollable = tester.state<ScrollableState>(
          find
              .ancestor(
                of: find.textContaining('Implemented by ('),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        var foundRefs = false;
        for (var i = 0; i < 12 && !foundRefs; i++) {
          detailScrollable.position.jumpTo(
            detailScrollable.position.pixels + 1500,
          );
          await tester.pump(const Duration(milliseconds: 100));
          foundRefs = find
              .textContaining('Referenced from (')
              .evaluate()
              .isNotEmpty;
        }
        expect(
          foundRefs,
          isTrue,
          reason: 'References detail should show Referenced from header',
        );
      }, timeout: const Timeout(Duration(minutes: 5)));

      testWidgets('search filtering and Go to Address dialog work', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(1920, 1080);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: SciScriptBrowserScreen(
                initialScriptNumber: 0,
                volumeManager: vm,
              ),
            ),
          ),
        );

        await tester.pumpAndSettle();

        // Enter search query
        final searchInput = find.byType(TextField);
        expect(searchInput, findsOneWidget);
        await tester.enterText(searchInput, 'instance');
        await tester.pumpAndSettle();

        expect(find.textContaining('matches'), findsOneWidget);

        // Clear search
        final clearButton = find.byIcon(Icons.clear);
        expect(clearButton, findsOneWidget);
        await tester.tap(clearButton);
        await tester.pumpAndSettle();

        // Open Go to Address dialog
        final navButton = find.byIcon(Icons.navigation);
        expect(navButton, findsOneWidget);
        await tester.tap(navButton);
        await tester.pumpAndSettle();

        expect(find.text('Go to Script Offset'), findsOneWidget);
        await tester.enterText(find.byType(TextField).last, '0100');
        await tester.tap(find.text('Go'));
        await tester.pumpAndSettle();
      });

      testWidgets('switching scripts and history back navigation works', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(1920, 1080);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: SciScriptBrowserScreen(
                initialScriptNumber: 0,
                volumeManager: vm,
              ),
            ),
          ),
        );

        await tester.pumpAndSettle();

        // Click Next Chevron to load next script
        final nextChevron = find.byIcon(Icons.chevron_right);
        expect(nextChevron, findsOneWidget);
        await tester.tap(nextChevron);
        await tester.pumpAndSettle();

        // Click Previous Chevron to go back
        final prevChevron = find.byIcon(Icons.chevron_left);
        expect(prevChevron, findsOneWidget);
        await tester.tap(prevChevron);
        await tester.pumpAndSettle();

        expect(find.text('Script 0'), findsWidgets);
      });

      testWidgets(
        'initialObjectOffset deep-links to the object in Disassembly',
        (tester) async {
          tester.view.physicalSize = const Size(1920, 1080);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() => tester.view.resetPhysicalSize());

          final script0 = SciSegManager(volumeManager: vm)
              .instantiateScript(0, vm);
          final pq = script0.objects.values.firstWhere(
            (o) => o.nameString == 'PQ',
          );
          expect(pq.pos.offset, greaterThan(0));

          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                home: SciScriptBrowserScreen(
                  initialScriptNumber: 0,
                  initialObjectOffset: pq.pos.offset,
                  volumeManager: vm,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // _jumpToAddress switches to the Disassembly tab (index 1) only when
          // the address is found.
          final tabBar = tester.widget<TabBar>(find.byType(TabBar));
          expect(tabBar.controller!.index, 1);
          expect(find.textContaining('not found in script'), findsNothing);
        },
      );
    },
  );
}
