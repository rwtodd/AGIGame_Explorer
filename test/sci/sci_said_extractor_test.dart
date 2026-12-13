import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/sci/engine/sci_seg_manager.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/sci/parser/sci_said_extractor.dart';
import 'package:flutter_agigame/sci/parser/sci_said_matcher.dart';
import 'package:flutter_agigame/sci/parser/sci_vocab.dart';
import 'package:flutter_agigame/sci/script/sci_script.dart';

import '../support/reference_games.dart';

// Word groups in the synthetic vocabulary below.
const _lookGroup = 10; // look, examine
const _doorGroup = 20;
const _keyGroup = 30;
const _gloveGroup = 40;
const _compartmentGroup = 50;
const _openGroup = 60;
const _unresolvedGroup = 999;

List<int> _word(int group) => [(group >> 8) & 0xFF, group & 0xFF];

/// Encodes a Said spec from word groups and [SciSaidOp] operators,
/// big-endian groups, terminated with TERM.
SciSaidSpec _spec(List<Object> parts) {
  final bytes = <int>[];
  for (final part in parts) {
    final value = part as int;
    // Operator bytes are 0xF0..0xFF single bytes; anything else is a
    // word group (including the 0xFFD..0xFFF magic groups).
    if (value >= SciSaidOp.comma && value <= 0xFF) {
      bytes.add(value);
    } else {
      bytes.addAll(_word(value));
    }
  }
  bytes.add(SciSaidOp.term);
  return SciSaidSpec.fromBytes(Uint8List.fromList(bytes));
}

/// Synthetic SCI1 VOCAB.900 (builder style mirrors sci_vocab_test.dart).
SciVocab _syntheticVocab() {
  List<int> tail(int wordClass, int group) => [
        (wordClass >> 4) & 0xFF,
        ((wordClass & 0xF) << 4) | ((group >> 8) & 0xF),
        group & 0xFF,
      ];

  List<int> entry(String word, int wordClass, int group) => [
        0,
        ...word.codeUnits,
        0,
        ...tail(wordClass, group),
      ];

  final bytes = Uint8List.fromList([
    ...List.filled(255 * 2, 0),
    ...entry('look', SciVocab.classImperativeVerb, _lookGroup),
    // "examine" shares the look group; canonical text stays "look".
    ...entry('examine', SciVocab.classImperativeVerb, _lookGroup),
    ...entry('door', SciVocab.classNoun, _doorGroup),
    ...entry('key', SciVocab.classNoun, _keyGroup),
    ...entry('glove', SciVocab.classNoun, _gloveGroup),
    ...entry('compartment', SciVocab.classNoun, _compartmentGroup),
    ...entry('open', SciVocab.classImperativeVerb, _openGroup),
  ]);
  return SciVocab()..loadVocab900(bytes);
}

void main() {
  late SciVocab vocab;

  setUp(() {
    vocab = _syntheticVocab();
  });

  group('flattenSciSaidSpec', () {
    test('simple verb/noun flattens to one canonical phrase', () {
      // look/door
      final spec = _spec([_lookGroup, SciSaidOp.slash, _doorGroup]);
      expect(flattenSciSaidSpec(spec, vocab), ['look door']);
    });

    test('OR alternatives expand as a Cartesian product, canonical first',
        () {
      // look,open / door,key
      final spec = _spec([
        _lookGroup, SciSaidOp.comma, _openGroup,
        SciSaidOp.slash,
        _doorGroup, SciSaidOp.comma, _keyGroup,
      ]);
      expect(flattenSciSaidSpec(spec, vocab), [
        'look door',
        'look key',
        'open door',
        'open key',
      ]);
    });

    test('expansion is capped at maxPhrases', () {
      final spec = _spec([
        _lookGroup, SciSaidOp.comma, _openGroup,
        SciSaidOp.slash,
        _doorGroup, SciSaidOp.comma, _keyGroup,
      ]);
      expect(flattenSciSaidSpec(spec, vocab, maxPhrases: 2), [
        'look door',
        'look key',
      ]);
      expect(flattenSciSaidSpec(spec, vocab, maxPhrases: 0), isEmpty);
    });

    test('same-group synonyms (look/examine) dedupe to the canonical word',
        () {
      // look,examine are both group 10 -> a single "look door".
      final spec = _spec([
        _lookGroup, SciSaidOp.comma, _lookGroup,
        SciSaidOp.slash,
        _doorGroup,
      ]);
      expect(flattenSciSaidSpec(spec, vocab), ['look door']);
    });

    test('qualifier word follows its slot word', () {
      // open/compartment<glove
      final spec = _spec([
        _openGroup,
        SciSaidOp.slash,
        _compartmentGroup, SciSaidOp.lt, _gloveGroup,
      ]);
      final phrases = flattenSciSaidSpec(spec, vocab);
      expect(phrases, ['open compartment glove']);
      expect(phrases.single.indexOf('glove'),
          greaterThan(phrases.single.indexOf('compartment')));
    });

    test('AND conjuncts all appear in the slot text', () {
      // look/glove&compartment
      final spec = _spec([
        _lookGroup,
        SciSaidOp.slash,
        _gloveGroup, SciSaidOp.amp, _compartmentGroup,
      ]);
      expect(flattenSciSaidSpec(spec, vocab), ['look glove compartment']);
    });

    test('placeholder-only slot is treated as empty', () {
      // look/*  (anyword)
      final anySpec = _spec([
        _lookGroup,
        SciSaidOp.slash,
        SciVocab.groupAnyWord,
      ]);
      expect(flattenSciSaidSpec(anySpec, vocab), ['look']);

      // look/word_999 (unresolved group)
      final unresolvedSpec = _spec([
        _lookGroup,
        SciSaidOp.slash,
        _unresolvedGroup,
      ]);
      expect(flattenSciSaidSpec(unresolvedSpec, vocab), ['look']);

      // look/!* (nothing)
      final noneSpec = _spec([
        _lookGroup,
        SciSaidOp.slash,
        SciVocab.groupNothing,
      ]);
      expect(flattenSciSaidSpec(noneSpec, vocab), ['look']);
    });

    test('placeholder alternative is skipped, real alternative kept', () {
      // look/*,door
      final spec = _spec([
        _lookGroup,
        SciSaidOp.slash,
        SciVocab.groupAnyWord, SciSaidOp.comma, _doorGroup,
      ]);
      expect(flattenSciSaidSpec(spec, vocab), ['look door']);
    });

    test('optional slot words are included ([open]/door)', () {
      final spec = _spec([
        SciSaidOp.bracketOpen, _openGroup, SciSaidOp.bracketClose,
        SciSaidOp.slash,
        _doorGroup,
      ]);
      expect(flattenSciSaidSpec(spec, vocab), ['open door']);
    });

    test('non-claiming spec still flattens', () {
      // look>/door
      final spec = _spec([
        _lookGroup, SciSaidOp.gt,
        SciSaidOp.slash,
        _doorGroup,
      ]);
      expect(spec.isNonClaiming, isTrue);
      expect(flattenSciSaidSpec(spec, vocab), ['look door']);
    });

    test('spec with no real words emits no phrases', () {
      // /* only
      final spec = _spec([SciSaidOp.slash, SciVocab.groupAnyWord]);
      expect(flattenSciSaidSpec(spec, vocab), isEmpty);

      final empty = SciSaidSpec.fromBytes(
        Uint8List.fromList([SciSaidOp.term]),
      );
      expect(flattenSciSaidSpec(empty, vocab), isEmpty);
    });
  });

  group('extractSciCandidatePhrases', () {
    test('dedupes across specs preserving first-seen order', () {
      final lookDoor = _spec([_lookGroup, SciSaidOp.slash, _doorGroup]);
      final openDoor = _spec([_openGroup, SciSaidOp.slash, _doorGroup]);
      expect(
        extractSciCandidatePhrases([lookDoor, lookDoor, openDoor], vocab),
        ['look door', 'open door'],
      );
    });
  });

  group('extractSciCandidatesFromScripts', () {
    test('gathers saidSpecs from each script and dedupes', () {
      final lookDoor = _spec([_lookGroup, SciSaidOp.slash, _doorGroup]);
      final openKey = _spec([
        _openGroup,
        SciSaidOp.slash,
        _keyGroup,
      ]);
      final scriptA = SciScript(
        scriptNumber: 0,
        segmentId: 1,
        bytes: Uint8List(0),
        saidSpecs: {0: lookDoor},
      );
      final scriptB = SciScript(
        scriptNumber: 1,
        segmentId: 2,
        bytes: Uint8List(0),
        saidSpecs: {0: lookDoor, 4: openKey},
      );
      expect(
        extractSciCandidatesFromScripts([scriptA, scriptB], vocab),
        ['look door', 'open key'],
      );
    });
  });

  group('real game smoke (PQ2)', () {
    test('extracts phrases from PQ2 scripts via SciSegManager', () {
      if (skipIfReferenceGameMissing('police-quest-2')) return;

      final volMgr =
          SciVolumeManager.fromDirectory('reference_games/police-quest-2');
      final realVocab = SciVocab()
        ..loadVocab000(volMgr.getResource(SciResourceType.vocab, 0));

      final segMan = SciSegManager();
      final scripts = <SciScript>[];
      for (final n in [0, 1, 2, 3, 4, 997]) {
        if (!volMgr.resourceMap.contains(SciResourceType.script, n)) {
          continue;
        }
        scripts.add(segMan.instantiateScript(n, volMgr));
      }
      expect(scripts, isNotEmpty);

      final phrases = extractSciCandidatesFromScripts(scripts, realVocab);
      expect(phrases, isNotEmpty);
      // PQ2's canonical word for the look/examine group is its shortest
      // member (e.g. "gaze"), so check for that group's canonical text
      // rather than the literal word "look".
      final lookGroup = realVocab.lookup('look')!.first.group;
      final lookCanonical = realVocab.getWordGroupText(lookGroup);
      expect(
        phrases.any((p) => p.split(' ').contains(lookCanonical)),
        isTrue,
        reason:
            'expected a "$lookCanonical ..." phrase in: ${phrases.take(20)}',
      );
    });
  });
}
