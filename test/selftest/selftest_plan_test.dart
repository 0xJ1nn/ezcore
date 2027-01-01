// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'dart:io';

import 'package:ezcore/selftest/selftest_plan.dart';
import 'package:ezcore/selftest/selftest_runner.dart';
import 'package:ezcore/selftest/selftest_trigger.dart';
import 'package:ezcore/selftest/selftest_verdict.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _passingHarnessResult({
  String system = 'gb',
  String core = 'pocketbit',
  int frames = 180,
  bool stageReached = false,
}) =>
    <String, Object?>{
      'schema': 1,
      'system': system,
      'core': core,
      'verdict': 'PASS',
      'exit_code': 0,
      'frames': frames,
      'error': '',
      if (stageReached) 'stage_reached': true,
      'frame_checkpoints': [
        {'frame': 0, 'sha256': 'a' * 64, 'colours': 4},
        {'frame': 90, 'sha256': 'b' * 64, 'colours': 8},
      ],
      'checks': {
        'video_changes_after_input': 'PASS',
        'save_state_roundtrip': 'PASS',
      },
    };

void main() {
  group('real-content self-check plan parsing and validation', () {
    test('parses a minimal valid plan with sensible defaults', () {
      final plan = parseSelftestPlanJson(jsonEncode({
        'corePath': '/cores/pocketbit_libretro.so',
        'contentPath': '/roms/lanterns.gb',
        'frames': 120,
      }));

      expect(plan.name, 'lanterns');
      expect(plan.system, 'content');
      expect(plan.corePath, '/cores/pocketbit_libretro.so');
      expect(plan.contentPath, '/roms/lanterns.gb');
      expect(plan.frames, 120);
      expect(plan.highestClaim, SelftestClaim.boots);
      expect(plan.input, isEmpty);
      expect(plan.checks, isEmpty);
      expect(plan.outputPath, isNull);
    });

    test('parses a full plan with inputs, checks, claim ceiling and output path', () {
      final plan = parseSelftestPlanJson(jsonEncode({
        'name': 'lanterns-stage-1',
        'system': 'gb',
        'core': 'pocketbit',
        'corePath': '/cores/pocketbit_libretro.so',
        'contentPath': '/roms/lanterns.gb',
        'frames': 240,
        'highestClaim': 'plays',
        'systemDir': '/data/system',
        'saveDir': '/data/saves',
        'input': [
          {'at': 30, 'press': ['start'], 'hold': 6},
          {'at': 90, 'press': ['a', 'right']},
        ],
        'checks': {
          'video_changes_after_input': true,
          'save_state_roundtrip': true,
          'min_colours': 2,
        },
        'outputPath': '/out/verdict.json',
      }));

      expect(plan.name, 'lanterns-stage-1');
      expect(plan.system, 'gb');
      expect(plan.coreName, 'pocketbit');
      expect(plan.frames, 240);
      expect(plan.highestClaim, SelftestClaim.plays);
      expect(plan.systemDir, '/data/system');
      expect(plan.saveDir, '/data/saves');
      expect(plan.input, hasLength(2));
      expect(plan.input.first, {'at': 30, 'press': ['start'], 'hold': 6});
      expect(plan.input.last, {'at': 90, 'press': ['a', 'right'], 'hold': 1});
      expect(plan.checks['save_state_roundtrip'], isTrue);
      expect(plan.outputPath, '/out/verdict.json');
    });

    test('rejects non-object JSON and invalid syntax', () {
      expect(
        () => parseSelftestPlanJson('{not json'),
        throwsA(isA<SelftestPlanException>()),
      );
      expect(
        () => parseSelftestPlanJson('[]'),
        throwsA(isA<SelftestPlanException>()),
      );
    });

    test('rejects missing or invalid required fields', () {
      final invalidPlans = <String, Map<String, Object?>>{
        'missing corePath': {
          'contentPath': '/roms/lanterns.gb',
          'frames': 120,
        },
        'blank corePath': {
          'corePath': '   ',
          'contentPath': '/roms/lanterns.gb',
          'frames': 120,
        },
        'missing contentPath': {
          'corePath': '/cores/pocketbit_libretro.so',
          'frames': 120,
        },
        'missing frames': {
          'corePath': '/cores/pocketbit_libretro.so',
          'contentPath': '/roms/lanterns.gb',
        },
        'zero frames': {
          'corePath': '/cores/pocketbit_libretro.so',
          'contentPath': '/roms/lanterns.gb',
          'frames': 0,
        },
        'negative frames': {
          'corePath': '/cores/pocketbit_libretro.so',
          'contentPath': '/roms/lanterns.gb',
          'frames': -10,
        },
        'non-integer frames': {
          'corePath': '/cores/pocketbit_libretro.so',
          'contentPath': '/roms/lanterns.gb',
          'frames': '120',
        },
      };

      for (final entry in invalidPlans.entries) {
        expect(
          () => parseSelftestPlanJson(jsonEncode(entry.value)),
          throwsA(isA<SelftestPlanException>()),
          reason: entry.key,
        );
      }
    });

    test('rejects invalid optional fields', () {
      Map<String, Object?> base() => {
        'corePath': '/cores/pocketbit_libretro.so',
        'contentPath': '/roms/lanterns.gb',
        'frames': 120,
      };

      final invalidCases = <String, Map<String, Object?>>{
        'bad highestClaim': {...base(), 'highestClaim': 'fail'},
        'unknown highestClaim': {...base(), 'highestClaim': 'gold'},
        'input not a list': {...base(), 'input': 'start'},
        'input negative at': {
          ...base(),
          'input': [
            {'at': -1, 'press': ['a']},
          ],
        },
        'input empty press': {
          ...base(),
          'input': [
            {'at': 10, 'press': <String>[]},
          ],
        },
        'input non-positive hold': {
          ...base(),
          'input': [
            {'at': 10, 'press': ['a'], 'hold': 0},
          ],
        },
        'checks not a map': {...base(), 'checks': ['video']},
        'blank outputPath': {...base(), 'outputPath': ' '},
        'blank specPath': {...base(), 'specPath': ''},
      };

      for (final entry in invalidCases.entries) {
        expect(
          () => parseSelftestPlanJson(jsonEncode(entry.value)),
          throwsA(isA<SelftestPlanException>()),
          reason: entry.key,
        );
      }
    });
  });

  group('real-content self-check trigger', () {
    test('resolves EZCORE_SELFTEST_PLAN and --selftest-plan unless release', () {
      expect(
        requestedSelftestPlanFile(
          releaseMode: false,
          arguments: const ['--selftest-plan', '/tmp/plan.json'],
          environment: const {'EZCORE_SELFTEST_PLAN': '/env/plan.json'},
        ),
        '/tmp/plan.json',
      );
      expect(
        requestedSelftestPlanFile(
          releaseMode: false,
          environment: const {'EZCORE_SELFTEST_PLAN': '/env/plan.json'},
        ),
        '/env/plan.json',
      );
      expect(
        requestedSelftestPlanFile(
          releaseMode: true,
          arguments: const ['--selftest-plan', '/tmp/plan.json'],
          environment: const {'EZCORE_SELFTEST_PLAN': '/env/plan.json'},
          compileTime: '/ct/plan.json',
        ),
        isNull,
      );
    });
  });

  group('real-content self-check execution', () {
    late Directory work;
    late Directory sink;

    setUp(() {
      work = Directory.systemTemp.createTempSync('selftest-plan-');
      sink = Directory('${work.path}/sink')..createSync();
    });

    tearDown(() {
      if (work.existsSync()) work.deleteSync(recursive: true);
    });

    const runnable = SelftestHost(
      operatingSystem: 'linux',
      releaseMode: false,
      harnessPresent: true,
    );

    test('runs a plan JSON file, generates spec, grades boots and writes custom outputPath', () async {
      final outPath = '${work.path}/reports/lanterns-verdict.json';
      final planFile = File('${work.path}/plan.json')
        ..writeAsStringSync(jsonEncode({
          'name': 'lanterns-boot',
          'system': 'gb',
          'core': 'pocketbit',
          'corePath': '/cores/pocketbit_libretro.so',
          'contentPath': '/roms/lanterns.gb',
          'frames': 180,
          'input': [
            {'at': 20, 'press': ['start'], 'hold': 6},
          ],
          'checks': {
            'video_changes_after_input': true,
            'save_state_roundtrip': true,
          },
          'outputPath': outPath,
        }));

      final calls = <List<String>>[];
      Map<String, Object?>? capturedSpec;
      final runner = SelftestRunner(
        harnessDirectory: '/build',
        sinkDirectory: sink.path,
        host: runnable,
        processRunner: (executable, arguments, {workingDirectory}) async {
          calls.add([executable, ...arguments]);
          final specIndex = arguments.indexOf('--spec');
          expect(specIndex, greaterThanOrEqualTo(0));
          final specPath = arguments[specIndex + 1];
          capturedSpec = (jsonDecode(File(specPath).readAsStringSync()) as Map)
              .cast<String, Object?>();
          return ProcessResult(0, 0, jsonEncode(_passingHarnessResult()), '');
        },
      );

      final verdict = await runner.runPlanFile(planFile.path);

      expect(verdict.plan, 'lanterns-boot');
      expect(verdict.claim, SelftestClaim.boots);
      expect(verdict.frames, 180);
      expect(verdict.distinctFrames, 2);
      expect(calls, hasLength(1));
      expect(calls.single, containsAllInOrder(['--core', '/cores/pocketbit_libretro.so']));
      expect(calls.single, containsAllInOrder(['--content', '/roms/lanterns.gb']));
      expect(capturedSpec, isNotNull);
      expect(capturedSpec!['system'], 'gb');
      expect(capturedSpec!['core'], 'pocketbit');
      expect(capturedSpec!['frames'], 180);
      expect((capturedSpec!['input'] as List), hasLength(1));
      expect((capturedSpec!['checks'] as Map)['save_state_roundtrip'], isTrue);

      final outFile = File(outPath);
      expect(outFile.existsSync(), isTrue);
      final written = jsonDecode(outFile.readAsStringSync()) as Map<String, dynamic>;
      expect(written['plan'], 'lanterns-boot');
      expect(written['claim'], 'boots');
    });

    test('fails cleanly when the plan file is missing or invalid', () async {
      final calls = <List<String>>[];
      final runner = SelftestRunner(
        harnessDirectory: '/build',
        sinkDirectory: sink.path,
        host: runnable,
        processRunner: (executable, arguments, {workingDirectory}) async {
          calls.add([executable, ...arguments]);
          return ProcessResult(0, 0, '', '');
        },
      );

      final missingVerdict = await runner.runPlanFile('${work.path}/missing.json');
      expect(missingVerdict.claim, SelftestClaim.fail);
      expect(missingVerdict.reason, contains('read'));
      expect(calls, isEmpty);

      final badFile = File('${work.path}/bad.json')
        ..writeAsStringSync(jsonEncode({'corePath': '/cores/a.so'}));
      final invalidVerdict = await runner.runPlanFile(badFile.path);
      expect(invalidVerdict.claim, SelftestClaim.fail);
      expect(invalidVerdict.reason, contains('contentPath'));
      expect(calls, isEmpty);
      expect(File('${sink.path}/selftest-result.json').existsSync(), isTrue);
    });

    test('keeps synthetic plan working as the fallback', () async {
      final runner = SelftestRunner(
        harnessDirectory: '/build',
        sinkDirectory: sink.path,
        host: runnable,
        processRunner: (executable, arguments, {workingDirectory}) async =>
            ProcessResult(
              0,
              0,
              jsonEncode(_passingHarnessResult(system: 'synth', core: 'synth', frames: 120)),
              '',
            ),
      );

      final verdict = await runner.run('synthetic');
      expect(verdict.plan, 'synthetic');
      expect(verdict.claim, SelftestClaim.tested);
    });
  });
}
