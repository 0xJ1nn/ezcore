// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'dart:io';

import 'selftest_plan.dart';
import 'selftest_trigger.dart';
import 'selftest_verdict.dart';

/// Runs one native harness process and returns its result. Injected in tests so
/// a self-check can be graded without a compiled core.
typedef SelftestProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
});

Future<ProcessResult> _runProcess(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
}) =>
    Process.run(executable, arguments, workingDirectory: workingDirectory);

class SelftestRunner {
  SelftestRunner({
    required this.harnessDirectory,
    required this.sinkDirectory,
    required this.host,
    SelftestProcessRunner? processRunner,
  }) : processRunner = processRunner ?? _runProcess;

  final String harnessDirectory;
  final String sinkDirectory;
  final SelftestHost host;
  final SelftestProcessRunner processRunner;

  Future<SelftestVerdict> run(String planName) async {
    final availability = selftestAvailability(host);
    if (!availability.available) {
      return _persist(SelftestVerdict(
        plan: planName,
        claim: SelftestClaim.unavailable,
        reason: availability.reason,
      ));
    }

    final plan = findSelftestPlan(planName);
    if (plan == null) {
      return _persist(SelftestVerdict(
        plan: planName,
        claim: SelftestClaim.fail,
        reason: 'Unknown self-check plan "$planName".',
      ));
    }

    final coreFile =
        Platform.isWindows ? 'synth_libretro.dll' : 'libsynth_libretro.so';
    return _runHarness(
      plan: plan,
      corePath: '$harnessDirectory/$coreFile',
      contentPath: '$harnessDirectory/${plan.contentFile}',
      systemDir: '$harnessDirectory/ezplay-system',
      saveDir: '$harnessDirectory/ezplay-save',
      specPath: '$harnessDirectory/${plan.specFile}',
    );
  }

  /// Loads, validates, and runs a real-content self-check plan JSON file.
  Future<SelftestVerdict> runPlanFile(String planPath) async {
    final availability = selftestAvailability(host);
    if (!availability.available) {
      return _persist(SelftestVerdict(
        plan: planPath,
        claim: SelftestClaim.unavailable,
        reason: availability.reason,
      ));
    }

    final SelftestContentPlan plan;
    try {
      plan = loadSelftestPlanFile(planPath);
    } on SelftestPlanException catch (error) {
      return _persist(SelftestVerdict(
        plan: planPath,
        claim: SelftestClaim.fail,
        reason: error.message,
      ));
    }
    return runContentPlan(plan);
  }

  /// Runs a validated real-content self-check [plan] through the harness.
  Future<SelftestVerdict> runContentPlan(SelftestContentPlan plan) async {
    final availability = selftestAvailability(host);
    if (!availability.available) {
      return _persist(
        SelftestVerdict(
          plan: plan.name,
          claim: SelftestClaim.unavailable,
          reason: availability.reason,
        ),
        outputPath: plan.outputPath,
      );
    }

    Directory? tempDir;
    try {
      String specPath;
      if (plan.specPath != null) {
        specPath = plan.specPath!;
      } else {
        tempDir = Directory.systemTemp.createTempSync('ezcore-selftest-spec-');
        final generated = File('${tempDir.path}/spec.json');
        await generated.writeAsString(
          '${const JsonEncoder.withIndent('  ').convert(plan.toHarnessSpec())}\n',
        );
        specPath = generated.path;
      }

      return await _runHarness(
        plan: plan.toSelftestPlan(),
        corePath: plan.corePath,
        contentPath: plan.contentPath,
        systemDir: plan.systemDir ?? '$harnessDirectory/ezplay-system',
        saveDir: plan.saveDir ?? '$harnessDirectory/ezplay-save',
        specPath: specPath,
        outputPath: plan.outputPath,
      );
    } finally {
      if (tempDir != null && tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  }

  Future<SelftestVerdict> _runHarness({
    required SelftestPlan plan,
    required String corePath,
    required String contentPath,
    required String systemDir,
    required String saveDir,
    required String specPath,
    String? outputPath,
  }) async {
    final executable = Platform.isWindows ? 'ezplay.exe' : 'ezplay';
    final arguments = <String>[
      '--core',
      corePath,
      '--content',
      contentPath,
      '--system-dir',
      systemDir,
      '--save-dir',
      saveDir,
      '--spec',
      specPath,
    ];

    ProcessResult process;
    try {
      process = await processRunner(
        '$harnessDirectory/$executable',
        arguments,
        workingDirectory: harnessDirectory,
      );
    } catch (error) {
      return _persist(
        SelftestVerdict(
          plan: plan.name,
          claim: SelftestClaim.fail,
          reason: 'The self-check harness could not start: $error',
        ),
        outputPath: outputPath,
      );
    }

    final text = process.stdout is String
        ? process.stdout as String
        : '${process.stdout}';
    if (text.trim().isEmpty) {
      return _persist(
        SelftestVerdict(
          plan: plan.name,
          claim: SelftestClaim.fail,
          reason: 'The harness exited ${process.exitCode} without a result.',
          exitCode: process.exitCode,
        ),
        outputPath: outputPath,
      );
    }

    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return _persist(
        SelftestVerdict(
          plan: plan.name,
          claim: SelftestClaim.fail,
          reason: 'The harness did not return a readable JSON result.',
          exitCode: process.exitCode,
        ),
        outputPath: outputPath,
      );
    }
    if (decoded is! Map) {
      return _persist(
        SelftestVerdict(
          plan: plan.name,
          claim: SelftestClaim.fail,
          reason: 'The harness result was not a JSON object.',
          exitCode: process.exitCode,
        ),
        outputPath: outputPath,
      );
    }

    final result = decoded.map((key, value) => MapEntry('$key', value));
    return _persist(gradeSelftestResult(plan, result), outputPath: outputPath);
  }

  Future<SelftestVerdict> _persist(
    SelftestVerdict verdict, {
    String? outputPath,
  }) async {
    final file = File(outputPath ?? '$sinkDirectory/selftest-result.json');
    if (!file.parent.existsSync()) await file.parent.create(recursive: true);
    await file.writeAsString(
      '${const JsonEncoder.withIndent('  ').convert(verdict.toJson())}\n',
    );
    return verdict;
  }
}
