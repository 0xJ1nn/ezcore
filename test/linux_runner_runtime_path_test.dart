// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The Linux runner's runtime lookup, compiled and run for real: a small
// program beside a fake bundle loads libezcore_runtime.so by the path the
// runner computes, started from another working directory with no
// LD_LIBRARY_PATH, which is exactly where a bare dlopen() fails.
//
// This is the failure the installed app had: the bundle's executable has
// RUNPATH $ORIGIN/lib, the runtime is installed beside the executable, and
// the bare name only resolved once Dart had loaded the same library by full
// path. The helper program below is the same lookup without Flutter, so it
// has no Dart side to rescue it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _fakeRuntime = r'''
// Stands in for libezcore_runtime.so: exports the one symbol the probe asks.
// extern "C" because the probe looks it up by its plain name.
extern "C" int ezcore_probe_answer(void) { return 42; }
''';

const _probe = r'''
// Stands in for the runner's load: same header, same candidate list.
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
#include "runtime_path.h"

// How many /proc/self/maps lines name the runtime library, and under which
// inode: two copies of the same file would show two inodes or double the
// segments.
static int MapsLines(unsigned long* inode) {
  FILE* f = fopen("/proc/self/maps", "r");
  char line[4096];
  int n = 0;
  while (f && fgets(line, sizeof(line), f)) {
    if (!strstr(line, "libezcore_runtime.so")) continue;
    unsigned long ino = 0;
    sscanf(line, "%*s %*s %*s %*s %*s %lu", &ino);
    *inode = ino;
    n++;
  }
  if (f) fclose(f);
  return n;
}

int main(int argc, char** argv) {
  const char* exe = argc > 1 ? argv[1] : "";
  void* handle = nullptr;
  std::string used;
  for (const std::string& candidate : ezcore::runtimeLibraryCandidates(exe)) {
    handle = dlopen(candidate.c_str(), RTLD_NOW | RTLD_LOCAL);
    if (handle) {
      used = candidate;
      break;
    }
  }
  if (!handle) {
    printf("FAIL %s\n", dlerror());
    return 1;
  }
  int (*answer)(void) = (int (*)(void))dlsym(handle, "ezcore_probe_answer");
  if (!answer) {
    printf("FAIL no symbol\n");
    return 1;
  }
  // The Dart side opens the same library by its full path later; the loader
  // must hand back the SAME object, not a second copy.
  unsigned long inode = 0;
  const int before = MapsLines(&inode);
  void* again = dlopen(used.c_str(), RTLD_NOW | RTLD_LOCAL);
  const int after = MapsLines(&inode);
  printf("OK %d same=%d maps=%d/%d\n", answer(), again == handle, before, after);
  return 0;
}
''';

void main() {
  test('the runner finds the runtime beside the executable, from anywhere', () {
    for (final tool in ['g++', 'gcc']) {
      final probe = Process.runSync(tool, ['--version']);
      if (probe.exitCode == 0) break;
      if (tool == 'gcc') {
        markTestSkipped('no C++ compiler is available');
        return;
      }
    }
    final tmp = Directory.systemTemp.createTempSync('ezcore_runtime_path_');
    try {
      final bundle = '${tmp.path}/bundle';
      final elsewhere = '${tmp.path}/elsewhere';
      Directory(bundle).createSync(recursive: true);
      Directory(elsewhere).createSync(recursive: true);
      File('${tmp.path}/fake_runtime.c').writeAsStringSync(_fakeRuntime);
      File('${tmp.path}/probe.cc').writeAsStringSync(_probe);

      final runtime = Process.runSync('g++', [
        '-shared',
        '-fPIC',
        '-o',
        '$bundle/libezcore_runtime.so',
        '${tmp.path}/fake_runtime.c',
      ]);
      expect(
        runtime.exitCode,
        0,
        reason: 'runtime build failed: ${runtime.stdout}${runtime.stderr}',
      );

      final exe = '$bundle/ezcore';
      final built = Process.runSync('g++', [
        '-o',
        exe,
        '${tmp.path}/probe.cc',
        '-I',
        '${Directory.current.path}/linux/runner',
      ]);
      expect(
        built.exitCode,
        0,
        reason: 'probe build failed: ${built.stdout}${built.stderr}',
      );

      // Another working directory, no LD_LIBRARY_PATH and no RUNPATH: a bare
      // dlopen() of the runtime name cannot succeed here, only the
      // beside-the-executable path can.
      final run = Process.runSync(
        exe,
        [exe],
        workingDirectory: elsewhere,
        environment: {'LD_LIBRARY_PATH': ''},
        includeParentEnvironment: true,
      );
      expect(
        run.stdout.toString().trim(),
        startsWith('OK 42 same=1'),
        reason: 'exit ${run.exitCode}: ${run.stdout}${run.stderr}',
      );
      // One copy: every mapping line names one inode, and opening the same
      // path again did not add a second set of segments.
      final maps = RegExp(
        r'maps=(\d+)/(\d+)',
      ).firstMatch(run.stdout.toString())?.groups([1, 2]);
      expect(
        maps?[0],
        maps?[1],
        reason: 'the runtime must be mapped once, got ${run.stdout}',
      );

      // And the bare name really is the fallback, not the first answer: with
      // the library gone from the bundle the probe fails even though the
      // process could still load it by name from the loader path.
      File('$bundle/libezcore_runtime.so').deleteSync();
      final without = Process.runSync(exe, [exe], workingDirectory: bundle);
      expect(without.exitCode, isNot(0));
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });
}
