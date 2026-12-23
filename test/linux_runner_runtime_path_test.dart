// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The Linux runner loads the runtime from beside the program, wherever the
// program is started from. A small program with the runner's own lookup runs
// beside a stand-in library.
@TestOn('linux')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _program = r'''
#include <dlfcn.h>
#include <stdio.h>
#include "runtime_path.h"

int main(int argc, char** argv) {
  for (const std::string& path : ezcore::runtimeLibraryCandidates(argv[1])) {
    if (dlopen(path.c_str(), RTLD_NOW | RTLD_LOCAL)) {
      printf("%s", path.c_str());
      return 0;
    }
  }
  fprintf(stderr, "%s", dlerror());
  return 1;
}
''';

void main() {
  test('the runtime beside the program is found from any folder', () {
    if (Process.runSync('sh', ['-c', 'command -v g++']).exitCode != 0) {
      markTestSkipped('g++ is not installed');
      return;
    }
    final root = Directory.systemTemp.createTempSync('ezcore_runtime_');
    addTearDown(() => root.deleteSync(recursive: true));
    final program = '${root.path}/ezcore';
    final library = '${root.path}/libezcore_runtime.so';
    void compile(String source, List<String> arguments) {
      final file = File('${root.path}/source.cc')..writeAsStringSync(source);
      final result = Process.runSync('g++', [file.path, ...arguments]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    }

    compile('extern "C" int answer() { return 42; }',
        ['-shared', '-fPIC', '-o', library]);
    compile(_program,
        ['-I', '${Directory.current.path}/linux/runner', '-o', program]);

    final found = Process.runSync(program, [program], workingDirectory: '/');
    expect(found.stdout, library, reason: '${found.stderr}');

    File(library).deleteSync();
    final missing = Process.runSync(program, [program], workingDirectory: '/');
    expect(missing.exitCode, 1);
    expect(missing.stderr, contains('libezcore_runtime.so'));
  });
}
