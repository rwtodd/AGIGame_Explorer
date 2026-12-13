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

  test('empty volume yields empty index', () async {
    final index = await buildSciCodeIndex(SciVolumeManager.empty());
    expect(index.scriptsParsed, 0);
    expect(index.scriptsFailed, 0);
    expect(index.classes, isEmpty);
    expect(index.selectorNames, isEmpty);
  });
}
