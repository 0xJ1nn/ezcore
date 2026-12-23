// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The Apple and Android controller bridges are Swift and Kotlin, which this
// host cannot compile. These checks hold the contract that the runners, the
// Dart vocabulary and the shared sources must agree on: one shared Swift
// source compiled into both Apple targets, the axis sign GameController
// reports inverted, axis and port payloads sent, per-pad disconnect, and the
// Android trigger axes and per-pad state. They do not claim a build or a
// connected pad.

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
  final swift = File('$root/apple/EzcoreGamepad.swift');
  final kotlin = File(
    '$root/android/app/src/main/kotlin/com/ezcore/app/GamepadMapping.kt',
  );
  final android = File(
    '$root/android/app/src/main/kotlin/com/ezcore/app/MainActivity.kt',
  );
  final iosEntry = File('$root/ios/Runner/AppDelegate.swift');
  final macosEntry = File('$root/macos/Runner/MainFlutterWindow.swift');

  group('Apple gamepad bridge', () {
    test('one shared Swift source holds the mapping', () {
      expect(
        swift.existsSync(),
        isTrue,
        reason: 'the gamepad bridge must be a single shared source',
      );
      final source = swift.readAsStringSync();
      expect(source, contains('class GamepadBridge'));
      // Small pure functions, as the mapping rules are read in one place.
      expect(source, contains('enum EzcoreGamepadMapping'));
    });

    test('stick Y is inverted: GameController reports up as positive', () {
      final source = swift.readAsStringSync();
      expect(
        source,
        contains('if y > stickThreshold { out.insert("up") }'),
        reason: 'positive Y from GameController is up',
      );
      expect(
        source,
        contains('out.insert("down")'),
        reason: 'negative Y is down',
      );
      expect(
        source,
        contains('[xName: Double(x), yName: Double(-y)]'),
        reason: 'the analog axis value must be down-positive too',
      );
    });

    test('axis and port are sent, like the Dart side reads them', () {
      final source = swift.readAsStringSync();
      expect(source, contains('"axis": axis'));
      expect(source, contains('"value": value'));
      // Both payloads carry the pad's port.
      expect(source, contains('"port": port'));
      // The names gamepad.dart accepts.
      for (final name in <String>['lx', 'ly', 'rx', 'ry']) {
        expect(source, contains('"$name"'));
      }
    });

    test('two controllers of the same model get different players', () {
      final source = swift.readAsStringSync();
      expect(source, contains('ports.port(for: id)'));
      expect(source, contains('[ObjectIdentifier: Int]'));
      expect(android.readAsStringSync(), contains('ports.portOf(deviceId)'));
      expect(kotlin.readAsStringSync(), contains('mutableMapOf<Int, Int>()'));
    });

    test('every pad is followed and a disconnect touches only that pad', () {
      final source = swift.readAsStringSync();
      expect(
        source,
        contains('for controller in GCController.controllers()'),
        reason: 'existing pads must all be attached at startup',
      );
      expect(
        source,
        contains('private var pads: [ObjectIdentifier: EzcorePadState]'),
      );
      expect(
        source,
        contains('func detach('),
        reason: 'a disconnect must release the lost pad, not everything',
      );
      // The held codes of the lost pad are released before its port is freed.
      final detach = source.substring(source.indexOf('private func detach('));
      final body = detach.substring(0, detach.indexOf('\n    }\n'));
      expect(
        body.indexOf('for code in state.held.sorted()'),
        lessThan(body.indexOf('ports.release(id)')),
        reason: 'release the pad\'s held codes before freeing its port',
      );
    });

    test('both Xcode targets compile the shared source', () {
      for (final project in <File>[
        File('$root/ios/Runner.xcodeproj/project.pbxproj'),
        File('$root/macos/Runner.xcodeproj/project.pbxproj'),
      ]) {
        expect(project.existsSync(), isTrue);
        final pbx = project.readAsStringSync();
        expect(
          pbx,
          contains('EzcoreGamepad.swift in Sources'),
          reason: '${project.path} must compile the shared source',
        );
        expect(
          pbx,
          contains('../apple/EzcoreGamepad.swift'),
          reason: '${project.path} must point at the one shared file',
        );
      }
    });

    test('the two runner copies are gone', () {
      for (final entry in <File>[iosEntry, macosEntry]) {
        final source = entry.readAsStringSync();
        expect(
          source,
          isNot(contains('class GamepadBridge')),
          reason: '${entry.path} must use the shared bridge, not its own',
        );
        expect(
          source,
          contains('GamepadBridge('),
          reason: '${entry.path} must still install the bridge',
        );
      }
    });

    test('method names match what gamepad.dart handles', () {
      final source = swift.readAsStringSync();
      final dart = File('$root/lib/services/gamepad.dart').readAsStringSync();
      for (final method in <String>['button', 'axis', 'connection']) {
        expect(
          dart,
          contains("case '$method':"),
          reason: 'gamepad.dart must handle $method',
        );
        expect(
          source,
          contains('invokeMethod("$method"'),
          reason: 'the Swift bridge must send $method',
        );
      }
    });
  });

  group('Android gamepad mapping', () {
    test('the pure mapping has no Android import', () {
      expect(kotlin.existsSync(), isTrue);
      final source = kotlin.readAsStringSync();
      expect(
        source,
        isNot(contains('import android.')),
        reason: 'the mapping must stay testable without a device',
      );
      expect(source, contains('object GamepadMapping'));
      expect(source, contains('class PadPorts'));
    });

    test('stick Y is down-positive, as Android reports it', () {
      final source = kotlin.readAsStringSync();
      expect(
        source,
        contains('"ly", "ry" -> setOfNotNull(direction(value, "down", "up"))'),
      );
      expect(
        source,
        contains(
          '"lx", "rx" -> setOfNotNull(direction(value, "right", "left"))',
        ),
      );
    });

    test('trigger codes read every analog trigger axis', () {
      final source = android.readAsStringSync();
      for (final axis in <String>[
        'AXIS_LTRIGGER',
        'AXIS_RTRIGGER',
        'AXIS_BRAKE',
        'AXIS_GAS',
      ]) {
        expect(source, contains('MotionEvent.$axis'));
      }
      expect(source, contains('GamepadMapping.triggerCodes('));
    });

    test('axis and port are sent', () {
      final source = android.readAsStringSync();
      expect(source, contains('"axis" to name'));
      expect(source, contains('"value" to normalized'));
      expect(source, contains('"port" to pad.port'));
    });

    test('one pad leaving releases only its codes', () {
      final source = android.readAsStringSync();
      expect(source, contains('private fun dropPad(deviceId: Int)'));
      expect(
        source,
        isNot(contains('padConnected')),
        reason: 'a single global flag cleared every pad',
      );
      expect(
        source,
        isNot(contains('stickHeld')),
        reason: 'one held set was shared by every pad',
      );
      final drop = source.substring(source.indexOf('private fun dropPad('));
      final body = drop.substring(0, drop.indexOf('\n    }\n'));
      expect(body, contains('ports.release(deviceId)'));
      expect(
        body.indexOf('"pressed" to false'),
        lessThan(body.indexOf('ports.release(deviceId)')),
        reason: 'release the lost pad\'s codes before freeing its port',
      );
    });
  });
}
