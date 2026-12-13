# mt32emu_dart

A pure-Dart port of [munt](https://github.com/munt/munt)'s
**libmt32emu** — emulation of the Roland MT-32, CM-32L, and LAPC-I
synthesiser modules — ported from the pinned munt 2.8.4 sources.

This is a derivative work of libmt32emu and is distributed under the
**GNU Lesser General Public License, version 2.1 or (at your option)
any later version** — see `LICENSE`. Original libmt32emu copyright:
Dean Beeler, Jerome Fisher, Sergey V. Mikayev, and contributors.
Per-file copyright notices from the upstream sources are retained in
the ported files.

ROM images (control + PCM) are **user-supplied**: this package never
bundles, downloads, or includes Roland ROM data in code or tests.

Design notes:

- Core depends only on `dart:math`/`dart:typed_data` — no Flutter,
  no `dart:io` (optional file-loading helpers, if any, live behind a
  separate export). ROMs enter as bytes.
- Native-rate rendering: 32,000 Hz stereo interleaved Int16.
- All state is per-instance; instances are independent and each
  instance must be used from a single isolate.
- Fidelity target is perceptual parity with upstream munt, gated by
  differential tests against the native library; Dart's `double`
  arithmetic vs upstream `float` makes sample-exact output
  unattainable.

See `doc/mt32_opl_dart_libraries_plan.md` in flutter_agigame for the
porting plan and phase gates.
