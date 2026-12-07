// Mt32EmuLibrary search order (pure candidate list; no filesystem,
// no DynamicLibrary involved).

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/midi/mt32emu_ffi.dart';

void main() {
  group('Mt32EmuLibrary.candidatePaths', () {
    test('explicit path first, env second, bundle, repo, bare name last', () {
      final paths = Mt32EmuLibrary.candidatePaths(
        exeDir: '/Apps/MyApp.app/Contents/MacOS',
        currentDir: '/repo',
        libraryPath: '/opt/custom/libmt32emu.dylib',
        env: '/env/libmt32emu.dylib',
        libName: 'libmt32emu.dylib',
      );
      expect(paths, [
        '/opt/custom/libmt32emu.dylib',
        '/env/libmt32emu.dylib',
        '/Apps/MyApp.app/Contents/MacOS/../Frameworks/libmt32emu.dylib',
        '/Apps/MyApp.app/Contents/MacOS/../Resources/libmt32emu.dylib',
        '/Apps/MyApp.app/Contents/MacOS/libmt32emu.dylib',
        '/repo/build/mt32emu/libmt32emu.dylib',
        '/Apps/MyApp.app/Contents/MacOS/build/mt32emu/libmt32emu.dylib',
        '/Apps/MyApp.app/Contents/MacOS/../build/mt32emu/libmt32emu.dylib',
        'libmt32emu.dylib',
      ]);
    });

    test('empty explicit/env are skipped; packaged-app paths still present', () {
      final paths = Mt32EmuLibrary.candidatePaths(
        exeDir: '/Apps/MyApp.app/Contents/MacOS',
        currentDir: '/repo',
        libraryPath: '',
        env: '',
        libName: 'libmt32emu.dylib',
      );
      expect(paths.first, '/Apps/MyApp.app/Contents/MacOS/../Frameworks/libmt32emu.dylib');
      expect(paths.last, 'libmt32emu.dylib');
      expect(paths, isNot(contains('')));
    });

    test('explicit precedence is preserved over env overwrite', () {
      final paths = Mt32EmuLibrary.candidatePaths(
        exeDir: '/e',
        currentDir: '/c',
        libraryPath: '/explicit.dylib',
        env: '/env.dylib',
        libName: 'libmt32emu.dylib',
      );
      expect(paths[0], '/explicit.dylib');
      expect(paths[1], '/env.dylib');
    });
  });
}
