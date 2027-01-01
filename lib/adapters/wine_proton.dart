// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'adapter.dart';
import 'descriptor.dart';
import 'external_adapter.dart';
import 'probe.dart';
import 'process_adapter.dart';

/// Proton and Wine run Windows PC games via system-installed compatibility
/// layers rather than console emulation cores.
const protonDescriptor = AdapterDescriptor(
  id: 'proton',
  name: 'Proton',
  system: 'windows',
  extensions: {'.exe', '.msi', '.bat'},
  platforms: {
    AdapterPlatform.linux: AdapterSupport.supported,
    AdapterPlatform.macos: AdapterSupport.unsupported,
    AdapterPlatform.windows: AdapterSupport.unsupported,
    AdapterPlatform.android: AdapterSupport.unsupported,
    AdapterPlatform.ios: AdapterSupport.unsupported,
  },
  platformReasons: {
    AdapterPlatform.macos:
        'Proton is a Linux compatibility tool; use upstream Wine on macOS.',
    AdapterPlatform.windows: 'Not needed: Windows games run natively.',
    AdapterPlatform.android: 'No Proton runtime on Android.',
    AdapterPlatform.ios: 'No Proton runtime on iOS.',
  },
  capabilities: {
    AdapterCapability.launch,
    AdapterCapability.perGameConfig,
    AdapterCapability.compatibilityDetection,
  },
  userFiles: UserFilePolicy([]),
  delivery: DeliveryMode.system,
  upstream: 'https://github.com/ValveSoftware/Proton',
  license: 'BSD-3-Clause (bundle carries LGPL/GPL component licences)',
  notes: [
    'Compatibility detection is advisory and optional; no account or network required.',
    'Wine and Proton keep their own licences and prefixes; ezCORE does not modify them globally.',
  ],
);

const wineDescriptor = AdapterDescriptor(
  id: 'wine',
  name: 'Wine',
  system: 'windows',
  extensions: {'.exe', '.msi', '.bat'},
  platforms: {
    AdapterPlatform.linux: AdapterSupport.supported,
    AdapterPlatform.macos: AdapterSupport.experimental,
    AdapterPlatform.windows: AdapterSupport.unsupported,
    AdapterPlatform.android: AdapterSupport.unsupported,
    AdapterPlatform.ios: AdapterSupport.unsupported,
  },
  platformReasons: {
    AdapterPlatform.windows: 'Not needed: Windows games run natively.',
    AdapterPlatform.android: 'No upstream Wine runtime on Android.',
    AdapterPlatform.ios: 'No upstream Wine runtime on iOS.',
  },
  capabilities: {
    AdapterCapability.launch,
    AdapterCapability.perGameConfig,
    AdapterCapability.compatibilityDetection,
  },
  userFiles: UserFilePolicy([]),
  delivery: DeliveryMode.system,
  upstream: 'https://www.winehq.org',
  license: 'LGPL-2.1-or-later (with GPL components)',
);

const protonCommandSpec = CommandSpec(tokens: ['run', '{content}']);

const wineCommandSpec = CommandSpec(tokens: ['{content}']);

/// Creates a Proton adapter backed by a system-installed Proton executable.
ExternalAdapter createProtonAdapter({
  ProcessStarter processStarter = RealProcess.start,
  ProbeRunner probeRunner = defaultProbeRunner,
  Duration watchdog = const Duration(seconds: 10),
}) => ExternalAdapter(
  descriptor: protonDescriptor,
  commandSpec: protonCommandSpec,
  probeArguments: const ['--version'],
  versionPattern: RegExp(r'v?\d+(?:\.\d+){1,3}'),
  processStarter: processStarter,
  probeRunner: probeRunner,
  watchdog: watchdog,
);

/// Creates a Wine adapter backed by a system-installed Wine executable.
ExternalAdapter createWineAdapter({
  ProcessStarter processStarter = RealProcess.start,
  ProbeRunner probeRunner = defaultProbeRunner,
  Duration watchdog = const Duration(seconds: 10),
}) => ExternalAdapter(
  descriptor: wineDescriptor,
  commandSpec: wineCommandSpec,
  probeArguments: const ['--version'],
  versionPattern: RegExp(r'v?\d+(?:\.\d+){1,3}'),
  processStarter: processStarter,
  probeRunner: probeRunner,
  watchdog: watchdog,
);

/// Advisory compatibility level. Data is supplied by the caller from an
/// optional local cache; ezCORE never requires a network lookup to launch.
enum CompatibilityAdvice { unknown, likely, runs, broken }

CompatibilityAdvice adviceFor(
  String adapterId,
  String gameKey,
  Map<String, Map<String, String>> localCache,
) {
  final value = localCache[adapterId]?[gameKey]?.toLowerCase();
  return switch (value) {
    'likely' => CompatibilityAdvice.likely,
    'runs' => CompatibilityAdvice.runs,
    'broken' => CompatibilityAdvice.broken,
    _ => CompatibilityAdvice.unknown,
  };
}
