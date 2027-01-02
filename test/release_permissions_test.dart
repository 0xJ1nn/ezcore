// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The release builds' network and folder grants are the difference between an
// app that can look up a cover, download a core or check for an update and one
// where every such request silently fails, so they are checked on every host:
// the XML files are read directly (no Android or Apple toolchain needed) and
// the places that make a request are named so a removed permission cannot pass
// while nothing uses the network.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

Directory _packageRoot() {
  var dir = Directory.current;
  while (true) {
    if (File('${dir.path}${Platform.pathSeparator}pubspec.yaml').existsSync()) {
      return dir;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) {
      fail('no pubspec.yaml above ${Directory.current.path}');
    }
    dir = parent;
  }
}

void main() {
  final root = _packageRoot().path;

  group('Android release manifest', () {
    File manifest(String variant) =>
        File('$root/android/app/src/$variant/AndroidManifest.xml');

    test('asks for the INTERNET permission', () {
      final main = manifest('main');
      expect(main.existsSync(), isTrue);
      expect(main.readAsStringSync(),
          contains('android.permission.INTERNET'),
          reason: 'without it every HTTP request fails in a release build');
    });

    test('no longer claims the app uses no network', () {
      final text = manifest('main').readAsStringSync();
      expect(text, isNot(contains('No storage or')),
          reason: 'the comment said no network permission is used');
      expect(text, isNot(contains('network permissions')));
    });

    test('debug and profile keep theirs for hot reload', () {
      for (final variant in <String>['debug', 'profile']) {
        expect(manifest(variant).readAsStringSync(),
            contains('android.permission.INTERNET'));
      }
    });

    test('the network is really used, in code', () {
      // The reason the permission is needed at all: name the callers so this
      // test fails if they vanish rather than keeping a permission alive.
      final users = <String>[
        'lib/services/art_fetcher.dart', // cover lookups (opt-in)
        'lib/services/core_downloader.dart', // core downloads
        'lib/update/update_checker.dart', // update check on desktop
      ];
      for (final path in users) {
        expect(File('$root/$path').readAsStringSync(), contains('HttpClient'),
            reason: '$path is why the app needs the network');
      }
    });
  });

  group('macOS release entitlements', () {
    final file = File('$root/macos/Runner/Release.entitlements');
    late final String text;
    setUpAll(() => text = file.readAsStringSync());

    bool granted(String key) {
      final at = text.indexOf('<key>$key</key>');
      if (at < 0) return false;
      return text.substring(at).split('\n')[1].trim() == '<true/>';
    }

    test('the sandbox is on and the app may open network connections', () {
      expect(granted('com.apple.security.app-sandbox'), isTrue);
      expect(granted('com.apple.security.network.client'), isTrue,
          reason: 'without it every request is refused in a release build');
    });

    test('the debug build keeps its server and client network grants', () {
      final debug = File('$root/macos/Runner/DebugProfile.entitlements')
          .readAsStringSync();
      expect(debug, contains('com.apple.security.network.server'));
      expect(debug, contains('com.apple.security.network.client'));
    });

    test('a recompiler core may write executable pages', () {
      // Nine bundled cores run a dynarec on macOS; under the hardened
      // runtime the JIT is refused without this grant.
      expect(granted('com.apple.security.cs.allow-jit'), isTrue,
          reason: 'dynarec cores need a JIT in the release build too');
      expect(text, isNot(contains('disable-library-validation')),
          reason: 'the cores are signed by us; validation must stay on');
    });

    test('files are granted read-write, as the code needs', () {
      expect(granted('com.apple.security.files.user-selected.read-write'),
          isTrue,
          reason: 'exporting a cheat file writes into the picked location');
      expect(
          granted('com.apple.security.files.user-selected.read-only'), isFalse,
          reason: 'read-only and read-write together is the old grant left in');
      expect(granted('com.apple.security.files.bookmarks.app-scope'), isTrue);
    });
  });
}
