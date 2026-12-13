import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/sci/script/sci_code_index.dart';

import '../support/reference_games.dart';

void main() {
  group('SciCodeIndex Tests', skip: referenceGameSkip('police-quest-2'), () {
    test('builds PQ2 whole-game index', () async {
      if (skipIfPathMissing('reference_games/police-quest-2')) return;

      final vol = SciVolumeManager.fromDirectory(
        'reference_games/police-quest-2',
      );
      addTearDown(vol.close);

      var progressCalls = 0;
      var lastDone = 0;
      final index = await buildSciCodeIndex(
        vol,
        onProgress: (done, total) {
          progressCalls++;
          lastDone = done;
          expect(done, lessThanOrEqualTo(total));
        },
      );

      // Diagnostic stats (also asserted below where stable).
      // ignore: avoid_print
      print(
        'scriptsParsed=${index.scriptsParsed} '
        'scriptsFailed=${index.scriptsFailed} '
        'classes=${index.classes.length} '
        'objects=${index.objects.length} '
        'selectors=${index.selectorNames.length} '
        'implSelectors=${index.implementationsBySelector.length} '
        'refSelectors=${index.referencesBySelector.length} '
        'progressCalls=$progressCalls lastDone=$lastDone',
      );
      // ignore: avoid_print
      print(
        'allClasses=${index.classes.map((c) => '${c.name}(sp${c.species},scr${c.scriptNumber},super=${c.superClassName})').join(', ')}',
      );
      // ignore: avoid_print
      print(
        'script0Objects=${index.objects.where((o) => o.scriptNumber == 0).map((o) => o.name).join(', ')}',
      );
      // ignore: avoid_print
      print(
        'doitImpl=${index.implementationsBySelector['doit']?.length} '
        'initRefs=${index.referencesBySelector['init']?.length} '
        'initImpl=${index.implementationsBySelector['init']?.length}',
      );

      expect(index.scriptsParsed, greaterThan(50));
      expect(index.scriptsFailed, lessThanOrEqualTo(2));
      expect(progressCalls, index.scriptsParsed + index.scriptsFailed);

      final classNames = index.classes.map((c) => c.name).toSet();
      expect(classNames, contains('Game'));
      // PQ2 names its room class 'Rm' (script 994), not 'Room'.
      expect(classNames, contains('Rm'));
      expect(index.classesByName['Game'], isNotEmpty);

      final withKnownSuper = index.classes.where(
        (c) =>
            c.superClassName != null && classNames.contains(c.superClassName),
      );
      expect(
        withKnownSuper,
        isNotEmpty,
        reason:
            'at least one class has a resolved superclass present in classes',
      );

      expect(index.implementationsBySelector['doit'], isNotEmpty);
      expect(index.referencesBySelector['init'], isNotEmpty);

      // ---- Rooms / said phrases ----
      // ignore: avoid_print
      print(
        'rooms=${index.rooms.length} '
        'roomClasses=${index.rooms.map((r) => r.className).toSet().join(',')} '
        'firstRooms=${index.rooms.take(8).map((r) => '${r.name}(scr${r.scriptNumber},off${r.objectOffset},cls=${r.className},pic=${r.picture},style=${r.style},hor=${r.horizon},N=${r.north},E=${r.east},S=${r.south},W=${r.west})').join(', ')} '
        'withExits=${index.rooms.where((r) => [r.north, r.east, r.south, r.west].any((e) => e != null)).length} '
        'saidScripts=${index.saidPhrasesByScript.length} '
        'saidTotal=${index.saidPhrasesByScript.values.fold<int>(0, (a, l) => a + l.length)}',
      );

      expect(index.rooms.length, greaterThan(10));
      final room1 = index.rooms.where((r) => r.scriptNumber == 1).toList();
      expect(room1, isNotEmpty, reason: 'a room with scriptNumber 1 exists');
      expect(room1.first.picture, 1);

      final roomsWithExits = index.rooms.where(
        (r) => [r.north, r.east, r.south, r.west].any((e) => e != null),
      );
      // PQ2 deviation (investigated, not assumed): every Rm instance
      // carries north/east/south/west properties, but all are 0 in the
      // compiled objects (rm1 verified directly: picture/style are
      // set statically, exits are not; rm1::init assigns no exits).
      // PQ2 rooms transition manually in doit/changeState via
      // `gGame:newRoom(...)` guarded by edge/coordinate checks, so
      // the static-property derivation legitimately yields no exits
      // for this game. Games that set exits as instance properties
      // (SCI1-style) will populate these fields instead.
      expect(
        roomsWithExits.length,
        0,
        reason: 'PQ2 leaves Rm exit properties 0 (manual newRoom transitions)',
      );

      var hasReciprocal = false;
      for (final a in index.rooms) {
        for (final b in index.rooms) {
          if (a.scriptNumber == b.scriptNumber) continue;
          if (a.east == b.scriptNumber && b.west == a.scriptNumber) {
            hasReciprocal = true;
          }
          if (a.south == b.scriptNumber && b.north == a.scriptNumber) {
            hasReciprocal = true;
          }
        }
      }
      // No static exits in PQ2 (see above), so no reciprocal pair can
      // exist yet; kept as the derivation's correctness check.
      expect(
        hasReciprocal,
        roomsWithExits.isEmpty ? isFalse : isTrue,
        reason: 'reciprocal pair iff any static exits exist',
      );

      final totalPhrases = index.saidPhrasesByScript.values.fold<int>(
        0,
        (a, l) => a + l.length,
      );
      expect(totalPhrases, greaterThan(0));
      for (final entry in index.saidPhrasesByScript.entries) {
        expect(entry.value, isNotEmpty);
      }
      // Rooms sorted by script number.
      final roomScripts = index.rooms.map((r) => r.scriptNumber).toList();
      final sortedRoomScripts = [...roomScripts]..sort();
      expect(roomScripts, sortedRoomScripts);

      // ---- newRoom edges ----
      final roomScriptSet = index.rooms.map((r) => r.scriptNumber).toSet();
      final totalNewRoomEdges = index.rooms.fold<int>(
        0,
        (a, r) => a + r.newRoomTargets.length,
      );
      final newRoomRefs = index.referencesBySelector['newRoom'] ?? const [];
      final nonRoomNewRoomRefs = newRoomRefs
          .where((r) => !roomScriptSet.contains(r.scriptNumber))
          .length;
      // ignore: avoid_print
      print(
        'newRoomEdgesTotal=$totalNewRoomEdges '
        'roomsWithNewRoom=${index.rooms.where((r) => r.newRoomTargets.isNotEmpty).length} '
        'rm1Targets=${room1.first.newRoomTargets} '
        'newRoomRefs=${newRoomRefs.length} '
        'newRoomRefsFromNonRoomScripts=$nonRoomNewRoomRefs '
        'refsByScript=${newRoomRefs.map((r) => r.scriptNumber).toList()}',
      );
      expect(totalNewRoomEdges, greaterThan(40));
      expect(room1.first.newRoomTargets, isNotEmpty);
      for (final r in index.rooms) {
        expect(r.newRoomTargets, isNot(contains(r.scriptNumber)));
        for (final t in r.newRoomTargets) {
          expect(roomScriptSet, contains(t));
        }
        final sorted = [...r.newRoomTargets]..sort();
        expect(r.newRoomTargets, sorted);
      }
      // Reachability from script 1 within 3 hops over combined edges.
      final byScript = <int, SciIndexedRoom>{};
      for (final r in index.rooms) {
        byScript.putIfAbsent(r.scriptNumber, () => r);
      }
      List<int> combinedTargets(SciIndexedRoom room) => [
        if (room.north != null) room.north!,
        if (room.east != null) room.east!,
        if (room.south != null) room.south!,
        if (room.west != null) room.west!,
        ...room.newRoomTargets,
      ];
      final reached = <int>{1};
      var frontier = <int>{1};
      for (var hop = 0; hop < 3; hop++) {
        final next = <int>{};
        for (final s in frontier) {
          final room = byScript[s];
          if (room == null) continue;
          for (final t in combinedTargets(room)) {
            if (roomScriptSet.contains(t) && reached.add(t)) next.add(t);
          }
        }
        frontier = next;
      }
      // ignore: avoid_print
      print('reachableFrom1Within3Hops=${reached.length} $reached');
      expect(reached.length, greaterThanOrEqualTo(10));

      expect(index.objects.where((o) => o.scriptNumber == 0), isNotEmpty);
      expect(index.selectorNames, contains('init'));
      final sortedSelectorNames = [...index.selectorNames]..sort();
      expect(index.selectorNames, sortedSelectorNames);

      // Deterministic ordering spot-checks.
      final names = index.classes.map((c) => c.name).toList();
      final sortedNames = [...names]..sort();
      expect(names, sortedNames);
      for (final refs in index.referencesBySelector.values) {
        for (var i = 1; i < refs.length; i++) {
          final a = refs[i - 1];
          final b = refs[i];
          expect(
            a.scriptNumber < b.scriptNumber ||
                (a.scriptNumber == b.scriptNumber && a.address < b.address),
            isTrue,
            reason: 'references sorted by (script, address)',
          );
        }
      }
    }, timeout: const Timeout(Duration(minutes: 5)));
  });

  group('QFG2 newRoom edges', skip: referenceGameSkip('quest-for-glory-2'), () {
    test('builds QFG2 index with static and newRoom edges', () async {
      if (skipIfPathMissing('reference_games/quest-for-glory-2')) return;

      final vol = SciVolumeManager.fromDirectory(
        'reference_games/quest-for-glory-2',
      );
      addTearDown(vol.close);

      final index = await buildSciCodeIndex(vol);

      final roomsWithStaticExits = index.rooms
          .where(
            (r) => [r.north, r.east, r.south, r.west].any((e) => e != null),
          )
          .length;
      final totalNewRoomEdges = index.rooms.fold<int>(
        0,
        (a, r) => a + r.newRoomTargets.length,
      );
      // ignore: avoid_print
      print(
        'qfg2 rooms=${index.rooms.length} staticExitRooms=$roomsWithStaticExits '
        'newRoomEdges=$totalNewRoomEdges '
        'roomsWithNewRoom=${index.rooms.where((r) => r.newRoomTargets.isNotEmpty).length}',
      );

      expect(index.rooms.length, greaterThan(50));
      expect(roomsWithStaticExits, greaterThan(10));
      expect(totalNewRoomEdges, greaterThan(40));
    }, timeout: const Timeout(Duration(minutes: 5)));
  });

  test('empty volume yields empty index', () async {
    final index = await buildSciCodeIndex(SciVolumeManager.empty());
    expect(index.scriptsParsed, 0);
    expect(index.scriptsFailed, 0);
    expect(index.classes, isEmpty);
    expect(index.selectorNames, isEmpty);
  });
}
