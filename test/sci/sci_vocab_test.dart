import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/sci/parser/sci_vocab.dart';

void main() {
  group('SciVocab & VOCAB.000', () {
    test('loads VOCAB.000 from Police Quest 2 and resolves word groups', () {
      final pq2Dir = Directory('reference_games/police-quest-2');
      if (!pq2Dir.existsSync()) {
        markTestSkipped('PQ2 reference game missing');
        return;
      }

      final volMgr = SciVolumeManager.fromDirectory(pq2Dir.path);
      final vocabBytes = volMgr.getResource(SciResourceType.vocab, 0);
      final vocab = SciVocab();
      vocab.loadVocab000(vocabBytes);

      expect(vocab.isEmpty, isFalse);
      expect(vocab.wordCount, greaterThan(1000));
      expect(vocab.groupCount, greaterThan(500));

      // Test core words
      final lookWords = vocab.lookup('look');
      expect(lookWords, isNotNull);
      expect(lookWords, isNotEmpty);
      final lookGroup = lookWords!.first.group;

      // "examine" should share the group or be a synonym
      final examineWords = vocab.lookup('examine');
      expect(examineWords, isNotNull);
      expect(examineWords!.first.group, lookGroup);

      // Plural resolution
      final doorsWords = vocab.lookup('doors');
      expect(doorsWords, isNotNull);
      final doorWords = vocab.lookup('door');
      expect(doorWords, isNotNull);
      expect(doorsWords!.first.group, doorWords!.first.group);

      // Number lookup
      final numWords = vocab.lookup('42');
      expect(numWords, isNotNull);
      expect(numWords!.first.group, SciVocab.groupNumber);

      // Group text resolution
      final lookText = vocab.getWordGroupText(lookGroup);
      expect(lookText, anyOf('look', 'examine', 'see', 'gaze'));

      // Synonyms
      vocab.setSynonym(999, lookGroup);
      expect(vocab.resolveGroup(999), lookGroup);
    });
  });

  group('SciVocab & VOCAB.900 (SCI1 format)', () {
    // Entry tail encoding shared with VOCAB.000: class is split
    // across b0/high-nibble(b1), group across b2/low-nibble(b1).
    List<int> tail(int wordClass, int group) => [
          (wordClass >> 4) & 0xFF,
          ((wordClass & 0xF) << 4) | ((group >> 8) & 0xF),
          group & 0xFF,
        ];

    test('parses prefix-reused NUL-terminated entries after 510-byte header',
        () {
      final bytes = Uint8List.fromList([
        ...List.filled(255 * 2, 0),
        // "look" (prefix 0), class 0x080, group 42
        0, ...'look'.codeUnits, 0, ...tail(0x080, 42),
        // "lock" reuses prefix "lo", class 0x002, group 43
        2, ...'ck'.codeUnits, 0, ...tail(0x002, 43),
        // "examine" shares group 42 with "look"
        0, ...'examine'.codeUnits, 0, ...tail(0x080, 42),
      ]);
      final vocab = SciVocab()..loadVocab900(bytes);

      expect(vocab.wordCount, 3);
      expect(vocab.lookup('look')!.first.group, 42);
      expect(vocab.lookup('look')!.first.wordClass, 0x080);
      expect(vocab.lookup('lock')!.first.group, 43);
      expect(vocab.lookup('examine')!.first.group, 42);
      expect(vocab.getWordGroupText(42), 'look');
    });

    test('enumeration: groupIds, wordsInGroup, allWordTexts', () {
      final bytes = Uint8List.fromList([
        ...List.filled(255 * 2, 0),
        // "look" (prefix 0), class 0x080, group 42
        0, ...'look'.codeUnits, 0, ...tail(0x080, 42),
        // "lock" reuses prefix "lo", class 0x002, group 43
        2, ...'ck'.codeUnits, 0, ...tail(0x002, 43),
        // "examine" shares group 42 with "look"
        0, ...'examine'.codeUnits, 0, ...tail(0x080, 42),
      ]);
      final vocab = SciVocab()..loadVocab900(bytes);

      expect(vocab.groupIds, [42, 43]);
      // Shared-group synonyms are both listed, in load order.
      expect(vocab.wordsInGroup(42).map((w) => w.text), ['look', 'examine']);
      expect(vocab.wordsInGroup(43).map((w) => w.text), ['lock']);
      expect(vocab.wordsInGroup(43).single.wordClass, 0x002);
      // Unknown group -> empty.
      expect(vocab.wordsInGroup(999), isEmpty);

      // The returned list is a copy: mutating it must not leak back.
      expect(
        () => vocab.wordsInGroup(42).add(
              const SciVocabWord(text: 'x', wordClass: 0, group: 42),
            ),
        throwsUnsupportedError,
      );
      expect(vocab.wordsInGroup(42), hasLength(2));

      // Synonym resolution matches getWordGroupText.
      vocab.setSynonym(999, 42);
      expect(vocab.wordsInGroup(999).map((w) => w.text),
          ['look', 'examine']);

      expect(vocab.allWordTexts, ['examine', 'lock', 'look']);
    });

    test('loads VOCAB.900 from Quest for Glory 2 and resolves words', () {
      final qfg2Dir = Directory('reference_games/quest-for-glory-2');
      if (!qfg2Dir.existsSync()) {
        markTestSkipped('QFG2 reference game missing');
        return;
      }

      final volMgr = SciVolumeManager.fromDirectory(qfg2Dir.path);
      // QFG2 has no VOCAB.000; words are in VOCAB.900 (SCI1 format).
      expect(volMgr.resourceMap.contains(SciResourceType.vocab, 0), isFalse);
      final vocab = SciVocab()
        ..loadVocab900(volMgr.getResource(SciResourceType.vocab, 900));

      expect(vocab.wordCount, greaterThan(1000));
      expect(vocab.lookup('look'), isNotNull);
      expect(vocab.lookup('take'), isNotNull);
    });
  });
}
