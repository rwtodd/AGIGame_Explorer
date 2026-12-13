import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/sci/parser/sci_vocab.dart';
import 'package:flutter_agigame/ui/core/theme.dart';
import 'package:flutter_agigame/ui/providers/game_launcher_provider.dart';

/// Browses the SCI parser vocabulary, loaded exactly like
/// `SciGameEngine.initializeGame`: VOCAB.000 (SCI0 format) when
/// present, else VOCAB.900 (SCI1 format) when present and non-empty.
class SciVocabBrowserScreen extends ConsumerStatefulWidget {
  const SciVocabBrowserScreen({super.key});

  @override
  ConsumerState<SciVocabBrowserScreen> createState() =>
      _SciVocabBrowserScreenState();
}

class _SciVocabBrowserScreenState extends ConsumerState<SciVocabBrowserScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  SciVolumeManager? _loadedFor;
  SciVocab? _vocab;
  String? _sourceLabel; // 'VOCAB.000' or 'VOCAB.900'

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _ensureVocab(SciVolumeManager vol) {
    if (identical(_loadedFor, vol)) return;
    _loadedFor = vol;
    _vocab = null;
    _sourceLabel = null;

    final vocab0 = vol.resourceMap.findById(
      const SciResourceId(SciResourceType.vocab, 0),
    );
    if (vocab0 != null) {
      try {
        _vocab = SciVocab()
          ..loadVocab000(vol.getResource(SciResourceType.vocab, 0));
        _sourceLabel = 'VOCAB.000';
      } catch (_) {
        _vocab = null;
        _sourceLabel = null;
      }
      return;
    }

    final vocab900 = vol.resourceMap.findById(
      const SciResourceId(SciResourceType.vocab, 900),
    );
    if (vocab900 != null) {
      try {
        final vocab = SciVocab()
          ..loadVocab900(vol.getResource(SciResourceType.vocab, 900));
        if (!vocab.isEmpty) {
          _vocab = vocab;
          _sourceLabel = 'VOCAB.900';
        }
      } catch (_) {
        _vocab = null;
        _sourceLabel = null;
      }
    }
  }

  /// Readable label for a word class bitfield, e.g. `0x080 pronoun`.
  /// Names come from the [SciVocab] class constants; unknown bits
  /// leave just the hex.
  String _classLabel(int wordClass) {
    final hex = '0x${wordClass.toRadixString(16).padLeft(3, '0')}';
    if (wordClass == SciVocab.classAnyWord) return '$hex anyword';
    const names = {
      SciVocab.classPreposition: 'preposition',
      SciVocab.classArticle: 'article',
      SciVocab.classAdjective: 'adjective',
      SciVocab.classPronoun: 'pronoun',
      SciVocab.classNoun: 'noun',
      SciVocab.classIndicativeVerb: 'indicative verb',
      SciVocab.classAdverb: 'adverb',
      SciVocab.classImperativeVerb: 'imperative verb',
    };
    final present = [
      for (final entry in names.entries)
        if (wordClass & entry.key != 0) entry.value,
    ];
    return present.isEmpty ? hex : '$hex ${present.join(', ')}';
  }

  @override
  Widget build(BuildContext context) {
    final vol = ref.watch(launcherProvider).sciVolumeManager;
    if (vol != null) _ensureVocab(vol);
    final vocab = _vocab;

    return Scaffold(
      backgroundColor: AgiTheme.egaBlack,
      appBar: AppBar(
        backgroundColor: AgiTheme.egaDarkSurface,
        elevation: 0,
        titleSpacing: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: AgiTheme.egaCyan),
          onPressed: () => Navigator.of(context).pop(),
          tooltip: 'Back to Overview',
        ),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFF003344),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: AgiTheme.egaCyan),
              ),
              child: const Text(
                'SCI VOCAB BROWSER',
                style: TextStyle(
                  color: AgiTheme.egaCyan,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                  letterSpacing: 1.0,
                ),
              ),
            ),
            const SizedBox(width: 14),
            if (_sourceLabel != null && vocab != null)
              Text(
                '$_sourceLabel • ${vocab.wordCount} words • ${vocab.groupCount} groups',
                style: const TextStyle(fontSize: 12, color: AgiTheme.egaMuted),
              ),
          ],
        ),
      ),
      body: vol == null
          ? const Center(
              child: Text(
                'No SCI game loaded',
                style: TextStyle(color: AgiTheme.egaWhite, fontSize: 16),
              ),
            )
          : vocab == null
          ? const Center(
              child: Text(
                'No VOCAB.000 or VOCAB.900 resource in this game',
                style: TextStyle(color: AgiTheme.egaWhite, fontSize: 16),
              ),
            )
          : _buildBody(vocab),
    );
  }

  Widget _buildBody(SciVocab vocab) {
    final allGroups = vocab.groupIds;
    final filteredGroups = _searchQuery.isEmpty
        ? allGroups
        : allGroups.where((group) {
            if (group.toString() == _searchQuery) return true;
            if (vocab
                .getWordGroupText(group)
                .toLowerCase()
                .contains(_searchQuery)) {
              return true;
            }
            return vocab
                .wordsInGroup(group)
                .any((w) => w.text.toLowerCase().contains(_searchQuery));
          }).toList();

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: const BoxDecoration(
            color: AgiTheme.egaDarkSurface,
            border: Border(bottom: BorderSide(color: AgiTheme.egaBorder)),
          ),
          child: Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 38,
                  child: TextField(
                    controller: _searchController,
                    style: const TextStyle(
                      fontSize: 13,
                      color: AgiTheme.egaWhite,
                    ),
                    decoration: InputDecoration(
                      hintText: 'Search words or group ID (e.g. look, 42)...',
                      prefixIcon: const Icon(
                        Icons.search,
                        size: 16,
                        color: AgiTheme.egaMuted,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 0,
                      ),
                      suffixIcon: _searchController.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 14),
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _searchQuery = '');
                              },
                            )
                          : null,
                    ),
                    onChanged: (v) =>
                        setState(() => _searchQuery = v.trim().toLowerCase()),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: filteredGroups.isEmpty
              ? const Center(
                  child: Text(
                    'No words found.',
                    style: TextStyle(color: AgiTheme.egaMuted),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: filteredGroups.length,
                  separatorBuilder: (context, index) =>
                      const SizedBox(height: 8),
                  itemBuilder: (context, idx) {
                    final group = filteredGroups[idx];
                    final words = vocab.wordsInGroup(group);
                    return Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF161B22),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AgiTheme.egaBorder),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF21262D),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: AgiTheme.egaBorder),
                            ),
                            child: Text(
                              'group $group',
                              style: const TextStyle(
                                color: AgiTheme.egaCyan,
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  vocab.getWordGroupText(group),
                                  style: const TextStyle(
                                    color: AgiTheme.egaWhite,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: words.map((w) {
                                    final isMatch =
                                        _searchQuery.isNotEmpty &&
                                        w.text.toLowerCase().contains(
                                          _searchQuery,
                                        );
                                    return Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: isMatch
                                            ? const Color(0xFF004433)
                                            : const Color(0xFF21262D),
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                          color: isMatch
                                              ? AgiTheme.egaGreen
                                              : AgiTheme.egaBorder,
                                        ),
                                      ),
                                      child: Text(
                                        '${w.text} (${_classLabel(w.wordClass)})',
                                        style: TextStyle(
                                          color: isMatch
                                              ? AgiTheme.egaGreen
                                              : AgiTheme.egaWhite,
                                          fontWeight: isMatch
                                              ? FontWeight.bold
                                              : FontWeight.normal,
                                          fontSize: 13,
                                        ),
                                      ),
                                    );
                                  }).toList(),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
