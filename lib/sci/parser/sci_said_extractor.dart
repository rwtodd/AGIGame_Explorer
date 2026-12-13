// Corpus extractor for embedding-based SCI command translation.
//
// Flattens compiled SCI `Said(...)` specs into plain candidate phrases
// (e.g. `look/door` -> "look door") for the semantic/AI matcher corpus,
// mirroring the conventions of the AGI analogue in
// `lib/engine/parser/agi_said_extractor.dart`: the canonical phrase
// (first alternative of every slot) comes first, expansions are capped,
// and placeholder word groups (`anyword`, `none`, `number`, unresolved
// `word_NNN`) are filtered out.

import 'package:flutter_agigame/sci/parser/sci_said_matcher.dart';
import 'package:flutter_agigame/sci/parser/sci_vocab.dart';
import 'package:flutter_agigame/sci/script/sci_script.dart';

/// Whether [text] (a `SciVocab.getWordGroupText` result) is a placeholder
/// rather than a real word: the anyword/none/number magic groups, or an
/// unresolved group rendered as `word_NNN`.
bool _isPlaceholder(String text) =>
    text == 'anyword' ||
    text == 'none' ||
    text == 'number' ||
    text.startsWith('word_');

/// Canonical text for [group], or null when it is a placeholder.
String? _canonicalWord(int group, SciVocab vocab) {
  final text = vocab.getWordGroupText(group);
  if (_isPlaceholder(text) || text.trim().isEmpty) return null;
  return text;
}

/// Flattens one Said [spec] into candidate phrases, canonical first.
///
/// Slots are taken from [SciSaidMatcher.parseSpecClauses] in verb, direct,
/// indirect order. Each slot's comma-separated alternatives become the
/// options of a Cartesian product across slots; each phrase joins the
/// chosen alternatives' canonical words with single spaces.
///
/// Choices where the clause model leaves room:
/// - Qualifiers (`<`, e.g. `compartment<glove`): the qualifier's canonical
///   word is appended directly after its slot word in every phrase built
///   from that alternative, so `open/compartment<glove` yields
///   "open compartment glove".
/// - AND (`&`) conjuncts within an alternative are not branched on: all
///   conjunct canonical words appear, in order, in the slot text.
/// - Optional (`[...]`) content is included, not expanded both ways: the
///   clause model flags the wrapping slot/words as optional but does not
///   distinguish them cleanly enough to branch without over-engineering,
///   so optional words simply appear in the phrases. Bracket and paren
///   grouping operators are otherwise ignored (words inside them are
///   collected in order); a non-claiming spec (`>`, `spec.isNonClaiming`)
///   is still flattened like any other, as it is a real input pattern.
/// - Alternatives whose canonical text is only placeholders are skipped;
///   when a whole slot has no real alternative it is treated as empty and
///   omitted from the phrase.
///
/// Output is deduplicated preserving order, capped at [maxPhrases], and
/// never contains empty phrases.
List<String> flattenSciSaidSpec(
  SciSaidSpec spec,
  SciVocab vocab, {
  int maxPhrases = 8,
}) {
  if (maxPhrases <= 0) return const [];

  final clauses = SciSaidMatcher.parseSpecClauses(spec.tokens);

  // Per-slot alternative texts. An omitted/empty slot contributes a single
  // empty option so the product simply passes through it.
  final slotOptions = <List<String>>[
    for (final clause in clauses) _slotAlternatives(clause, vocab),
  ];

  final results = <String>[];
  final seen = <String>{};
  var combinations = <String>[''];

  for (final options in slotOptions) {
    final next = <String>[];
    for (final prefix in combinations) {
      for (final option in options) {
        final phrase = option.isEmpty
            ? prefix
            : (prefix.isEmpty ? option : '$prefix $option');
        next.add(phrase);
        if (next.length >= maxPhrases) break;
      }
      if (next.length >= maxPhrases) break;
    }
    combinations = next;
  }

  for (final phrase in combinations) {
    final normalized = phrase.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (normalized.isEmpty) continue;
    if (seen.add(normalized)) results.add(normalized);
    if (results.length >= maxPhrases) break;
  }
  return results;
}

/// Candidate phrases for every spec in [specs], deduplicated preserving
/// first-seen order. Each spec contributes at most [maxPhrasesPerSpec].
List<String> extractSciCandidatePhrases(
  Iterable<SciSaidSpec> specs,
  SciVocab vocab, {
  int maxPhrasesPerSpec = 8,
}) {
  final results = <String>[];
  final seen = <String>{};
  for (final spec in specs) {
    for (final phrase in flattenSciSaidSpec(
      spec,
      vocab,
      maxPhrases: maxPhrasesPerSpec,
    )) {
      if (seen.add(phrase)) results.add(phrase);
    }
  }
  return results;
}

/// Candidate phrases from the `saidSpecs` of every script in [scripts],
/// deduplicated preserving first-seen order.
List<String> extractSciCandidatesFromScripts(
  Iterable<SciScript> scripts,
  SciVocab vocab, {
  int maxPhrasesPerSpec = 8,
}) {
  return extractSciCandidatePhrases(
    scripts.expand((script) => script.saidSpecs.values),
    vocab,
    maxPhrasesPerSpec: maxPhrasesPerSpec,
  );
}

/// Alternative texts for one slot [clause]: the comma-separated (OR)
/// alternatives at grouping depth 0, each flattened via
/// [_alternativeText]. Placeholder-only alternatives are dropped; a slot
/// with no surviving alternative yields `['']` (treated as empty).
List<String> _slotAlternatives(SciSaidClause clause, SciVocab vocab) {
  if (!clause.isPresent || clause.tokens.isEmpty) return const [''];

  final alternatives = <String>[];
  final seen = <String>{};
  for (final altTokens in _splitAlternatives(clause.tokens)) {
    final text = _alternativeText(altTokens, vocab);
    if (text.isNotEmpty && seen.add(text)) alternatives.add(text);
  }
  return alternatives.isEmpty ? const [''] : alternatives;
}

/// Splits [tokens] on top-level commas (`,`), mirroring the matcher's
/// alternative split: commas inside parens/brackets do not split.
List<List<SciSaidToken>> _splitAlternatives(List<SciSaidToken> tokens) {
  final list = <List<SciSaidToken>>[];
  var current = <SciSaidToken>[];
  var parenDepth = 0;
  var bracketDepth = 0;

  for (final t in tokens) {
    if (t.operator == SciSaidOp.parenOpen) parenDepth++;
    if (t.operator == SciSaidOp.parenClose) parenDepth--;
    if (t.operator == SciSaidOp.bracketOpen) bracketDepth++;
    if (t.operator == SciSaidOp.bracketClose) bracketDepth--;

    if (t.operator == SciSaidOp.comma && parenDepth == 0 && bracketDepth == 0) {
      list.add(current);
      current = <SciSaidToken>[];
    } else {
      current.add(t);
    }
  }
  list.add(current);
  return list;
}

/// Canonical slot text for one OR [alternative]: walks its AND (`&`)
/// conjuncts in order, appending each word's canonical text and, for a
/// qualifier (`<word`), the qualifier word right after its head word.
/// Placeholder words (and placeholder qualifiers) contribute nothing, so
/// an alternative of only placeholders returns ''.
String _alternativeText(List<SciSaidToken> alternative, SciVocab vocab) {
  final words = <String>[];

  // Split on top-level '&' conjuncts, keeping each conjunct's word order.
  final parts = <List<SciSaidToken>>[];
  var currentPart = <SciSaidToken>[];
  var parenDepth = 0;
  for (final t in alternative) {
    if (t.operator == SciSaidOp.parenOpen) parenDepth++;
    if (t.operator == SciSaidOp.parenClose) parenDepth--;
    if (t.operator == SciSaidOp.amp && parenDepth == 0) {
      parts.add(currentPart);
      currentPart = <SciSaidToken>[];
    } else {
      currentPart.add(t);
    }
  }
  parts.add(currentPart);

  for (final part in parts) {
    for (var i = 0; i < part.length; i++) {
      final t = part[i];
      // A '<' is consumed together with its head word below; a stray '<'
      // (qualifier with no head word) leaves the following word to be
      // collected as a plain word on the next iteration.
      if (t.operator == SciSaidOp.lt) continue;
      if (!t.isWord) continue; // grouping/bracket/hash operators: ignore

      final word = _canonicalWord(t.wordGroup!, vocab);
      if (word == null) continue;
      words.add(word);

      // Append any `<qualifier` attached to this word, and skip past the
      // qualifier word token so it is not emitted a second time.
      if (i + 1 < part.length && part[i + 1].operator == SciSaidOp.lt) {
        for (var j = i + 2; j < part.length; j++) {
          if (part[j].isWord) {
            final qualifier = _canonicalWord(part[j].wordGroup!, vocab);
            if (qualifier != null) words.add(qualifier);
            i = j;
            break;
          }
          if (part[j].operator == SciSaidOp.lt) break;
        }
      }
    }
  }
  return words.join(' ');
}
