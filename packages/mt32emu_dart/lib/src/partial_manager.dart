// Copyright (C) 2003, 2004, 2005, 2006, 2008, 2009 Dean Beeler, Jerome Fisher
// Copyright (C) 2011-2026 Dean Beeler, Jerome Fisher, Sergey V. Mikayev
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Lesser General Public License as published by
// the Free Software Foundation, either version 2.1 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU Lesser General Public License for more details.
//
// You should have received a copy of the GNU Lesser General Public License
// along with this program.  If not, see <http://www.gnu.org/licenses/>.
//
// Pure-Dart port of PartialManager.cpp from munt libmt32emu 2.8.4.
// printDebug calls are omitted (monitor macros are 0 upstream).

import 'dart:typed_data';

import 'enumerations.dart';
import 'part.dart';
import 'partial.dart';
import 'partial_context.dart';
import 'poly.dart';

/// Port of `PartialManager`.
class PartialManager {
  final SynthContext synth;
  final List<Part> parts;
  final List<Poly?> freePolys;
  final List<Partial> partialTable;

  // Bit8u[9] upstream: values are truncated to 8 bits on store.
  final Uint8List _numReservedPartialsForPart = Uint8List(9);

  // Bit32u upstream: Dart int is 64-bit; counts here stay small and
  // non-negative, so no masking is needed.
  int firstFreePolyIndex = 0;

  // Holds indices of inactive Partials in the Partial table.
  final Int32List inactivePartials;

  // Bit32u upstream (see firstFreePolyIndex).
  int inactivePartialCount;

  PartialManager(this.synth)
    : parts = synth.parts,
      inactivePartialCount = synth.getPartialCount(),
      partialTable = <Partial>[],
      inactivePartials = Int32List(synth.getPartialCount()),
      freePolys = List<Poly?>.filled(synth.getPartialCount(), null) {
    for (var i = 0; i < synth.getPartialCount(); i++) {
      partialTable.add(Partial(synth, i));
      inactivePartials[i] = inactivePartialCount - i - 1;
      freePolys[i] = Poly();
    }
  }

  void clearAlreadyOutputed() {
    for (var i = 0; i < synth.getPartialCount(); i++) {
      partialTable[i].alreadyOutputed = false;
    }
  }

  bool shouldReverb(int i) {
    return partialTable[i].shouldReverb();
  }

  bool produceOutput(
    int i,
    Int16List leftBuf,
    Int16List rightBuf,
    int bufferLength,
  ) {
    return partialTable[i].produceOutput(leftBuf, rightBuf, bufferLength);
  }

  bool produceOutputFloat(
    int i,
    Float32List leftBuf,
    Float32List rightBuf,
    int bufferLength,
  ) {
    return partialTable[i].produceOutputFloat(leftBuf, rightBuf, bufferLength);
  }

  void deactivateAll() {
    for (var i = 0; i < synth.getPartialCount(); i++) {
      partialTable[i].deactivate();
    }
  }

  int setReserve(Uint8List rset) {
    var pr = 0;
    for (var x = 0; x <= 8; x++) {
      // Bit8u store upstream: mask to 8 bits.
      _numReservedPartialsForPart[x] = rset[x] & 0xFF;
      pr += rset[x];
    }
    return pr;
  }

  Partial? allocPartial(int partNum) {
    if (inactivePartialCount > 0) {
      inactivePartialCount--;
      final partial = partialTable[inactivePartials[inactivePartialCount]];
      partial.activate(partNum);
      return partial;
    }
    // Upstream printDebug dump omitted (monitor macros are 0).
    return null;
  }

  int getFreePartialCount() {
    return inactivePartialCount;
  }

  // This function is solely used to gather data for debug output at the moment.
  List<int> getPerPartPartialUsage() {
    final perPartPartialUsage = List<int>.filled(9, 0);
    for (var i = 0; i < synth.getPartialCount(); i++) {
      if (partialTable[i].isActive()) {
        perPartPartialUsage[partialTable[i].getOwnerPart()]++;
      }
    }
    return perPartPartialUsage;
  }

  Poly? getAbortingPoly() {
    return synth.abortingPoly;
  }

  // Finds the lowest-priority part that is exceeding its reserved partial allocation and has a poly
  // in POLY_Releasing, then kills its first releasing poly.
  // Parts with higher priority than minPart are not checked.
  // Assumes that getFreePartials() has been called to make numReservedPartialsForPart up-to-date.
  bool _abortFirstReleasingPolyWhereReserveExceeded(int minPart) {
    if (minPart == 8) {
      // Rhythm is highest priority
      minPart = -1;
    }
    for (var partNum = 7; partNum >= minPart; partNum--) {
      final usePartNum = partNum == -1 ? 8 : partNum;
      if (parts[usePartNum].getActivePartialCount() >
          _numReservedPartialsForPart[usePartNum]) {
        // This part has exceeded its reserved partial count.
        // If it has any releasing polys, kill its first one and we're done.
        if (parts[usePartNum].abortFirstPolyInState(PolyState.releasing)) {
          return true;
        }
      }
    }
    return false;
  }

  // Finds the lowest-priority part that is exceeding its reserved partial allocation and has a poly, then kills
  // its first poly in POLY_Held - or failing that, its first poly in any state.
  // Parts with higher priority than minPart are not checked.
  // Assumes that getFreePartials() has been called to make numReservedPartialsForPart up-to-date.
  bool _abortFirstPolyPreferHeldWhereReserveExceeded(int minPart) {
    if (minPart == 8) {
      // Rhythm is highest priority
      minPart = -1;
    }
    for (var partNum = 7; partNum >= minPart; partNum--) {
      final usePartNum = partNum == -1 ? 8 : partNum;
      if (parts[usePartNum].getActivePartialCount() >
          _numReservedPartialsForPart[usePartNum]) {
        // This part has exceeded its reserved partial count.
        // If it has any polys, kill its first (preferably held) one and we're done.
        if (parts[usePartNum].abortFirstPolyPreferHeld()) {
          return true;
        }
      }
    }
    return false;
  }

  bool _abortFirstPolyPreferReleasingThenHeldWhereReserveExceeded(
    int minPartNum,
  ) {
    for (
      var candidatePartNum = 7;
      candidatePartNum >= minPartNum;
      candidatePartNum--
    ) {
      if (parts[candidatePartNum].getActivePartialCount() >
          _numReservedPartialsForPart[candidatePartNum]) {
        return _abortFirstPolyOnPartPreferReleasingThenHeld(candidatePartNum);
      }
    }
    return false;
  }

  bool _abortFirstPolyOnPartPreferReleasingThenHeld(int partNum) {
    if (parts[partNum].abortFirstPolyInState(PolyState.releasing)) {
      return true;
    }
    return parts[partNum].abortFirstPolyPreferHeld();
  }

  bool freePartials(int needed, int partNum) {
    // NOTE: Currently, we don't consider peculiarities of partial allocation when a timbre involves structures with ring modulation.

    if (synth.controlROMFeatures.newGenNoteCancellation) {
      return _freePartialsNewGen(needed, partNum);
    }

    while (!synth.isAbortingPoly() && getFreePartialCount() < needed) {
      if (parts[partNum].getActiveNonReleasingPartialCount() + needed >
          _numReservedPartialsForPart[partNum]) {
        // If priority is given to earlier polys, there's nothing we can do.
        if ((parts[partNum].getPatchTemp().patch.assignMode & 1) != 0) {
          return false;
        }

        if (needed <= _numReservedPartialsForPart[partNum]) {
          // No more partials needed than reserved for this part, only attempt to free partials on the same part.
          _abortFirstPolyOnPartPreferReleasingThenHeld(partNum);
          continue;
        }

        // More partials desired than reserved, try to borrow some from parts with lesser priority.
        // NOTE: there's a bug here in the old-gen program, so that the device exhibits undefined behaviour when trying to play
        // a note on the rhythm part beyond the reserve while none of the voice parts has exceeded their reserve.
        // We don't emulate this here, assuming that the intention was to traverse all voice parts, then check the rhythm part.
        if (_abortFirstPolyPreferReleasingThenHeldWhereReserveExceeded(
          partNum < 8 ? partNum : 0,
        )) {
          continue;
        }

        // At this point, old-gen devices try to borrow partials from the rhythm part if it's exceeding the reservation.
        if (parts[8].getActivePartialCount() > _numReservedPartialsForPart[8] &&
            _abortFirstPolyOnPartPreferReleasingThenHeld(8)) {
          continue;
        }

        // Alas, this one will be muted.
        return false;
      }

      // OK, we're not going to exceed the reserve. Reclaim our partials from other parts starting from 7 to 0.
      if (_abortFirstPolyPreferReleasingThenHeldWhereReserveExceeded(0)) {
        continue;
      }

      // Now try the rhythm part.
      if (parts[8].getActivePartialCount() > _numReservedPartialsForPart[8] &&
          _abortFirstPolyOnPartPreferReleasingThenHeld(8)) {
        continue;
      }

      // Lastly, try to silence a poly on this part.
      if (_abortFirstPolyOnPartPreferReleasingThenHeld(partNum)) continue;

      // Fair enough, there's no room for it.
      return false;
    }
    return true;
  }

  bool _freePartialsNewGen(int needed, int partNum) {
    // CONFIRMED: Barring bugs, this matches the real LAPC-I according to information from Mok.

    // BUG: There's a bug in the LAPC-I implementation:
    // When allocating for rhythm part, or when allocating for a part that is using fewer partials than it has reserved,
    // held and playing polys on the rhythm part can potentially be aborted before releasing polys on the rhythm part.
    // This bug isn't present on MT-32.
    // I consider this to be a bug because I think that playing polys should always have priority over held polys,
    // and held polys should always have priority over releasing polys.

    // NOTE: This code generally aborts polys in parts (according to certain conditions) in the following order:
    // 7, 6, 5, 4, 3, 2, 1, 0, 8 (rhythm)
    // (from lowest priority, meaning most likely to have polys aborted, to highest priority, meaning least likely)

    if (needed == 0) {
      return true;
    }

    if (getFreePartialCount() >= needed) {
      return true;
    }

    for (;;) {
      // Abort releasing polys in non-rhythm parts that have exceeded their partial reservation (working backwards from part 7)
      if (!_abortFirstReleasingPolyWhereReserveExceeded(0)) {
        break;
      }
      if (synth.isAbortingPoly() || getFreePartialCount() >= needed) {
        return true;
      }
    }

    if (parts[partNum].getActiveNonReleasingPartialCount() + needed >
        _numReservedPartialsForPart[partNum]) {
      // With the new partials we're freeing for, we would end up using more partials than we have reserved.
      if ((parts[partNum].getPatchTemp().patch.assignMode & 1) != 0) {
        // Priority is given to earlier polys, so just give up
        return false;
      }
      // Only abort held polys in the target part and parts that have a lower priority
      // (higher part number = lower priority, except for rhythm, which has the highest priority).
      for (;;) {
        if (!_abortFirstPolyPreferHeldWhereReserveExceeded(partNum)) {
          break;
        }
        if (synth.isAbortingPoly() || getFreePartialCount() >= needed) {
          return true;
        }
      }
      if (needed > _numReservedPartialsForPart[partNum]) {
        return false;
      }
    } else {
      // At this point, we're certain that we've reserved enough partials to play our poly.
      // Check all parts from lowest to highest priority to see whether they've exceeded their
      // reserve, and abort their polys until we have enough free partials or they're within
      // their reserve allocation.
      for (;;) {
        if (!_abortFirstPolyPreferHeldWhereReserveExceeded(-1)) {
          break;
        }
        if (synth.isAbortingPoly() || getFreePartialCount() >= needed) {
          return true;
        }
      }
    }

    // Abort polys in the target part until there are enough free partials for the new one
    for (;;) {
      if (!parts[partNum].abortFirstPolyPreferHeld()) {
        break;
      }
      if (synth.isAbortingPoly() || getFreePartialCount() >= needed) {
        return true;
      }
    }

    // Aww, not enough partials for you.
    return false;
  }

  // Upstream returns NULL for an out-of-range index; the Dart signature
  // is non-nullable, so an out-of-range index throws RangeError instead.
  Partial getPartial(int partialNum) {
    if (partialNum > synth.getPartialCount() - 1) {
      throw RangeError.range(
        partialNum,
        0,
        synth.getPartialCount() - 1,
        'partialNum',
      );
    }
    return partialTable[partialNum];
  }

  Poly? assignPolyToPart(Part part) {
    if (firstFreePolyIndex < synth.getPartialCount()) {
      final poly = freePolys[firstFreePolyIndex];
      freePolys[firstFreePolyIndex] = null;
      firstFreePolyIndex++;
      poly?.setPart(part);
      return poly;
    }
    return null;
  }

  void polyFreed(Poly poly) {
    if (firstFreePolyIndex == 0) {
      // Upstream printDebug dump omitted (monitor macros are 0).
    } else {
      firstFreePolyIndex--;
      freePolys[firstFreePolyIndex] = poly;
    }
    poly.setPart(null);
  }

  void partialDeactivated(int partialIndex) {
    if (inactivePartialCount < synth.getPartialCount()) {
      inactivePartials[inactivePartialCount++] = partialIndex;
      return;
    }
    // Upstream printDebug dump omitted (monitor macros are 0).
  }
}
