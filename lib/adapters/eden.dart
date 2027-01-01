// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'adapter.dart';
import 'descriptor.dart';
import 'external_adapter.dart';
import 'probe.dart';
import 'process_adapter.dart';

/// Nintendo Switch via the user's own independently installed Eden build.
///
/// Upstream: https://git.eden-emu.dev/eden-emu/eden
const edenDescriptor = AdapterDescriptor(
  id: 'eden',
  name: 'Eden',
  system: 'switch',
  extensions: {'.nca', '.nso', '.nro', '.xci', '.nsp'},
  platforms: {
    AdapterPlatform.windows: AdapterSupport.supported,
    AdapterPlatform.linux: AdapterSupport.supported,
    AdapterPlatform.macos: AdapterSupport.experimental,
    AdapterPlatform.android: AdapterSupport.experimental,
    AdapterPlatform.ios: AdapterSupport.unsupported,
  },
  platformReasons: {
    AdapterPlatform.android:
        'Upstream ships Android packages without a documented external control API.',
    AdapterPlatform.ios:
        'No upstream iOS build; sideloading and JIT restrictions apply.',
  },
  capabilities: {
    AdapterCapability.launch,
    AdapterCapability.perGameConfig,
  },
  userFiles: UserFilePolicy([
    UserFileRequirement(
      category: 'firmware',
      required: true,
      notes: "User's own Switch firmware; never bundled or copied.",
    ),
    UserFileRequirement(
      category: 'keys',
      required: true,
      notes: "User's own keys; ezCORE never stores, reads, or ships them.",
    ),
  ]),
  delivery: DeliveryMode.externalRequired,
  upstream: 'https://git.eden-emu.dev/eden-emu/eden',
  license: 'GPL-3.0-or-later',
  minUpstreamVersion: '0.2.1',
  notes: [
    "Encrypted platform: decryption keys and firmware are supplied by the user.",
    'Flag tokens are declarative and matched against the user-supplied build version.',
  ],
);

const edenCommandSpec = CommandSpec(
  tokens: ['{content}', '{configDir}', '{systemDir}'],
  configDirFlag: '--config-path',
  systemDirFlag: '--user-path',
  fullscreenFlag: '--fullscreen',
);

/// Creates an Eden adapter. Callers may substitute [processStarter] and
/// [probeRunner] in tests without launching any external binary.
ExternalAdapter createEdenAdapter({
  ProcessStarter processStarter = RealProcess.start,
  ProbeRunner probeRunner = defaultProbeRunner,
  Duration watchdog = const Duration(seconds: 10),
}) => ExternalAdapter(
  descriptor: edenDescriptor,
  commandSpec: edenCommandSpec,
  probeArguments: const ['--version'],
  versionPattern: RegExp(r'v?\d+(?:\.\d+){1,3}'),
  processStarter: processStarter,
  probeRunner: probeRunner,
  watchdog: watchdog,
);
