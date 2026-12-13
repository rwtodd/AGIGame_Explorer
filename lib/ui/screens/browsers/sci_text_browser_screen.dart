import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_agigame/sci/engine/sci_text.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/ui/core/theme.dart';
import 'package:flutter_agigame/ui/providers/game_launcher_provider.dart';

/// Browses SCI text resources: the NUL-separated message strings
/// the kernel reads via `SciKernel._lookupText` (now decoded by the
/// shared [decodeSciTextStrings] helper in sci_text.dart).
class SciTextBrowserScreen extends ConsumerStatefulWidget {
  final int? initialTextNumber;

  const SciTextBrowserScreen({super.key, this.initialTextNumber});

  @override
  ConsumerState<SciTextBrowserScreen> createState() =>
      _SciTextBrowserScreenState();
}

class _SciTextBrowserScreenState extends ConsumerState<SciTextBrowserScreen> {
  int _selectedTextNumber = 0;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  final Map<int, List<String>> _decodeCache = {};

  @override
  void initState() {
    super.initState();
    final vol = ref.read(launcherProvider).sciVolumeManager;
    if (vol != null) {
      final texts = _textNumbers(vol);
      if (widget.initialTextNumber != null &&
          texts.contains(widget.initialTextNumber)) {
        _selectedTextNumber = widget.initialTextNumber!;
      } else if (texts.isNotEmpty) {
        _selectedTextNumber = texts.first;
      }
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<int> _textNumbers(SciVolumeManager vol) =>
      vol.resourceMap
          .entriesForType(SciResourceType.text)
          .map((e) => e.id.number)
          .toList()
        ..sort();

  List<String> _stringsFor(SciVolumeManager vol, int number) {
    final cached = _decodeCache[number];
    if (cached != null) return cached;
    List<String> strings;
    try {
      strings = decodeSciTextStrings(
        vol.getResource(SciResourceType.text, number),
      );
    } catch (_) {
      strings = const [];
    }
    _decodeCache[number] = strings;
    return strings;
  }

  void _selectText(int number) => setState(() => _selectedTextNumber = number);

  @override
  Widget build(BuildContext context) {
    final vol = ref.watch(launcherProvider).sciVolumeManager;
    return Scaffold(
      backgroundColor: AgiTheme.egaBlack,
      appBar: vol == null
          ? _buildAppBar(const [])
          : _buildAppBar(_textNumbers(vol)),
      body: vol == null
          ? const Center(
              child: Text(
                'No SCI game loaded',
                style: TextStyle(color: AgiTheme.egaWhite, fontSize: 16),
              ),
            )
          : _buildBody(vol),
    );
  }

  PreferredSizeWidget _buildAppBar(List<int> texts) {
    final currentIndex = texts.indexOf(_selectedTextNumber);
    final hasPrev = currentIndex > 0;
    final hasNext = currentIndex >= 0 && currentIndex < texts.length - 1;
    final vol = ref.read(launcherProvider).sciVolumeManager;
    final stringCount = vol != null && texts.isNotEmpty
        ? _stringsFor(vol, _selectedTextNumber).length
        : 0;
    return AppBar(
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
              'SCI TEXT BROWSER',
              style: TextStyle(
                color: AgiTheme.egaCyan,
                fontWeight: FontWeight.bold,
                fontSize: 12,
                letterSpacing: 1.0,
              ),
            ),
          ),
          const SizedBox(width: 14),
          IconButton(
            icon: const Icon(Icons.chevron_left),
            color: hasPrev ? AgiTheme.egaCyan : AgiTheme.egaMuted,
            onPressed: hasPrev
                ? () => _selectText(texts[currentIndex - 1])
                : null,
            tooltip: 'Previous Text',
          ),
          DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              value: texts.contains(_selectedTextNumber)
                  ? _selectedTextNumber
                  : null,
              dropdownColor: AgiTheme.egaCardSurface,
              style: const TextStyle(
                color: AgiTheme.egaWhite,
                fontWeight: FontWeight.bold,
                fontSize: 14,
              ),
              items: texts.map((textNum) {
                return DropdownMenuItem<int>(
                  value: textNum,
                  child: Text('TEXT $textNum'),
                );
              }).toList(),
              onChanged: (val) {
                if (val != null) _selectText(val);
              },
            ),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            color: hasNext ? AgiTheme.egaCyan : AgiTheme.egaMuted,
            onPressed: hasNext
                ? () => _selectText(texts[currentIndex + 1])
                : null,
            tooltip: 'Next Text',
          ),
          if (texts.isNotEmpty) ...[
            const SizedBox(width: 12),
            Text(
              '$stringCount strings',
              style: const TextStyle(fontSize: 11, color: AgiTheme.egaMuted),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBody(SciVolumeManager vol) {
    final texts = _textNumbers(vol);
    if (texts.isEmpty) {
      return const Center(
        child: Text(
          'No SCI text resources in this game',
          style: TextStyle(color: AgiTheme.egaWhite, fontSize: 16),
        ),
      );
    }
    final strings = _stringsFor(vol, _selectedTextNumber);
    final filtered = <int>[
      for (var i = 0; i < strings.length; i++)
        if (_searchQuery.isEmpty ||
            i.toString() == _searchQuery ||
            strings[i].toLowerCase().contains(_searchQuery))
          i,
    ];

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
                      fontFamily: 'Courier',
                    ),
                    decoration: InputDecoration(
                      hintText: 'Search strings or index (e.g. hello, 2)...',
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
              const SizedBox(width: 14),
              Text(
                '${strings.length} strings',
                style: const TextStyle(fontSize: 12, color: AgiTheme.egaMuted),
              ),
            ],
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? const Center(
                  child: Text(
                    'No strings found.',
                    style: TextStyle(color: AgiTheme.egaMuted),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: filtered.length,
                  separatorBuilder: (context, index) =>
                      const SizedBox(height: 8),
                  itemBuilder: (context, idx) {
                    final i = filtered[idx];
                    final text = strings[i];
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
                          SizedBox(
                            width: 56,
                            child: Text(
                              '$i',
                              style: const TextStyle(
                                color: AgiTheme.egaCyan,
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                                fontFamily: 'Courier',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              text.isEmpty ? '(empty)' : text,
                              style: TextStyle(
                                color: text.isEmpty
                                    ? AgiTheme.egaMuted
                                    : AgiTheme.egaWhite,
                                fontSize: 13,
                                fontFamily: 'Courier',
                                fontStyle: text.isEmpty
                                    ? FontStyle.italic
                                    : FontStyle.normal,
                              ),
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
