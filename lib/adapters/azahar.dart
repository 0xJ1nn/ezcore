// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'adapter.dart';
import 'descriptor.dart';
import 'external_adapter.dart';
import 'probe.dart';
import 'process_adapter.dart';

/// Nintendo 3DS via the user's own independently installed Azahar build.
///
/// Upstream: https://github.com/azahar-emu/azahar
const azaharDescriptor = AdapterDescriptor(
  id: 'azahar',
  name: 'Azahar',
  system: '3ds',
  extensions: {'.3ds', '.cci', '.cxi', '.app', '.cia'},
  platforms: {
    AdapterPlatform.windows: AdapterSupport.supported,
    AdapterPlatform.linux: AdapterSupport.supported,
    AdapterPlatform.macos: AdapterSupport.supported,
    AdapterPlatform.android: AdapterSupport.experimental,
    AdapterPlatform.ios: AdapterSupport.unsupported,
  },
  platformReasons: {
    AdapterPlatform.ios:
        'No standalone upstream iOS build; external process adapters are unavailable on iOS.',
  },
  capabilities: {
    AdapterCapability.launch,
    AdapterCapability.perGameConfig,
  },
  userFiles: UserFilePolicy([
    UserFileRequirement(
      category: 'firmware',
      required: true,
      notes: "User's own 3DS system software dump; never bundled or copied.",
    ),
  ]),
  delivery: DeliveryMode.externalRequired,
  upstream: 'https://github.com/azahar-emu/azahar',
  license: 'GPL-3.0',
  minUpstreamVersion: '2126.2',
  notes: [
    'External adapter only: no upstream emulator source or binary is bundled.',
    'Flag tokens are declarative and matched against the user-supplied build version.',
  ],
);

const azaharCommandSpec = CommandSpec(
  tokens: ['{content}', '{configDir}', '{systemDir}'],
  configDirFlag: '--config-path',
  systemDirFlag: '--user-path',
  fullscreenFlag: '--fullscreen',
);

/// Creates an Azahar adapter. Callers may substitute [processStarter] and
/// [probeRunner] in tests without launching any external binary.
ExternalAdapter createAzaharAdapter({
  ProcessStarter processStarter = RealProcess.start,
  ProbeRunner probeRunner = defaultProbeRunner,
  Duration watchdog = const Duration(seconds: 10),
}) => ExternalAdapter(
  descriptor: azaharDescriptor,
  commandSpec: azaharCommandSpec,
  probeArguments: const ['--version'],
  versionPattern: RegExp(r'v?\d+(?:\.\d+){1,3}'),
  processStarter: processStarter,
  probeRunner: probeRunner,
  watchdog: watchdog,
);
