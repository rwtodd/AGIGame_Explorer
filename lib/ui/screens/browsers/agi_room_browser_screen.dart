// AGI room explorer: world-map graph of room exits plus a detail
// panel, all derived from a freshly built AgiRoomIndex (nothing
// persisted). AGI games are small (KQ1 indexes in ~40ms), so the
// index is built synchronously on open.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_agigame/engine/agi_room_index.dart';
import 'package:flutter_agigame/loader/resource_loader.dart';
import 'package:flutter_agigame/ui/core/theme.dart';
import 'package:flutter_agigame/ui/providers/game_launcher_provider.dart';
import 'package:flutter_agigame/ui/screens/browsers/logic_browser_screen.dart';
import 'package:flutter_agigame/ui/screens/browsers/pic_browser_screen.dart';

/// World-map node cell size (logical pixels).
const double agiRoomCellWidth = 150;
const double agiRoomCellHeight = 54;
const double agiRoomGapX = 24;
const double agiRoomGapY = 24;

/// Computes grid positions (room number -> (x, y)) for [index].
///
/// BFS layered layout: the root is the smallest room number, x is the
/// BFS depth over `newRoomTargets`, and y is the discovery order
/// within that depth. Rooms unreachable from the root are appended
/// as a final column, ordered by room number.
/// Deterministic for a given index.
Map<int, (int, int)> computeAgiRoomLayout(AgiRoomIndex index) {
  final rooms = index.rooms;
  if (rooms.isEmpty) return const {};
  final byNumber = {for (final r in rooms) r.roomNumber: r};

  final positions = <int, (int, int)>{};
  final depthCount = <int, int>{};
  var maxDepth = 0;

  void place(int roomNumber, int depth) {
    final y = depthCount[depth] ?? 0;
    depthCount[depth] = y + 1;
    positions[roomNumber] = (depth, y);
    if (depth > maxDepth) maxDepth = depth;
  }

  final root = rooms.first.roomNumber;
  place(root, 0);
  final queue = <(int, int)>[(root, 0)];
  var head = 0;
  while (head < queue.length) {
    final (roomNumber, depth) = queue[head++];
    for (final target in byNumber[roomNumber]!.newRoomTargets) {
      if (!byNumber.containsKey(target)) continue;
      if (positions.containsKey(target)) continue;
      place(target, depth + 1);
      queue.add((target, depth + 1));
    }
  }

  final unreached = [
    for (final r in rooms)
      if (!positions.containsKey(r.roomNumber)) r.roomNumber,
  ]..sort();
  for (final roomNumber in unreached) {
    place(roomNumber, maxDepth + 1);
  }
  return positions;
}

/// Node rects (map-space logical pixels) for [positions].
Map<int, Rect> agiRoomNodeRects(Map<int, (int, int)> positions) {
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
        (entry.value.$1 - minX) * (agiRoomCellWidth + agiRoomGapX),
        (entry.value.$2 - minY) * (agiRoomCellHeight + agiRoomGapY),
        agiRoomCellWidth,
        agiRoomCellHeight,
      ),
  };
}

/// Pixel size of the map canvas for [positions].
Size agiRoomMapSize(Map<int, (int, int)> positions) {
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
    (maxX - minX + 1) * agiRoomCellWidth + (maxX - minX) * agiRoomGapX,
    (maxY - minY + 1) * agiRoomCellHeight + (maxY - minY) * agiRoomGapY,
  );
}

/// Paints `new.room` edges and room nodes in map space.
class _RoomMapPainter extends CustomPainter {
  final AgiRoomIndex index;
  final Map<int, (int, int)> positions;
  final int? selectedRoomNumber;

  _RoomMapPainter({
    required this.index,
    required this.positions,
    required this.selectedRoomNumber,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final byNumber = {for (final r in index.rooms) r.roomNumber: r};
    final rects = agiRoomNodeRects(positions);
    Offset centerOf(int roomNumber) => rects[roomNumber]!.center;

    final directedSet = <(int, int)>{};
    for (final room in index.rooms) {
      for (final target in room.newRoomTargets) {
        if (target == room.roomNumber) continue;
        if (!byNumber.containsKey(target)) continue;
        directedSet.add((room.roomNumber, target));
      }
    }

    final edgePaint = Paint()
      ..color = AgiTheme.egaMuted.withValues(alpha: 0.7)
      ..strokeWidth = 1.5;
    final drawn = <(int, int)>{};
    for (final (from, to) in directedSet) {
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
          final tip = b - unit * (agiRoomCellWidth / 2 + 2);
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

    for (final room in index.rooms) {
      final rect = rects[room.roomNumber];
      if (rect == null) continue;
      final selected = room.roomNumber == selectedRoomNumber;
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
        'Room ${room.roomNumber}',
        rect.topLeft + const Offset(8, 8),
        rect.width - 16,
        selected ? AgiTheme.egaCyan : AgiTheme.egaWhite,
        bold: true,
      );
      if (room.pictureNumber != null) {
        _drawText(
          canvas,
          'pic ${room.pictureNumber}',
          rect.topLeft + const Offset(8, 30),
          rect.width - 16,
          AgiTheme.egaMuted,
        );
      }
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
      !identical(old.index, index) ||
      old.positions != positions ||
      old.selectedRoomNumber != selectedRoomNumber;
}

/// Room-centric AGI browser: world map + room detail panel.
class AgiRoomBrowserScreen extends ConsumerStatefulWidget {
  const AgiRoomBrowserScreen({super.key});

  @override
  ConsumerState<AgiRoomBrowserScreen> createState() =>
      _AgiRoomBrowserScreenState();
}

class _AgiRoomBrowserScreenState extends ConsumerState<AgiRoomBrowserScreen> {
  AgiRoomIndex? _index;
  AgiResourceLoader? _indexLoader;
  int _selectedRoomIndex = 0;

  AgiResourceLoader? get _activeLoader => ref.read(launcherProvider).loader;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _ensureIndex();
    });
  }

  void _ensureIndex() {
    final loader = _activeLoader;
    if (loader == null) return;
    if (_index != null && identical(_indexLoader, loader)) return;
    setState(() {
      _index = buildAgiRoomIndex(loader);
      _indexLoader = loader;
      _selectedRoomIndex = 0;
    });
  }

  void _selectRoomIndex(int index) {
    setState(() => _selectedRoomIndex = index);
  }

  void _selectRoomByNumber(int roomNumber) {
    final rooms = _index?.rooms ?? const [];
    final i = rooms.indexWhere((r) => r.roomNumber == roomNumber);
    if (i >= 0) _selectRoomIndex(i);
  }

  AgiIndexedRoom? get _selectedRoom {
    final rooms = _index?.rooms ?? const [];
    if (rooms.isEmpty) return null;
    final i = _selectedRoomIndex.clamp(0, rooms.length - 1);
    return rooms[i];
  }

  @override
  Widget build(BuildContext context) {
    final loader = ref.watch(launcherProvider).loader;
    // Loader changed under us: rebuild the index for the new loader.
    if (loader != null &&
        _indexLoader != null &&
        !identical(loader, _indexLoader)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureIndex();
      });
    }
    return Scaffold(
      backgroundColor: AgiTheme.egaBlack,
      appBar: _buildAppBar(),
      body: loader == null
          ? const Center(
              child: Text(
                'No AGI game loaded',
                style: TextStyle(color: AgiTheme.egaWhite, fontSize: 16),
              ),
            )
          : _buildBody(loader),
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
          'AGI ROOM EXPLORER',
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

  Widget _buildBody(AgiResourceLoader loader) {
    final index = _index;
    if (index == null || !identical(_indexLoader, loader)) {
      return const Center(
        child: CircularProgressIndicator(color: AgiTheme.egaCyan),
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
    final positions = computeAgiRoomLayout(index);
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
          child: _buildDetail(index, selected),
        ),
      ],
    );
  }

  Widget _buildMap(AgiRoomIndex index, Map<int, (int, int)> positions) {
    final size = agiRoomMapSize(positions);
    final rects = agiRoomNodeRects(positions);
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
                    _selectRoomByNumber(entry.key);
                    break;
                  }
                }
              },
              child: SizedBox(
                width: size.width,
                height: size.height,
                child: CustomPaint(
                  key: const ValueKey('agiRoomMap'),
                  painter: _RoomMapPainter(
                    index: index,
                    positions: positions,
                    selectedRoomNumber: selected?.roomNumber,
                  ),
                ),
              ),
            ),
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Text(
            'edges = new.room sends • arrowhead = one-way',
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

  Widget _chip(String label, {VoidCallback? onTap}) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: AgiTheme.egaCardSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: onTap != null ? AgiTheme.egaCyan : AgiTheme.egaBorder,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: onTap != null ? AgiTheme.egaCyan : AgiTheme.egaWhite,
            fontSize: 12,
          ),
        ),
      ),
    );
  }

  Widget _buildDetail(AgiRoomIndex index, AgiIndexedRoom room) {
    final rooms = index.rooms;
    final byNumber = {for (final r in rooms) r.roomNumber: r};
    final connectedFrom = index.incomingByRoom[room.roomNumber] ?? const [];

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
                      'Room ${rooms[i].roomNumber}',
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
            'Room ${room.roomNumber}',
            style: const TextStyle(
              color: AgiTheme.egaWhite,
              fontSize: 20,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          _infoRow('Picture', room.pictureNumber?.toString() ?? '—'),
          if (room.dynamicNewRoomCount > 0)
            _infoRow(
              'Dynamic',
              '+ ${room.dynamicNewRoomCount} variable new.room',
            ),
          _sectionTitle('LEADS TO'),
          if (room.newRoomTargets.isEmpty)
            const Text(
              'None',
              style: TextStyle(color: AgiTheme.egaMuted, fontSize: 13),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final target in room.newRoomTargets)
                  _chip(
                    '→ Room $target',
                    onTap: byNumber.containsKey(target)
                        ? () => _selectRoomByNumber(target)
                        : null,
                  ),
              ],
            ),
          _sectionTitle('CONNECTED FROM'),
          if (connectedFrom.isEmpty)
            const Text(
              'None',
              style: TextStyle(color: AgiTheme.egaMuted, fontSize: 13),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final source in connectedFrom)
                  _chip(
                    'Room $source',
                    onTap: () => _selectRoomByNumber(source),
                  ),
              ],
            ),
          _sectionTitle('LOADED VIEWS'),
          if (room.loadedViews.isEmpty)
            const Text(
              'None',
              style: TextStyle(color: AgiTheme.egaMuted, fontSize: 13),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final view in room.loadedViews) _chip('view $view'),
              ],
            ),
          _sectionTitle('STARTING OBJECTS (${room.startingObjects.length})'),
          if (room.startingObjects.isEmpty)
            const Text(
              'None',
              style: TextStyle(color: AgiTheme.egaMuted, fontSize: 13),
            )
          else
            for (final obj in room.startingObjects)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  obj.name,
                  style: const TextStyle(
                    color: AgiTheme.egaWhite,
                    fontSize: 13,
                  ),
                ),
              ),
          _sectionTitle('SAID PHRASES (${room.saidPhrases.length})'),
          if (room.saidPhrases.isEmpty)
            const Text(
              'None',
              style: TextStyle(color: AgiTheme.egaMuted, fontSize: 13),
            )
          else
            for (final p in room.saidPhrases.take(200))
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
          const SizedBox(height: 20),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AgiTheme.egaCyan,
                ),
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => LogicBrowserScreen(
                        initialLogicNumber: room.roomNumber,
                      ),
                    ),
                  );
                },
                child: const Text('Open Logic'),
              ),
              OutlinedButton(
                onPressed: room.pictureNumber == null
                    ? null
                    : () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => PicBrowserScreen(
                              initialPicNumber: room.pictureNumber,
                            ),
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
