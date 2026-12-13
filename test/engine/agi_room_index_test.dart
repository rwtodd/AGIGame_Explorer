import 'package:flutter_agigame/engine/agi_room_index.dart';
import 'package:flutter_agigame/loader/resource_loader.dart';
import 'package:flutter_agigame/logic/disassembler/instruction_decoder.dart';
import 'package:flutter_agigame/logic/disassembler/logic_instruction.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/reference_games.dart';

/// First literal `new.room(n)` target in logic 0, in walk order.
int? _firstLiteralNewRoom(AgiResourceLoader loader) {
  final decoder = InstructionDecoder(version: loader.meta.version);
  final root = decoder.decode(loader.loadLogic(0).bytecodes);
  int? found;
  void walk(LogicInstruction node) {
    if (found != null) return;
    if (node is BasicInstruction) {
      if (node.name == 'new.room' &&
          node.args.isNotEmpty &&
          node.getArgType(0) == AgiArgType.num) {
        found = node.args[0];
      }
    } else if (node is CompoundInstruction) {
      for (final c in node.instructions) {
        walk(c);
      }
    } else if (node is IfInstruction) {
      walk(node.condition);
      walk(node.thenBlock);
      if (node.elseBlock != null) walk(node.elseBlock!);
    } else if (node is UnlessGotoInstruction) {
      walk(node.condition);
    } else if (node is OrInstruction) {
      walk(node.condition);
    } else if (node is NotInstruction) {
      walk(node.inner);
    }
  }

  walk(root);
  return found;
}

void main() {
  test('buildAgiRoomIndex over Kings Quest 1', () async {
    if (skipIfReferenceGameMissing('kings-quest-1-agi')) return;

    final loader = AgiResourceLoader.fromDirectorySync(
      'reference_games/kings-quest-1-agi',
    );

    final sw = Stopwatch()..start();
    final index = buildAgiRoomIndex(loader);
    sw.stop();

    final edgeCount = index.rooms.fold<int>(
      0,
      (s, r) => s + r.newRoomTargets.length,
    );
    final dynamicCount = index.rooms.fold<int>(
      0,
      (s, r) => s + r.dynamicNewRoomCount,
    );
    // ignore: avoid_print
    print(
      'AGI room index: ${sw.elapsedMilliseconds}ms, '
      'rooms=${index.rooms.length}, edges=$edgeCount, '
      'dynamic=$dynamicCount, logicsScanned=${index.logicsScanned}',
    );

    expect(index.rooms.length, greaterThan(10));
    expect(edgeCount, greaterThan(10));
    expect(index.logicsScanned, loader.presentLogicNumbers.length);

    final roomSet = index.rooms.map((r) => r.roomNumber).toSet();
    expect(roomSet.contains(0), isFalse);

    final first = _firstLiteralNewRoom(loader);
    expect(first, isNotNull);
    expect(
      roomSet.contains(first),
      isTrue,
      reason: 'logic 0 first new.room target $first must be indexed',
    );

    for (final room in index.rooms) {
      for (final target in room.newRoomTargets) {
        expect(
          roomSet.contains(target),
          isTrue,
          reason: 'room ${room.roomNumber} targets unindexed $target',
        );
      }
    }

    final indexedObjects = index.rooms.fold<int>(
      0,
      (s, r) => s + r.startingObjects.length,
    );
    final expectedObjects = loader.initialObjects
        .where((o) => roomSet.contains(o.startingRoom))
        .length;
    expect(indexedObjects, expectedObjects);

    expect(index.rooms.any((r) => r.saidPhrases.isNotEmpty), isTrue);
  });
}
