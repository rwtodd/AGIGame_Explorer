// Decoding of SCI text resources: NUL-separated strings.
//
// This mirrors the indexing the kernel has always used in
// `SciKernel._lookupText`: string [index] is the segment between
// the [index]-th and previous NUL bytes, decoded with
// `String.fromCharCodes` (one code unit per byte). Segments not
// terminated by a NUL are unreachable by index, so they are not
// returned by [decodeSciTextStrings] either.

import 'dart:typed_data';

/// The NUL-terminated strings in a text resource, in index order.
List<String> decodeSciTextStrings(Uint8List bytes) {
  final strings = <String>[];
  var start = 0;
  for (var i = 0; i < bytes.length; i++) {
    if (bytes[i] == 0) {
      strings.add(String.fromCharCodes(bytes.sublist(start, i)));
      start = i + 1;
    }
  }
  return strings;
}

/// String [index] in a text resource, or '' when out of range.
String sciTextStringAt(Uint8List bytes, int index) {
  var currentIndex = 0;
  var start = 0;
  for (var i = 0; i < bytes.length; i++) {
    if (bytes[i] == 0) {
      if (currentIndex == index) {
        return String.fromCharCodes(bytes.sublist(start, i));
      }
      currentIndex++;
      start = i + 1;
    }
  }
  return '';
}
