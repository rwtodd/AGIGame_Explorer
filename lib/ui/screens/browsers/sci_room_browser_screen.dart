// SCI room explorer: world-map graph of room exits plus a detail
// panel, all derived from a freshly built SciCodeIndex (nothing
// persisted).

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_agigame/sci/engine/sci_text.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/sci/script/sci_code_index.dart';
import 'package:flutter_agigame/ui/core/theme.dart';
import 'package:flutter_agigame/ui/providers/game_launcher_provider.dart';
import 'package:flutter_agigame/ui/screens/browsers/pic_browser_screen.dart';
import 'package:flutter_agigame/ui/screens/browsers/sci_script_browser_screen.dart';

/// World-map node cell size (logical pixels).
const double sciRoomCellWidth = 150;
const double sciRoomCellHeight = 54;
const double sciRoomGapX = 24;
const double sciRoomGapY = 24;

/// First indexed room per script number, in input order.
List<SciIndexedRoom> _uniqueRoomsByScript(List<SciIndexedRoom> rooms) {
  final seen = <int>{};
  return [
    for (final r in rooms)
      if (seen.add(r.scriptNumber)) r,
  ];
}

/// Computes grid positions (script number -> (x, y)) for [rooms].
///
/// BFS from the lowest room script number following exits
/// (east +1,0; west -1,0; south 0,+1; north 0,-1); on collision the
/// target nudges +x until free. Static exits are traversed first for
/// each room (compass placement for that specific edge), then
/// `newRoom` targets, each placed at the next free cell scanning
/// east then south from the source room's cell. Rooms unreachable
/// via either edge kind are appended left-to-right in rows below
/// the placed bounds.
/// Deterministic for a given input order.
Map<int, (int, int)> computeSciRoomLayout(List<SciIndexedRoom> rooms) {
  final unique = _uniqueRoomsByScript(rooms);
  if (unique.isEmpty) return const {};
  final byScript = {for (final r in unique) r.scriptNumber: r};

  final positions = <int, (int, int)>{};
  final occupied = <(int, int)>{};

  (int, int) place(int script, (int, int) desired) {
    var (x, y) = desired;
    while (occupied.contains((x, y))) {
      x++;
    }
    positions[script] = (x, y);
    occupied.add((x, y));
    return (x, y);
  }

  final start = unique.first.scriptNumber;
  place(start, (0, 0));
  final queue = [start];
  while (queue.isNotEmpty) {
    final script = queue.removeAt(0);
    final room = byScript[script]!;
    final (x, y) = positions[script]!;
    final exits = <(int?, int, int)>[
      (room.east, 1, 0),
      (room.west, -1, 0),
      (room.south, 0, 1),
      (room.north, 0, -1),
    ];
    for (final (target, dx, dy) in exits) {
      if (target == null || !byScript.containsKey(target)) continue;
      if (positions.containsKey(target)) continue;
      place(target, (x + dx, y + dy));
      queue.add(target);
    }
    for (final target in room.newRoomTargets) {
      if (!byScript.containsKey(target)) continue;
      if (positions.containsKey(target)) continue;
      var d = 1;
      while (true) {
        if (!occupied.contains((x + d, y))) {
          positions[target] = (x + d, y);
          occupied.add((x + d, y));
          break;
        }
        if (!occupied.contains((x, y + d))) {
          positions[target] = (x, y + d);
          occupied.add((x, y + d));
          break;
        }
        d++;
      }
      queue.add(target);
    }
  }

  final unreachable =
      unique.where((r) => !positions.containsKey(r.scriptNumber)).toList()
        ..sort((a, b) => a.scriptNumber.compareTo(b.scriptNumber));
  if (unreachable.isNotEmpty) {
    var minX = positions.values.first.$1;
    var maxX = minX;
    var maxY = positions.values.first.$2;
    for (final p in positions.values) {
      minX = math.min(minX, p.$1);
      maxX = math.max(maxX, p.$1);
      maxY = math.max(maxY, p.$2);
    }
    var x = minX;
    var y = maxY + 1;
    for (final room in unreachable) {
      place(room.scriptNumber, (x, y));
      x++;
      if (x > maxX) {
        x = minX;
        y++;
      }
    }
  }
  return positions;
}

/// Node rects (map-space logical pixels) for [positions].
Map<int, Rect> sciRoomNodeRects(Map<int, (int, int)> positions) {
  if (positions.isEmpty) return const {};
  var minX = positions.values.first.$1;
  var minY = positions.values.first.$2;
  for (final p in positions.values) {
    minX = math.min(minX, p.$1);
    minY = math.min(minY, p.$2);
  }
  return {
    for (final entry in positions.entries)
      entry.key: Rect.fromLTWH(
        (entry.value.$1 - minX) * (sciRoomCellWidth + sciRoomGapX),
        (entry.value.$2 - minY) * (sciRoomCellHeight + sciRoomGapY),
        sciRoomCellWidth,
        sciRoomCellHeight,
      ),
  };
}

/// Pixel size of the map canvas for [positions].
Size sciRoomMapSize(Map<int, (int, int)> positions) {
  if (positions.isEmpty) return Size.zero;
  var minX = positions.values.first.$1;
  var maxX = minX;
  var minY = positions.values.first.$2;
  var maxY = minY;
  for (final p in positions.values) {
    minX = math.min(minX, p.$1);
    maxX = math.max(maxX, p.$1);
    minY = math.min(minY, p.$2);
    maxY = math.max(maxY, p.$2);
  }
  return Size(
    (maxX - minX + 1) * sciRoomCellWidth + (maxX - minX) * sciRoomGapX,
    (maxY - minY + 1) * sciRoomCellHeight + (maxY - minY) * sciRoomGapY,
  );
}

/// Paints exit edges and room nodes in map space.
class _RoomMapPainter extends CustomPainter {
  final List<SciIndexedRoom> rooms;
  final Map<int, (int, int)> positions;
  final int? selectedScriptNumber;

  _RoomMapPainter({
    required this.rooms,
    required this.positions,
    required this.selectedScriptNumber,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final unique = _uniqueRoomsByScript(rooms);
    final byScript = {for (final r in unique) r.scriptNumber: r};
    final rects = sciRoomNodeRects(positions);
    Offset centerOf(int script) => rects[script]!.center;

    // Directed exits, and the set of directed pairs for reciprocity.
    final directed = <(int, int)>[];
    final directedSet = <(int, int)>{};
    for (final room in unique) {
      for (final target in [room.north, room.east, room.south, room.west]) {
        if (target == null || target == room.scriptNumber) continue;
        if (!byScript.containsKey(target)) continue;
        if (directedSet.add((room.scriptNumber, target))) {
          directed.add((room.scriptNumber, target));
        }
      }
    }

    final edgePaint = Paint()
      ..color = AgiTheme.egaMuted.withValues(alpha: 0.7)
      ..strokeWidth = 1.5;
    final drawn = <(int, int)>{};
    for (final (from, to) in directed) {
      final key = from < to ? (from, to) : (to, from);
      if (!drawn.add(key)) continue;
      final a = centerOf(from);
      final b = centerOf(to);
      canvas.drawLine(a, b, edgePaint);
      // One-way exit: arrowhead at the destination end.
      if (!directedSet.contains((to, from))) {
        final dir = (b - a);
        final len = dir.distance;
        if (len > 0) {
          final unit = dir / len;
          const head = 8.0;
          const spread = 0.45;
          // Tip sits just outside the destination node's edge.
          final tip = b - unit * (sciRoomCellWidth / 2 + 2);
          final perp = Offset(-unit.dy, unit.dx);
          canvas.drawLine(
            tip,
            tip - unit * head + perp * head * spread,
            edgePaint,
          );
          canvas.drawLine(
            tip,
            tip - unit * head - perp * head * spread,
            edgePaint,
          );
        }
      }
    }

    // newRoom-only edges, dimmer than declared static exits.
    final newRoomDirectedSet = <(int, int)>{};
    for (final room in unique) {
      for (final target in room.newRoomTargets) {
        if (target == room.scriptNumber) continue;
        if (!byScript.containsKey(target)) continue;
        newRoomDirectedSet.add((room.scriptNumber, target));
      }
    }
    final dimEdgePaint = Paint()
      ..color = AgiTheme.egaMuted.withValues(alpha: 0.35)
      ..strokeWidth = 1.5;
    final drawnDim = <(int, int)>{};
    for (final (from, to) in newRoomDirectedSet) {
      if (directedSet.contains((from, to)) ||
          directedSet.contains((to, from))) {
        continue;
      }
      final key = from < to ? (from, to) : (to, from);
      if (!drawnDim.add(key)) continue;
      final a = centerOf(from);
      final b = centerOf(to);
      canvas.drawLine(a, b, dimEdgePaint);
      if (!newRoomDirectedSet.contains((to, from))) {
        final dir = (b - a);
        final len = dir.distance;
        if (len > 0) {
          final unit = dir / len;
          const head = 8.0;
          const spread = 0.45;
          final tip = b - unit * (sciRoomCellWidth / 2 + 2);
          final perp = Offset(-unit.dy, unit.dx);
          canvas.drawLine(
            tip,
            tip - unit * head + perp * head * spread,
            dimEdgePaint,
          );
          canvas.drawLine(
            tip,
            tip - unit * head - perp * head * spread,
            dimEdgePaint,
          );
        }
      }
    }

    for (final room in unique) {
      final rect = rects[room.scriptNumber];
      if (rect == null) continue;
      final selected = room.scriptNumber == selectedScriptNumber;
      final nodePaint = Paint()
        ..color = selected ? const Color(0xFF003344) : AgiTheme.egaCardSurface;
      final borderPaint = Paint()
        ..color = selected ? AgiTheme.egaCyan : AgiTheme.egaBorder
        ..style = PaintingStyle.stroke
        ..strokeWidth = selected ? 2.5 : 1.5;
      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(8));
      canvas.drawRRect(rrect, nodePaint);
      canvas.drawRRect(rrect, borderPaint);

      _drawText(
        canvas,
        room.name,
        rect.topLeft + const Offset(8, 8),
        rect.width - 16,
        selected ? AgiTheme.egaCyan : AgiTheme.egaWhite,
        bold: true,
      );
      _drawText(
        canvas,
        room.picture != null
            ? 'scr ${room.scriptNumber} • pic ${room.picture}'
            : 'scr ${room.scriptNumber}',
        rect.topLeft + const Offset(8, 30),
        rect.width - 16,
        AgiTheme.egaMuted,
      );
    }
  }

  void _drawText(
    Canvas canvas,
    String text,
    Offset origin,
    double maxWidth,
    Color color, {
    bool bold = false,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: bold ? FontWeight.bold : FontWeight.normal,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth);
    painter.paint(canvas, origin);
  }

  @override
  bool shouldRepaint(_RoomMapPainter old) =>
      !identical(old.rooms, rooms) ||
      old.positions != positions ||
      old.selectedScriptNumber != selectedScriptNumber;
}

/// Room-centric SCI browser: world map + room detail panel.
class SciRoomBrowserScreen extends ConsumerStatefulWidget {
  const SciRoomBrowserScreen({super.key});

  @override
  ConsumerState<SciRoomBrowserScreen> createState() =>
      _SciRoomBrowserScreenState();
}

class _SciRoomBrowserScreenState extends ConsumerState<SciRoomBrowserScreen> {
  SciCodeIndex? _index;
  SciVolumeManager? _indexVolume;
  bool _indexLoading = false;
  String? _indexError;
  int _indexDone = 0;
  int _indexTotal = 0;
  int _selectedRoomIndex = 0;

  SciVolumeManager? get _activeVolumeManager =>
      ref.read(launcherProvider).sciVolumeManager;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _ensureIndex();
    });
  }

  void _ensureIndex() {
    final vm = _activeVolumeManager;
    if (vm == null) return;
    if (_indexLoading && identical(_indexVolume, vm)) return;
    if (_index != null && identical(_indexVolume, vm)) return;

    setState(() {
      _indexLoading = true;
      _indexError = null;
      _index = null;
      _indexVolume = vm;
      _selectedRoomIndex = 0;
      _indexDone = 0;
      _indexTotal = vm.resourceMap
          .entriesForType(SciResourceType.script)
          .length;
    });

    buildSciCodeIndex(
          vm,
          onProgress: (done, total) {
            if (!mounted || !identical(_activeVolumeManager, vm)) return;
            setState(() {
              _indexDone = done;
              _indexTotal = total;
            });
          },
        )
        .then((index) {
          if (!mounted || !identical(_activeVolumeManager, vm)) return;
          setState(() {
            _index = index;
            _indexLoading = false;
            _selectedRoomIndex = 0;
          });
        })
        .catchError((Object e) {
          if (!mounted || !identical(_activeVolumeManager, vm)) return;
          setState(() {
            _indexError = '$e';
            _indexLoading = false;
          });
        });
  }

  void _selectRoomIndex(int index) {
    setState(() => _selectedRoomIndex = index);
  }

  void _selectRoomByScript(int scriptNumber) {
    final rooms = _index?.rooms ?? const [];
    final i = rooms.indexWhere((r) => r.scriptNumber == scriptNumber);
    if (i >= 0) _selectRoomIndex(i);
  }

  SciIndexedRoom? get _selectedRoom {
    final rooms = _index?.rooms ?? const [];
    if (rooms.isEmpty) return null;
    final i = _selectedRoomIndex.clamp(0, rooms.length - 1);
    return rooms[i];
  }

  @override
  Widget build(BuildContext context) {
    final vol = ref.watch(launcherProvider).sciVolumeManager;
    // Volume changed under us: rebuild the index for the new volume.
    if (vol != null &&
        _indexVolume != null &&
        !identical(vol, _indexVolume) &&
        !_indexLoading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureIndex();
      });
    }
    return Scaffold(
      backgroundColor: AgiTheme.egaBlack,
      appBar: _buildAppBar(),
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

  PreferredSizeWidget _buildAppBar() {
    return AppBar(
      backgroundColor: AgiTheme.egaDarkSurface,
      elevation: 0,
      titleSpacing: 0,
      leading: IconButton(
        icon: const Icon(Icons.arrow_back, color: AgiTheme.egaCyan),
        onPressed: () => Navigator.of(context).pop(),
        tooltip: 'Back to Overview',
      ),
      title: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: const Color(0xFF003344),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: AgiTheme.egaCyan),
        ),
        child: const Text(
          'SCI ROOM EXPLORER',
          style: TextStyle(
            color: AgiTheme.egaCyan,
            fontWeight: FontWeight.bold,
            fontSize: 12,
            letterSpacing: 1.0,
          ),
        ),
      ),
    );
  }

  Widget _buildBody(SciVolumeManager vol) {
    if (_indexError != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Indexing failed: $_indexError',
              style: const TextStyle(color: AgiTheme.egaRed, fontSize: 14),
            ),
            const SizedBox(height: 12),
            ElevatedButton(
              onPressed: () {
                _indexVolume = null;
                _ensureIndex();
              },
              child: const Text('Retry'),
            ),
          ],
        ),
      );
    }
    final index = _index;
    if (index == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(color: AgiTheme.egaCyan),
            const SizedBox(height: 16),
            Text(
              'Indexing scripts… $_indexDone/$_indexTotal',
              style: const TextStyle(color: AgiTheme.egaWhite, fontSize: 14),
            ),
          ],
        ),
      );
    }
    if (index.rooms.isEmpty) {
      return const Center(
        child: Text(
          'No rooms found in this game',
          style: TextStyle(color: AgiTheme.egaWhite, fontSize: 16),
        ),
      );
    }
    final positions = computeSciRoomLayout(index.rooms);
    final selected = _selectedRoom!;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: _buildMap(index, positions)),
        Container(
          width: 360,
          decoration: const BoxDecoration(
            border: Border(left: BorderSide(color: AgiTheme.egaBorder)),
            color: AgiTheme.egaDarkSurface,
          ),
          child: _buildDetail(vol, index, selected),
        ),
      ],
    );
  }

  Widget _buildMap(SciCodeIndex index, Map<int, (int, int)> positions) {
    final size = sciRoomMapSize(positions);
    final rects = sciRoomNodeRects(positions);
    final selected = _selectedRoom;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: InteractiveViewer(
            minScale: 0.2,
            maxScale: 3,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (details) {
                final p = details.localPosition;
                for (final entry in rects.entries) {
                  if (entry.value.contains(p)) {
                    _selectRoomByScript(entry.key);
                    break;
                  }
                }
              },
              child: SizedBox(
                width: size.width,
                height: size.height,
                child: CustomPaint(
                  key: const ValueKey('sciRoomMap'),
                  painter: _RoomMapPainter(
                    rooms: index.rooms,
                    positions: positions,
                    selectedScriptNumber: selected?.scriptNumber,
                  ),
                ),
              ),
            ),
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Text(
            'bright = declared exits • dim = newRoom sends',
            style: TextStyle(color: AgiTheme.egaMuted, fontSize: 12),
          ),
        ),
      ],
    );
  }

  Widget _sectionTitle(String text) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 8),
    child: Text(
      text,
      style: const TextStyle(
        color: AgiTheme.egaAmber,
        fontSize: 12,
        fontWeight: FontWeight.bold,
        letterSpacing: 1.0,
      ),
    ),
  );

  Widget _infoRow(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 90,
          child: Text(
            label,
            style: const TextStyle(color: AgiTheme.egaMuted, fontSize: 13),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(color: AgiTheme.egaWhite, fontSize: 13),
          ),
        ),
      ],
    ),
  );

  void _openScript(SciVolumeManager vol, int script, int offset) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SciScriptBrowserScreen(
          initialScriptNumber: script,
          initialObjectOffset: offset,
          volumeManager: vol,
        ),
      ),
    );
  }

  Widget _buildDetail(
    SciVolumeManager vol,
    SciCodeIndex index,
    SciIndexedRoom room,
  ) {
    final rooms = index.rooms;
    final byScript = <int, SciIndexedRoom>{};
    for (final r in rooms) {
      byScript.putIfAbsent(r.scriptNumber, () => r);
    }
    final phrases = index.saidPhrasesByScript[room.scriptNumber] ?? const [];
    final scriptObjects = index.objects
        .where((o) => o.scriptNumber == room.scriptNumber)
        .toList();

    final connectedFrom = <({SciIndexedRoom room, bool viaNewRoomOnly})>[];
    for (final r in _uniqueRoomsByScript(rooms)) {
      final isStatic = [
        r.north,
        r.east,
        r.south,
        r.west,
      ].contains(room.scriptNumber);
      final isNewRoom = r.newRoomTargets.contains(room.scriptNumber);
      if (isStatic || isNewRoom) {
        connectedFrom.add((room: r, viaNewRoomOnly: isNewRoom && !isStatic));
      }
    }

    List<String>? texts;
    if (vol.hasResource(SciResourceType.text, room.scriptNumber)) {
      try {
        texts = decodeSciTextStrings(
          vol.getResource(SciResourceType.text, room.scriptNumber),
        );
      } catch (_) {
        texts = null;
      }
    }

    final exitEntries = <(String, int?)>[
      ('N', room.north),
      ('E', room.east),
      ('S', room.south),
      ('W', room.west),
    ];

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Room list fallback (also for tests / small windows).
          DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              isExpanded: true,
              value: _selectedRoomIndex.clamp(0, rooms.length - 1),
              dropdownColor: AgiTheme.egaDarkSurface,
              style: const TextStyle(color: AgiTheme.egaWhite, fontSize: 13),
              items: [
                for (var i = 0; i < rooms.length; i++)
                  DropdownMenuItem<int>(
                    value: i,
                    child: Text(
                      '${rooms[i].name} (scr ${rooms[i].scriptNumber})',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (v) {
                if (v != null) _selectRoomIndex(v);
              },
            ),
          ),
          const SizedBox(height: 8),
          Text(
            room.name,
            style: const TextStyle(
              color: AgiTheme.egaWhite,
              fontSize: 20,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          _infoRow('Class', room.className),
          _infoRow('Script', '${room.scriptNumber}'),
          _infoRow('Picture', room.picture?.toString() ?? '—'),
          _infoRow('Style', room.style?.toString() ?? '—'),
          _infoRow('Horizon', room.horizon?.toString() ?? '—'),
          _sectionTitle('EXITS'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (label, target) in exitEntries)
                if (target != null)
                  Builder(
                    builder: (context) {
                      final dest = byScript[target];
                      final muted = dest == null;
                      final chipLabel = dest != null
                          ? '$label → ${dest.name}'
                          : '$label → scr $target';
                      return InkWell(
                        onTap: muted ? null : () => _selectRoomByScript(target),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: AgiTheme.egaCardSurface,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: muted
                                  ? AgiTheme.egaBorder
                                  : AgiTheme.egaCyan,
                            ),
                          ),
                          child: Text(
                            chipLabel,
                            style: TextStyle(
                              color: muted
                                  ? AgiTheme.egaMuted
                                  : AgiTheme.egaCyan,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
            ],
          ),
          if (exitEntries.every((e) => e.$2 == null))
            const Text(
              'No exits',
              style: TextStyle(color: AgiTheme.egaMuted, fontSize: 13),
            ),
          if (room.newRoomTargets.isNotEmpty) ...[
            _sectionTitle('LEADS TO (newRoom)'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final target in room.newRoomTargets)
                  Builder(
                    builder: (context) {
                      final dest = byScript[target];
                      final muted = dest == null;
                      final chipLabel = dest != null
                          ? '→ ${dest.name}'
                          : '→ scr $target';
                      return InkWell(
                        onTap: muted ? null : () => _selectRoomByScript(target),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: AgiTheme.egaCardSurface,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: muted
                                  ? AgiTheme.egaBorder
                                  : AgiTheme.egaCyan,
                            ),
                          ),
                          child: Text(
                            chipLabel,
                            style: TextStyle(
                              color: muted
                                  ? AgiTheme.egaMuted
                                  : AgiTheme.egaCyan,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ],
          _sectionTitle('CONNECTED FROM'),
          if (connectedFrom.isEmpty)
            const Text(
              'None',
              style: TextStyle(color: AgiTheme.egaMuted, fontSize: 13),
            )
          else
            for (final entry in connectedFrom)
              InkWell(
                onTap: () => _selectRoomByScript(entry.room.scriptNumber),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Text(
                    '${entry.room.name} (scr ${entry.room.scriptNumber})'
                    '${entry.viaNewRoomOnly ? ' — via newRoom' : ''}',
                    style: const TextStyle(
                      color: AgiTheme.egaCyan,
                      fontSize: 13,
                    ),
                  ),
                ),
              ),
          _sectionTitle('SAID PHRASES (${phrases.length})'),
          if (phrases.isEmpty)
            const Text(
              'None',
              style: TextStyle(color: AgiTheme.egaMuted, fontSize: 13),
            )
          else
            for (final p in phrases.take(200))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  p,
                  style: const TextStyle(
                    color: AgiTheme.egaWhite,
                    fontSize: 13,
                  ),
                ),
              ),
          _sectionTitle('OBJECTS IN SCRIPT (${scriptObjects.length})'),
          for (final obj in scriptObjects)
            InkWell(
              onTap: () => _openScript(vol, obj.scriptNumber, obj.offset),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text(
                  '${obj.name} — ${obj.className ?? '?'}',
                  style: const TextStyle(color: AgiTheme.egaCyan, fontSize: 13),
                ),
              ),
            ),
          if (texts != null) ...[
            _sectionTitle('TEXTS (${texts.length})'),
            for (final t in texts.take(20))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  t,
                  style: const TextStyle(
                    color: AgiTheme.egaWhite,
                    fontSize: 13,
                  ),
                ),
              ),
          ],
          const SizedBox(height: 20),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AgiTheme.egaCyan,
                ),
                onPressed: () =>
                    _openScript(vol, room.scriptNumber, room.objectOffset),
                child: const Text('Open Script'),
              ),
              if (room.picture != null)
                OutlinedButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) =>
                            PicBrowserScreen(initialPicNumber: room.picture),
                      ),
                    );
                  },
                  child: const Text('Open Picture'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
