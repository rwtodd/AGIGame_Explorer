import 'package:flutter_agigame/domain/inventory_object.dart';
import 'package:flutter_agigame/domain/logic_script.dart';
import 'package:flutter_agigame/engine/parser/agi_said_extractor.dart';
import 'package:flutter_agigame/loader/resource_loader.dart';
import 'package:flutter_agigame/logic/disassembler/instruction_decoder.dart';
import 'package:flutter_agigame/logic/disassembler/logic_instruction.dart';

/// One indexed AGI room, derived by statically walking its logic.
final class AgiIndexedRoom {
  final int roomNumber;
  final int? pictureNumber;

  /// Literal `new.room(n)` targets, sorted and deduped.
  final List<int> newRoomTargets;

  /// Count of variable-form `new.room.v(%v)` instructions (target unknown
  /// statically).
  final int dynamicNewRoomCount;

  /// Literal `load.view(n)` arguments, sorted and deduped.
  final List<int> loadedViews;

  /// Canonical `said(...)` phrases found in this room's logic.
  final List<String> saidPhrases;

  /// Objects whose OBJECT-file starting room is this room. The special
  /// value 255 means "carried by Ego" (see ObjectsBrowserScreen) and
  /// therefore never matches a room.
  final List<AgiObject> startingObjects;

  const AgiIndexedRoom({
    required this.roomNumber,
    required this.pictureNumber,
    required this.newRoomTargets,
    required this.dynamicNewRoomCount,
    required this.loadedViews,
    required this.saidPhrases,
    required this.startingObjects,
  });
}

/// Static index over every room logic in an AGI game (nothing persisted).
final class AgiRoomIndex {
  /// Indexed rooms, sorted by room number.
  final List<AgiIndexedRoom> rooms;

  /// Target room -> sorted source room numbers. Sources are indexed rooms
  /// only; edges themselves are computed from every logic (including
  /// logic 0) when determining the room set.
  final Map<int, List<int>> incomingByRoom;

  /// Number of present logics that were attempted (decode failures included).
  final int logicsScanned;

  const AgiRoomIndex({
    required this.rooms,
    required this.incomingByRoom,
    required this.logicsScanned,
  });
}

class _LogicWalk {
  final Set<int> newRoomTargets = <int>{};
  int dynamicNewRoomCount = 0;
  final Set<int> loadedViews = <int>{};
  int? drawPic;

  void collect(LogicInstruction node) {
    if (node is BasicInstruction) {
      _collectBasic(node);
    } else if (node is CompoundInstruction) {
      for (final child in node.instructions) {
        collect(child);
      }
    } else if (node is IfInstruction) {
      collect(node.condition);
      collect(node.thenBlock);
      final elseBlock = node.elseBlock;
      if (elseBlock != null) collect(elseBlock);
    } else if (node is UnlessGotoInstruction) {
      collect(node.condition);
    } else if (node is OrInstruction) {
      collect(node.condition);
    } else if (node is NotInstruction) {
      collect(node.inner);
    }
    // SaidInstruction / GotoInstruction carry nothing we index.
  }

  // Variable values proven by a preceding literal assignn in walk order,
  // used only to resolve draw.pic(%v) (which has no literal form).
  final Map<int, int> _knownVars = <int, int>{};

  void _collectBasic(BasicInstruction ins) {
    // Literal-vs-variable discrimination: the decoder names the variable
    // forms distinctly ('new.room.v', 'load.view.v') and their
    // argTypesBitmask yields AgiArgType.variable for arg 0, where the
    // literal forms yield AgiArgType.num. Both signals agree; we require
    // the name and check the arg type.
    switch (ins.name) {
      case 'new.room':
        if (ins.args.isNotEmpty && ins.getArgType(0) == AgiArgType.num) {
          newRoomTargets.add(ins.args[0]);
        }
      case 'new.room.v':
        dynamicNewRoomCount++;
      case 'load.view':
        if (ins.args.isNotEmpty && ins.getArgType(0) == AgiArgType.num) {
          loadedViews.add(ins.args[0]);
        }
      case 'draw.pic':
        // draw.pic always takes a variable (%v) in AGI; there is no
        // literal form. var 0 holds the current room number, so
        // draw.pic(v0) pictures this room. Otherwise resolve a preceding
        // assignn(var, n) if one was seen.
        if (drawPic == null && ins.args.isNotEmpty) {
          final varIndex = ins.args[0];
          if (varIndex == 0) {
            // Resolved by the caller, which knows the logic number.
            drawPic = -1;
          } else {
            drawPic = _knownVars[varIndex];
          }
        }
      case 'assignn':
        if (ins.args.length >= 2 && ins.getArgType(1) == AgiArgType.num) {
          _knownVars[ins.args[0]] = ins.args[1];
        }
      case 'assignv':
        if (ins.args.isNotEmpty) _knownVars.remove(ins.args[0]);
    }
  }
}

/// Builds an [AgiRoomIndex] by decoding every present logic once.
///
/// A logic (other than logic 0) is a room when it is the literal target of
/// any `new.room` in any logic, or a picture with the same number exists.
/// Per-logic load/decode failures are tolerated: that logic contributes no
/// walk data but still counts toward [AgiRoomIndex.logicsScanned].
AgiRoomIndex buildAgiRoomIndex(AgiResourceLoader loader) {
  final presentPics = loader.presentPicNumbers.toSet();
  final presentLogics = loader.presentLogicNumbers;
  final decoder = InstructionDecoder(version: loader.meta.version);
  final extractor = AgiSaidExtractor(version: loader.meta.version);

  final walks = <int, _LogicWalk>{};
  final scripts = <int, AgiLogicScript>{};
  var scanned = 0;

  for (final logicNumber in presentLogics) {
    scanned++;
    try {
      final script = loader.loadLogic(logicNumber);
      scripts[logicNumber] = script;
      final walk = _LogicWalk();
      walk.collect(decoder.decode(script.bytecodes));
      if (walk.drawPic == -1) walk.drawPic = logicNumber;
      walks[logicNumber] = walk;
    } catch (_) {
      // Skip this logic's walk data; it still counted as scanned.
    }
  }

  final allTargets = <int>{
    for (final walk in walks.values) ...walk.newRoomTargets,
  };

  final roomNumbers = <int>[
    for (final n in presentLogics)
      if (n != 0 && (allTargets.contains(n) || presentPics.contains(n))) n,
  ]..sort();
  final roomSet = roomNumbers.toSet();

  final objectsByRoom = <int, List<AgiObject>>{};
  for (final obj in loader.initialObjects) {
    // 255 = carried by Ego, 0 = nowhere; neither is an indexed room, and
    // roomNumbers never contains 0, so exact equality is correct.
    if (roomSet.contains(obj.startingRoom)) {
      objectsByRoom.putIfAbsent(obj.startingRoom, () => []).add(obj);
    }
  }

  final rooms = <AgiIndexedRoom>[];
  for (final roomNumber in roomNumbers) {
    final walk = walks[roomNumber];
    final pictureNumber =
        (walk?.drawPic) ??
        (presentPics.contains(roomNumber) ? roomNumber : null);

    var saidPhrases = const <String>[];
    final script = scripts[roomNumber];
    if (script != null) {
      try {
        saidPhrases = [
          for (final cmd in extractor.extractFromScript(
            script: script,
            dictionary: loader.dictionary,
            scriptNumber: roomNumber,
          ))
            cmd.canonicalPhrase,
        ];
      } catch (_) {
        saidPhrases = const [];
      }
    }

    rooms.add(
      AgiIndexedRoom(
        roomNumber: roomNumber,
        pictureNumber: pictureNumber,
        newRoomTargets: (walk?.newRoomTargets.toList() ?? <int>[])..sort(),
        dynamicNewRoomCount: walk?.dynamicNewRoomCount ?? 0,
        loadedViews: (walk?.loadedViews.toList() ?? <int>[])..sort(),
        saidPhrases: saidPhrases,
        startingObjects: objectsByRoom[roomNumber] ?? const [],
      ),
    );
  }

  final incoming = <int, List<int>>{};
  for (final room in rooms) {
    for (final target in room.newRoomTargets) {
      if (!roomSet.contains(target)) continue;
      incoming.putIfAbsent(target, () => []).add(room.roomNumber);
    }
  }
  for (final sources in incoming.values) {
    sources.sort();
  }

  return AgiRoomIndex(
    rooms: rooms,
    incomingByRoom: incoming,
    logicsScanned: scanned,
  );
}
