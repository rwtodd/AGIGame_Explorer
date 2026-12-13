// Whole-game SCI code index: class hierarchy + selector cross-references.
//
// Everything is derived from game resources at runtime via a fresh
// SciSegManager/SciSelectors pair (mirroring SciGameEngine.initializeGame);
// nothing is persisted.

import 'package:flutter_agigame/sci/engine/sci_kernel.dart';
import 'package:flutter_agigame/sci/engine/sci_seg_manager.dart';
import 'package:flutter_agigame/sci/engine/sci_selectors.dart';
import 'package:flutter_agigame/sci/engine/sci_types.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/sci/parser/sci_said_extractor.dart';
import 'package:flutter_agigame/sci/parser/sci_vocab.dart';
import 'package:flutter_agigame/sci/script/sci_disassembler.dart';
import 'package:flutter_agigame/sci/script/sci_object.dart';

/// A single method defined on a class.
final class SciIndexedMethod {
  final String selectorName;
  final int selectorId;
  final int offset;

  const SciIndexedMethod({
    required this.selectorName,
    required this.selectorId,
    required this.offset,
  });
}

/// A class in the game's hierarchy.
final class SciIndexedClass {
  final String name;
  final int species;
  final int scriptNumber;
  final int offset;
  final String? superClassName;
  final List<SciIndexedMethod> methods;
  final List<String> propertyNames;

  const SciIndexedClass({
    required this.name,
    required this.species,
    required this.scriptNumber,
    required this.offset,
    required this.superClassName,
    required this.methods,
    required this.propertyNames,
  });
}

/// Any object (class or instance) defined in a script.
final class SciIndexedObject {
  final String name;
  final int scriptNumber;
  final int offset;
  final String? className;
  final bool isClass;

  const SciIndexedObject({
    required this.name,
    required this.scriptNumber,
    required this.offset,
    required this.className,
    required this.isClass,
  });
}

/// A room instance (an object whose class is `Room`/`Rm` or derives
/// from one). Exit values are destination room *script* numbers;
/// they are null when the selector is missing, the property is
/// absent, or the value is 0. [picture] is likewise null for 0
/// (picture 0 is 'none' in practice).
final class SciIndexedRoom {
  final String name;
  final int scriptNumber;
  final int objectOffset;
  final String className;
  final int? picture;
  final int? style;
  final int? horizon;
  final int? north;
  final int? east;
  final int? south;
  final int? west;

  /// Room script numbers passed as a constant first argument to a
  /// `newRoom` send in this room's script, filtered to indexed room
  /// scripts, sorted and deduped, excluding this room itself.
  final List<int> newRoomTargets;

  const SciIndexedRoom({
    required this.name,
    required this.scriptNumber,
    required this.objectOffset,
    required this.className,
    this.picture,
    this.style,
    this.horizon,
    this.north,
    this.east,
    this.south,
    this.west,
    this.newRoomTargets = const [],
  });
}

/// A `pushi #selector` reference site found in disassembly.
final class SciSelectorReference {
  final String selectorName;
  final int scriptNumber;
  final String contextLabel;
  final int address;

  const SciSelectorReference({
    required this.selectorName,
    required this.scriptNumber,
    required this.contextLabel,
    required this.address,
  });
}

/// The built whole-game index.
final class SciCodeIndex {
  final List<SciIndexedClass> classes;
  final List<SciIndexedObject> objects;
  final Map<String, List<SciIndexedClass>> classesByName;
  final Map<
    String,
    List<({String ownerName, int scriptNumber, int offset, bool isClass})>
  >
  implementationsBySelector;
  final Map<String, List<SciSelectorReference>> referencesBySelector;
  final int scriptsParsed;
  final int scriptsFailed;

  /// Room instances sorted by script number (then object offset).
  final List<SciIndexedRoom> rooms;

  /// Candidate said phrases per script number; only non-empty entries.
  final Map<int, List<String>> saidPhrasesByScript;

  const SciCodeIndex({
    required this.classes,
    required this.objects,
    required this.classesByName,
    required this.implementationsBySelector,
    required this.referencesBySelector,
    required this.scriptsParsed,
    required this.scriptsFailed,
    this.rooms = const [],
    this.saidPhrasesByScript = const {},
  });

  /// Sorted union of selector names that are implemented or referenced.
  List<String> get selectorNames {
    final names = <String>{
      ...implementationsBySelector.keys,
      ...referencesBySelector.keys,
    }.toList()..sort();
    return names;
  }
}

/// Resolves a class/superclass register to a class name.
///
/// After instantiation the register is usually a pointer to the class
/// object; numeric registers are species ids resolved through the class
/// table. Returns null when unresolved, a null register, or 0xFFFF.
String? _resolveClassName(SciSegManager segManager, SciReg reg) {
  if (reg.isNull) return null;
  if (reg.isPointer) {
    final obj = segManager.getObject(reg);
    if (obj?.nameString != null && obj!.nameString!.isNotEmpty) {
      return obj.nameString;
    }
    return null;
  }
  if (reg.isNumber) {
    final species = reg.toUint16();
    if (species == 0xFFFF) return null;
    final addr = segManager.getClassAddress(species);
    if (addr.isNull) return null;
    final obj = segManager.getObject(addr);
    if (obj?.nameString != null && obj!.nameString!.isNotEmpty) {
      return obj.nameString;
    }
  }
  return null;
}

String _objectName(SciSegManager segManager, SciObject obj) {
  if (obj.nameString != null && obj.nameString!.isNotEmpty) {
    return obj.nameString!;
  }
  return segManager.getObjectName(obj.pos);
}

/// Cleans a disassembler label line into a context label.
///
/// Method labels look like `'\nName::selector:   ; Method at 0x..'`;
/// procedure labels look like `'\n; --- Procedure export_0 (...) ---'`;
/// object headers look like `'; Class Name (...)'`. Separators
/// (`; ===...`) and the script banner return null so they never become
/// the current context.
String? _cleanContextLabel(String rawLabel) {
  var text = rawLabel.trim();
  if (text.isEmpty) return null;

  final isComment = text.startsWith(';');
  if (isComment) {
    text = text.substring(1).trim();
    // Strip runs of '=' / '-' decoration from either end.
    text = text.replaceAll(RegExp(r'^[=\-\s]+'), '');
    text = text.replaceAll(RegExp(r'[=\-\s]+$'), '');
    if (text.isEmpty) return null;
    if (text.startsWith('SCRIPT ')) return null;
    return text;
  }

  // Method label: drop the trailing '; Method at ...' annotation and ':'.
  final commentAt = text.indexOf(' ;');
  if (commentAt >= 0) text = text.substring(0, commentAt).trim();
  if (text.endsWith(':')) text = text.substring(0, text.length - 1).trim();
  return text.isEmpty ? null : text;
}

/// Builds a whole-game SCI code index for [vol].
///
/// Instantiates every script resource with a fresh segment manager and
/// disassembles each one. [onProgress] is called after every script with
/// `(done, total)`; the loop yields to the event loop every 4 scripts so
/// callers can show progress.
Future<SciCodeIndex> buildSciCodeIndex(
  SciVolumeManager vol, {
  void Function(int done, int total)? onProgress,
}) async {
  final segManager = SciSegManager(
    volumeManager: vol,
    isEarlySci0: vol.isEarlySci0,
  );
  final selectors = SciSelectors();
  final kernel = SciKernel()..selectors = selectors;

  if (vol.hasResource(SciResourceType.vocab, 996)) {
    try {
      segManager.loadClassTable(vol.getResource(SciResourceType.vocab, 996));
    } catch (_) {}
  }
  if (vol.hasResource(SciResourceType.vocab, 997)) {
    try {
      selectors.loadVocab997(
        vol.getResource(SciResourceType.vocab, 997),
        isEarlySci0: vol.isEarlySci0,
      );
    } catch (_) {}
  }

  final scriptNumbers =
      vol.resourceMap
          .entriesForType(SciResourceType.script)
          .map((e) => e.id.number)
          .toList()
        ..sort();
  final total = scriptNumbers.length;

  final referencesBySelector = <String, List<SciSelectorReference>>{};
  final seenRefs = <String>{};
  final instantiated = <int, int>{}; // scriptNumber -> segmentId
  // Raw constant first arguments of `newRoom` sends, per source script.
  // Filtered to indexed room script numbers once rooms are known.
  final rawNewRoomTargetsByScript = <int, Set<int>>{};

  var scriptsParsed = 0;
  var scriptsFailed = 0;
  var done = 0;

  for (final n in scriptNumbers) {
    try {
      final script = segManager.instantiateScript(n, vol);
      scriptsParsed++;
      instantiated[n] = script.segmentId;
    } catch (_) {
      scriptsFailed++;
    }
    done++;

    // Disassemble every successfully instantiated script and harvest
    // selector references. A pushi (opcode 0x1C) whose operand0
    // resolves to a real selector name in VOCAB.997 (the same test
    // the disassembler uses to print '#selector') becomes a
    // reference only when a send/self/super (0x25/0x2A/0x2B) follows
    // within a few instructions — the selector is pushed last
    // before the send. Counting every pushi would also count plain
    // integer pushes whose value coincides with a selector ID
    // (e.g. pushi 0 reading as 'species').
    final segId = instantiated[n];
    if (segId != null) {
      try {
        final script = segManager.loadedScripts[segId];
        if (script != null) {
          final context = SciDisassemblyContext(
            script: script,
            selectors: selectors,
            segManager: segManager,
            kernel: kernel,
          );
          final lines = SciDisassembler(context).disassembleScript();
          var contextLabel = '';
          // Pending pushi-selector candidates awaiting a send-family
          // instruction; each entry has a remaining window of
          // instruction lines before it expires uncounted.
          final pending =
              <
                ({
                  String name,
                  int address,
                  String label,
                  int ttl,
                  int pushIndex,
                })
              >[];
          // Stack pushes since the last label/send, in push order;
          // null where the pushed value is not a known constant.
          // Observed SCI send layout (PQ2 script 1 at 0x031a):
          // `pushi #newRoom; push1; push2; lag 2; send 6` — the send
          // frame is pushed selector first, then argc (here push1),
          // then the argument(s) (here push2 = room 2); the receiver
          // is loaded into the accumulator, not pushed. So for a
          // pending `newRoom` at pushIndex i, pushWindow[i+1] is the
          // argc and pushWindow[i+2] is the first argument.
          final pushWindow = <int?>[];
          int? accConstant;
          for (final line in lines) {
            if (line.isLabel) {
              final cleaned = _cleanContextLabel(line.label ?? '');
              if (cleaned != null) contextLabel = cleaned;
              pending.clear();
              pushWindow.clear();
              accConstant = null;
              continue;
            }
            final instr = line.instruction;
            if (instr == null) continue;
            if (instr.opcode == 0x25 ||
                instr.opcode == 0x2A ||
                instr.opcode == 0x2B) {
              for (final p in pending) {
                if (p.name == 'newRoom') {
                  final i = p.pushIndex;
                  if (i + 2 < pushWindow.length) {
                    final argc = pushWindow[i + 1];
                    final arg = pushWindow[i + 2];
                    if (argc != null &&
                        argc >= 1 &&
                        argc <= 16 &&
                        arg != null &&
                        arg >= 0) {
                      rawNewRoomTargetsByScript
                          .putIfAbsent(n, () => <int>{})
                          .add(arg);
                    }
                  }
                }
                final key = '${p.name}|$n|${p.address}';
                if (!seenRefs.add(key)) continue;
                referencesBySelector
                    .putIfAbsent(p.name, () => [])
                    .add(
                      SciSelectorReference(
                        selectorName: p.name,
                        scriptNumber: n,
                        contextLabel: p.label,
                        address: p.address,
                      ),
                    );
              }
              pending.clear();
              pushWindow.clear();
              accConstant = null;
              continue;
            }
            if (instr.opcode == 0x1C && instr.operands.isNotEmpty) {
              // Record every pushi value regardless of selector
              // resolution: at use time a pushi in argument position
              // is a numeric constant even if its value coincides
              // with a selector id.
              pushWindow.add(instr.operands[0]);
              final selectorName = selectors.getSelectorName(instr.operands[0]);
              if (!selectorName.startsWith('sel_')) {
                pending.add((
                  name: selectorName,
                  address: line.address,
                  label: contextLabel,
                  ttl: 8,
                  pushIndex: pushWindow.length - 1,
                ));
              }
              continue;
            }
            // Small-immediate pushes are cleanly modeled as distinct
            // opcodes with implied values and no operands.
            if (instr.opcode == 0x3B) {
              pushWindow.add(0);
            } else if (instr.opcode == 0x3C) {
              pushWindow.add(1);
            } else if (instr.opcode == 0x3D) {
              pushWindow.add(2);
            } else if (instr.opcode == 0x1B) {
              // push: pushes the accumulator (`ldi N; push` = N).
              pushWindow.add(accConstant);
            } else if (instr.opcode == 0x1E) {
              // dup: duplicates the stack top, value unknown here.
              pushWindow.add(null);
            } else if (instr.opcode == 0x1A && instr.operands.isNotEmpty) {
              // ldi: accumulator becomes a known constant.
              accConstant = instr.operands[0];
            } else if (instr.opcode == 0x24) {
              pushWindow.clear();
              accConstant = null;
            } else {
              accConstant = null;
            }
            // Any other instruction ages pending candidates.
            for (var i = pending.length - 1; i >= 0; i--) {
              final p = pending[i];
              if (p.ttl <= 1) {
                pending.removeAt(i);
              } else {
                pending[i] = (
                  name: p.name,
                  address: p.address,
                  label: p.label,
                  ttl: p.ttl - 1,
                  pushIndex: p.pushIndex,
                );
              }
            }
          }
        }
      } catch (_) {
        // Disassembly is best-effort; instantiation already counted.
      }
    }

    onProgress?.call(done, total);
    if (done % 4 == 0) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  // ---- Classes (from the class table, now fully instantiated) ----
  final classes = <SciIndexedClass>[];
  final classEntries = segManager.classAddresses.entries.toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  for (final entry in classEntries) {
    final species = entry.key;
    final addr = entry.value;
    final obj = segManager.getObject(addr);
    if (obj == null) continue;

    final scriptNumber =
        segManager.loadedScripts[addr.segment]?.scriptNumber ??
        (species >= 0 && species < segManager.classScripts.length
            ? segManager.classScripts[species]
            : -1);

    final methods =
        obj.methods.entries
            .map(
              (m) => SciIndexedMethod(
                selectorName: selectors.getSelectorName(m.key),
                selectorId: m.key,
                offset: m.value,
              ),
            )
            .toList()
          ..sort((a, b) {
            final byName = a.selectorName.compareTo(b.selectorName);
            return byName != 0 ? byName : a.offset.compareTo(b.offset);
          });
    final propertyNames = obj.baseVars
        .map((id) => selectors.getSelectorName(id))
        .toList();

    classes.add(
      SciIndexedClass(
        name: _objectName(segManager, obj),
        species: species,
        scriptNumber: scriptNumber,
        offset: obj.pos.offset,
        superClassName: _resolveClassName(segManager, obj.superClass),
        methods: methods,
        propertyNames: propertyNames,
      ),
    );
  }
  classes.sort((a, b) {
    final byName = a.name.compareTo(b.name);
    return byName != 0 ? byName : a.species.compareTo(b.species);
  });

  final classesByName = <String, List<SciIndexedClass>>{};
  for (final c in classes) {
    classesByName.putIfAbsent(c.name, () => []).add(c);
  }

  // ---- All objects + implementations ----
  final objects = <SciIndexedObject>[];
  final implementationsBySelector =
      <
        String,
        List<({String ownerName, int scriptNumber, int offset, bool isClass})>
      >{};
  final loadedScripts = segManager.loadedScripts.values.toList()
    ..sort((a, b) => a.scriptNumber.compareTo(b.scriptNumber));
  // (scriptNumber, offset) -> live object, for room property reads
  // below while the segment manager is still alive.
  final objectByKey = <(int, int), SciObject>{};
  for (final script in loadedScripts) {
    final scriptObjects = script.objects.values.toList()
      ..sort((a, b) => a.pos.offset.compareTo(b.pos.offset));
    for (final obj in scriptObjects) {
      objectByKey[(script.scriptNumber, obj.pos.offset)] = obj;
      final name = _objectName(segManager, obj);
      objects.add(
        SciIndexedObject(
          name: name,
          scriptNumber: script.scriptNumber,
          offset: obj.pos.offset,
          className: _resolveClassName(segManager, obj.species),
          isClass: obj.isClass,
        ),
      );
      final methodEntries = obj.methods.entries.toList()
        ..sort((a, b) => a.value.compareTo(b.value));
      for (final m in methodEntries) {
        final selectorName = selectors.getSelectorName(m.key);
        implementationsBySelector.putIfAbsent(selectorName, () => []).add((
          ownerName: name,
          scriptNumber: script.scriptNumber,
          offset: m.value,
          isClass: obj.isClass,
        ));
      }
    }
  }
  for (final list in implementationsBySelector.values) {
    list.sort((a, b) {
      final byScript = a.scriptNumber.compareTo(b.scriptNumber);
      if (byScript != 0) return byScript;
      final byOffset = a.offset.compareTo(b.offset);
      if (byOffset != 0) return byOffset;
      return a.ownerName.compareTo(b.ownerName);
    });
  }
  for (final list in referencesBySelector.values) {
    list.sort((a, b) {
      final byScript = a.scriptNumber.compareTo(b.scriptNumber);
      return byScript != 0 ? byScript : a.address.compareTo(b.address);
    });
  }

  // ---- Rooms ----
  // Room class names: 'Room'/'Rm' plus every class whose superclass
  // chain (walked over the indexed classes, cycle-guarded) reaches one.
  final superOf = <String, String?>{};
  for (final c in classes) {
    superOf.putIfAbsent(c.name, () => c.superClassName);
  }
  bool reachesRoomClass(String className) {
    final seen = <String>{};
    var current = className;
    while (seen.add(current)) {
      if (current == 'Room' || current == 'Rm') return true;
      final next = superOf[current];
      if (next == null) return false;
      current = next;
    }
    return false;
  }

  final roomClassNames = <String>{
    for (final c in classes)
      if (reachesRoomClass(c.name)) c.name,
  };

  int? roomProp(SciObject obj, String selectorName, {bool zeroIsNull = false}) {
    final selectorId = selectors.findSelector(selectorName);
    if (selectorId == null) return null;
    if (obj.locateVarSelector(segManager, selectorId) < 0) return null;
    final value = obj.getProp(segManager, selectorId).toUint16();
    // 0xFFFF is the null register getProp returns when the located
    // index falls outside the instance's variable list.
    if (value == 0xFFFF) return null;
    if (zeroIsNull && value == 0) return null;
    return value;
  }

  final roomScriptNumbers = <int>{
    for (final indexed in objects)
      if (!indexed.isClass &&
          indexed.className != null &&
          roomClassNames.contains(indexed.className))
        indexed.scriptNumber,
  };
  List<int> newRoomTargetsFor(int scriptNumber) {
    final raw = rawNewRoomTargetsByScript[scriptNumber];
    if (raw == null) return const [];
    final targets =
        raw
            .where((t) => t != scriptNumber && roomScriptNumbers.contains(t))
            .toList()
          ..sort();
    return List<int>.unmodifiable(targets);
  }

  final rooms = <SciIndexedRoom>[];
  for (final indexed in objects) {
    if (indexed.isClass) continue;
    final className = indexed.className;
    if (className == null || !roomClassNames.contains(className)) continue;
    final obj = objectByKey[(indexed.scriptNumber, indexed.offset)];
    if (obj == null) continue;
    rooms.add(
      SciIndexedRoom(
        name: indexed.name,
        scriptNumber: indexed.scriptNumber,
        objectOffset: indexed.offset,
        className: className,
        picture: roomProp(obj, 'picture', zeroIsNull: true),
        style: roomProp(obj, 'style'),
        horizon: roomProp(obj, 'horizon'),
        north: roomProp(obj, 'north', zeroIsNull: true),
        east: roomProp(obj, 'east', zeroIsNull: true),
        south: roomProp(obj, 'south', zeroIsNull: true),
        west: roomProp(obj, 'west', zeroIsNull: true),
        newRoomTargets: newRoomTargetsFor(indexed.scriptNumber),
      ),
    );
  }
  rooms.sort((a, b) {
    final byScript = a.scriptNumber.compareTo(b.scriptNumber);
    return byScript != 0 ? byScript : a.objectOffset.compareTo(b.objectOffset);
  });

  // ---- Said phrases (parser vocab like SciGameEngine) ----
  final saidPhrasesByScript = <int, List<String>>{};
  SciVocab? parserVocab;
  try {
    if (vol.hasResource(SciResourceType.vocab, 0)) {
      parserVocab = SciVocab()
        ..loadVocab000(vol.getResource(SciResourceType.vocab, 0));
    } else if (vol.hasResource(SciResourceType.vocab, 900)) {
      final vocab = SciVocab()
        ..loadVocab900(vol.getResource(SciResourceType.vocab, 900));
      if (!vocab.isEmpty) parserVocab = vocab;
    }
  } catch (_) {
    parserVocab = null;
  }
  if (parserVocab != null) {
    for (final script in loadedScripts) {
      if (script.saidSpecs.isEmpty) continue;
      try {
        final phrases = extractSciCandidatePhrases(
          script.saidSpecs.values,
          parserVocab,
        );
        if (phrases.isNotEmpty) {
          saidPhrasesByScript[script.scriptNumber] = phrases;
        }
      } catch (_) {}
    }
  }

  return SciCodeIndex(
    classes: classes,
    objects: objects,
    classesByName: classesByName,
    implementationsBySelector: implementationsBySelector,
    referencesBySelector: referencesBySelector,
    scriptsParsed: scriptsParsed,
    scriptsFailed: scriptsFailed,
    rooms: rooms,
    saidPhrasesByScript: saidPhrasesByScript,
  );
}
