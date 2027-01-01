// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:ezcore/adapters/adapters.dart';
import 'package:flutter_test/flutter_test.dart';

LaunchRequest _request({
  PerGameConfig config = const PerGameConfig(),
  String? shaderPath,
}) => LaunchRequest(
  contentPath: '/games/starlight_drift.3ds',
  systemDir: '/user/firmware',
  saveDir: '/user/saves',
  configDir: '/ezcore/config/azahar',
  shaderPath: shaderPath,
  config: config,
);

void main() {
  group('command builders', () {
    test('builds azahar argv with declared flags', () {
      final argv = buildCommand(
        spec: azaharCommandSpec,
        executable: '/opt/azahar/azahar',
        request: _request(),
      );
      expect(argv.first, '/opt/azahar/azahar');
      expect(argv, contains('/games/starlight_drift.3ds'));
      expect(argv, contains('--config-path'));
      expect(argv, contains('/ezcore/config/azahar'));
      expect(argv, contains('--user-path'));
      expect(argv, contains('/user/firmware'));
      expect(argv, contains('--fullscreen'));
    });

    test('fullscreen flag is omitted when disabled', () {
      final argv = buildCommand(
        spec: azaharCommandSpec,
        executable: 'azahar',
        request: _request(config: const PerGameConfig(fullscreen: false)),
      );
      expect(argv.contains('--fullscreen'), isFalse);
    });

    test('shader flag is omitted when no shader is set', () {
      final argv = buildCommand(
        spec: azaharCommandSpec,
        executable: 'azahar',
        request: _request(),
      );
      expect(argv.contains('--shader'), isFalse);
    });

    test('shader flag is included when shader is provided and spec declares it', () {
      final spec = CommandSpec.fromJson({
        'tokens': ['{content}', '{shader}'],
        'shader_flag': '--shader',
      });
      final argv = buildCommand(
        spec: spec,
        executable: '/opt/custom/emu',
        request: _request(shaderPath: '/shaders/crt.glsl'),
      );
      expect(argv, [
        '/opt/custom/emu',
        '/games/starlight_drift.3ds',
        '--shader',
        '/shaders/crt.glsl',
      ]);
    });
  });
}
