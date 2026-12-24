// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// iOS runs native code only from inside the signed app. A core copied to the
// app's data folder does not load there, so the app must use the shipped one.

import 'dart:io';

import 'package:ezcore/services/core_discovery.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('ezcore-ios'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('an iPhone plays the core inside the app, whatever its signature did '
      'to the bytes', () async {
    final core = File(
      '${dir.path}/advancebit_libretro.framework/advancebit_libretro'
      '${Platform.isMacOS
          ? '.dylib'
          : Platform.isWindows
          ? '.dll'
          : '.so'}',
    )..createSync(recursive: true);
    core.writeAsStringSync('signed bytes');
    // The app asks for the shipped file by its iOS name.
    File(
      '${core.parent.path}/advancebit_libretro.dylib',
    ).writeAsStringSync('signed bytes');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('ezcore/native'),
          (call) async => call.method == 'bundledCoresDir' ? dir.path : null,
        );
    AppState.runsCoresInApp = true;
    addTearDown(() => AppState.runsCoresInApp = Platform.isIOS);

    final state = AppState.ephemeral();
    addTearDown(state.dispose);
    await state.load();

    expect(state.coresInApp, dir.path);
    expect(state.coreRootPath, dir.path);
    final manifest = state.registry.catalog.singleWhere(
      (m) => m.id == 'advancebit',
    );
    expect(state.registry.isInstalled('advancebit'), isTrue);
    expect(
      await CoreDiscovery(Directory(state.coreRootPath!)).verifiedPath(manifest),
      core.absolute.path,
    );
  });

  test('the build phase packs and signs the runtime and every core', () async {
    final app = Directory('${dir.path}/out/Runner.app')
      ..createSync(recursive: true);
    void put(String path) => File('${dir.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync('library');
    put('native/cores-ios-arm64/advancebit/advancebit_libretro.dylib');
    put('runtime/build-ios/libezcore_runtime.dylib');
    put('scripts/ios_size_budget.py');
    Directory('${dir.path}/ios').createSync();
    final tools = Directory('${dir.path}/bin')..createSync();
    final log = '${dir.path}/signed';
    File('${tools.path}/codesign').writeAsStringSync(
      '#!/bin/sh\necho "\$*" >> "$log"\n',
    );
    File('${dir.path}/scripts/ios_size_budget.py').writeAsStringSync('');
    Process.runSync('chmod', ['+x', '${tools.path}/codesign']);

    final result = Process.runSync(
      'bash',
      ['scripts/ios_copy_cores.sh'],
      environment: {
        'PATH': '${tools.path}:${Platform.environment['PATH']}',
        'SRCROOT': '${dir.path}/ios',
        'TARGET_BUILD_DIR': '${dir.path}/out',
        'UNLOCALIZED_RESOURCES_FOLDER_PATH': 'Runner.app',
        'CODE_SIGNING_ALLOWED': 'YES',
        'EXPANDED_CODE_SIGN_IDENTITY': 'IDENTITY',
      },
    );
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');

    final frameworks = '${app.path}/Frameworks';
    final wanted = [
      'ezcore_runtime.framework/libezcore_runtime.dylib',
      'advancebit_libretro.framework/advancebit_libretro.dylib',
    ];
    final signed = File(log).readAsLinesSync();
    expect(signed, hasLength(wanted.length));
    for (final (i, library) in wanted.indexed) {
      expect(File('$frameworks/$library').existsSync(), isTrue);
      expect(signed[i], contains('--sign IDENTITY'));
      expect(signed[i], endsWith('/Frameworks/${library.split('/').first}'));
    }
    expect(
      File('ios/Runner/AppDelegate.swift').readAsStringSync(),
      contains('/Frameworks/${wanted.first}'),
      reason: 'the app must look where the build phase puts the runtime',
    );
  }, skip: Platform.isWindows ? 'needs bash' : false);
}
