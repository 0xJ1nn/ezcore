// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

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

  group('iOS launch screen', () {
    test('LaunchImage assets match the exported in-app lockup scales', () {
      const pairs = <String, String>{
        'ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage.png':
            'assets/branding/inapp/lockup.png',
        'ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage@2x.png':
            'assets/branding/inapp/2.0x/lockup.png',
        'ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage@3x.png':
            'assets/branding/inapp/3.0x/lockup.png',
      };
      for (final entry in pairs.entries) {
        final launchFile = File('$root/${entry.key}');
        final sourceFile = File('$root/${entry.value}');
        expect(launchFile.existsSync(), isTrue, reason: 'missing ${entry.key}');
        expect(sourceFile.existsSync(), isTrue, reason: 'missing ${entry.value}');
        final launchBytes = launchFile.readAsBytesSync();
        expect(launchBytes.length, greaterThan(1000),
            reason: '${entry.key} must not be Flutter\'s 1x1 placeholder');
        expect(launchBytes, equals(sourceFile.readAsBytesSync()),
            reason: '${entry.key} must stay identical to ${entry.value}');
      }
    });

    test('LaunchScreen storyboard uses the Orbit dark backdrop and 1x lockup size',
        () {
      final storyboard =
          File('$root/ios/Runner/Base.lproj/LaunchScreen.storyboard');
      expect(storyboard.existsSync(), isTrue);
      final xml = storyboard.readAsStringSync();
      expect(xml, contains('red="0.023529411764705882"'));
      expect(xml, contains('green="0.043137254901960784"'));
      expect(xml, contains('blue="0.0784313725490196"'));
      expect(xml, isNot(contains('red="1" green="1" blue="1"')));
      expect(xml, contains('<image name="LaunchImage" width="211" height="34"/>'));
    });
  });
}
