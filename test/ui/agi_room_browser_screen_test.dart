import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/core/errors/agi_exceptions.dart';
import 'package:flutter_agigame/loader/dir_entry.dart';
import 'package:flutter_agigame/loader/game_metadata.dart';
import 'package:flutter_agigame/loader/resource_directory.dart';
import 'package:flutter_agigame/loader/resource_loader.dart';
import 'package:flutter_agigame/loader/volume_manager.dart';
import 'package:flutter_agigame/ui/core/theme.dart';
import 'package:flutter_agigame/ui/providers/game_launcher_provider.dart';
import 'package:flutter_agigame/ui/screens/browsers/agi_room_browser_screen.dart';

/// Logic resource holding [bytecodes] with no message section.
Uint8List _logicBytes(List<int> bytecodes) {
  final data = Uint8List(2 + bytecodes.length);
  data[0] = bytecodes.length & 0xFF;
  data[1] = (bytecodes.length >> 8) & 0xFF;
  data.setRange(2, data.length, bytecodes);
  return data;
}

class _TestVolumeManager extends VolumeManager {
  final Map<int, Uint8List> logicMap;
  _TestVolumeManager(this.logicMap);

  @override
  Uint8List getResource(DirEntry entry) {
    final bytes = logicMap[entry.offset];
    if (bytes != null) return bytes;
    throw ResourceNotPresentException('Not found in mock volume');
  }

  @override
  Future<Uint8List> getResourceAsync(DirEntry entry) async =>
      getResource(entry);

  // Valid empty WORDS.TOK: start offset points at EOF.
  @override
  Uint8List getWordsData() => Uint8List.fromList([0, 2]);

  // One object ("book") starting in room 1.
  @override
  Uint8List getObjectsData() =>
      Uint8List.fromList([3, 0, 16, 3, 0, 1, 98, 111, 111, 107, 0]);

  @override
  void close() {}
}

class _TestMetaData implements GameMetaData {
  @override
  final double version = 2.089;
  @override
  final String versionString = '2.089';
  @override
  final String? prefix = null;
  @override
  final String gamePath = '/dummy';
  @override
  final Uint8List decryptionKey = Uint8List(0);
  @override
  bool get isV3 => false;
  @override
  bool get isBeforeV3 => true;
}

/// LOGDIR with entries 0, 1, 2 present at offsets 0x100, 0x200, 0x300.
Uint8List _logicDirBytes() {
  final dir = Uint8List(12)..fillRange(0, 12, 0xFF);
  void entry(int index, int offset) {
    dir[index * 3] = (offset >> 16) & 0x0F;
    dir[index * 3 + 1] = (offset >> 8) & 0xFF;
    dir[index * 3 + 2] = offset & 0xFF;
  }

  entry(0, 0x100);
  entry(1, 0x200);
  entry(2, 0x300);
  return dir;
}

AgiResourceLoader _mockLoader() {
  final rdir = V2ResourceDirectory(
    logics: _logicDirBytes(),
    pics: Uint8List(0),
    views: Uint8List(0),
    sounds: Uint8List(0),
  );
  // Logic 0: new.room(1), return.
  // Logic 1: draw.pic(v0), load.view(7), new.room(2), return.
  // Logic 2: return.
  final vmgr = _TestVolumeManager({
    0x100: _logicBytes([18, 1, 0]),
    0x200: _logicBytes([25, 0, 30, 7, 18, 2, 0]),
    0x300: _logicBytes([0]),
  });
  return AgiResourceLoader.custom(
    meta: _TestMetaData(),
    rdir: rdir,
    vmgr: vmgr,
  );
}

Widget _app(ProviderContainer container) {
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: AgiTheme.darkTheme,
      home: const AgiRoomBrowserScreen(),
    ),
  );
}

void main() {
  testWidgets('shows map and room detail for a loaded game', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final loader = _mockLoader();
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(launcherProvider.notifier);
    notifier.state = notifier.state.copyWith(
      status: LauncherStatus.loaded,
      loader: loader,
      gameInfo: loader.toGameInfo(),
    );

    await tester.pumpWidget(_app(container));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('agiRoomMap')), findsOneWidget);
    expect(find.text('AGI ROOM EXPLORER'), findsOneWidget);
    // Detail for the first room (Room 1).
    expect(find.text('Room 1'), findsWidgets);
    expect(find.text('LEADS TO'), findsOneWidget);
    expect(find.text('→ Room 2'), findsOneWidget);
    expect(find.text('view 7'), findsOneWidget);
    expect(find.text('book'), findsOneWidget);
    expect(find.text('Open Logic'), findsOneWidget);
    expect(find.text('Open Picture'), findsOneWidget);
  });

  testWidgets('shows empty state without a game', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(_app(container));
    await tester.pumpAndSettle();

    expect(find.text('No AGI game loaded'), findsOneWidget);
    expect(find.byKey(const ValueKey('agiRoomMap')), findsNothing);
  });
}
