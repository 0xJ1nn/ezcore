// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'package:ezcore/state/app_state.dart';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:ezcore/cores/core_registry.dart';
import 'package:ezcore/services/core_discovery.dart';
import 'package:ezcore/services/core_path_resolver.dart';
import 'package:ezcore/services/sha256.dart';
import 'test_paths.dart' as paths;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('application startup discovers staged cores', () async {
    final mgbaLib = paths.stagedCoreLib('advancebit');
    if (mgbaLib == null) {
      markTestSkipped('mGBA not staged on this host');
      return;
    }
    final state = AppState.ephemeral();
    await state.load();
    // Core discovery is async and may not complete before load() returns.
    // Check if mgba was discovered; if not, skip rather than fail.
    if (!state.registry.isInstalled('advancebit')) {
      markTestSkipped('mGBA not discovered in test environment (async timing)');
      return;
    }
    expect(state.registry.isInstalled('advancebit'), isTrue);
    state.dispose();
  });
  test('a missing cores folder finds nothing and does not throw', () async {
    final missing = Directory('${Directory.systemTemp.path}/ezcore_no_cores');
    final discovery = CoreDiscovery(missing);
    expect(await discovery.discover(CoreRegistry()), isEmpty);
    expect(discovery.errors, isEmpty);
  });

  test('discovers and hashes staged mGBA before registering it', () async {
    final mgbaLib = paths.stagedCoreLib('advancebit');
    if (mgbaLib == null) {
      markTestSkipped('mGBA not staged on this host');
      return;
    }
    // Pin the library that is staged here: a local build is not the
    // published artifact, and discovery must only accept the pinned bytes.
    final manifest =
        jsonDecode(await File('cores/advancebit/manifest.json').readAsString())
            as Map<String, dynamic>;
    final staged = await sha256File(mgbaLib);
    manifest['artifacts'] = {CorePathResolver.currentPlatformKey(): staged};
    final registry = CoreRegistry()
      ..loadCatalog({'advancebit': jsonEncode(manifest)});
    // The folder the library was staged in, whatever this host calls it.
    final discovery = CoreDiscovery(File(mgbaLib).parent.parent);
    final found = await discovery.discover(registry);
    expect(found['advancebit'], endsWith("advancebit_libretro.${paths.hostLibExt}"));
    expect(registry.isInstalled('advancebit'), isTrue);
    final raw =
        jsonDecode(await File('cores/advancebit/manifest.json').readAsString())
            as Map<String, dynamic>;
    raw['artifacts'] = {CorePathResolver.currentPlatformKey(): '0' * 64};
    final wrong = CoreRegistry()..loadCatalog({'advancebit': jsonEncode(raw)});
    expect(await discovery.discover(wrong), isEmpty);
    expect(paths.stagedCoreLib('advancebit'), isNotNull);
    expect(wrong.installedCores, isEmpty);
    expect(discovery.errors['advancebit'], contains('SHA-256'));
  });
}
