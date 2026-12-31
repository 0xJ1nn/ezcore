// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'descriptor.dart';

/// Checks readiness from a presence map supplied by the caller. It never opens
/// a file, so firmware and key bytes are never read here.
AdapterReadiness checkReadiness({
  required AdapterDescriptor descriptor,
  required AdapterPlatform platform,
  required Map<String, bool> userFilePresence,
}) {
  final warnings = <String>[];
  final missing = <String>[];

  final support = descriptor.platforms[platform] ?? AdapterSupport.unsupported;
  if (support == AdapterSupport.unsupported) {
    warnings.add(
      'platform ${platform.name} is unsupported: '
      '${descriptor.platformReasons[platform] ?? 'no reason recorded'}',
    );
  } else if (support == AdapterSupport.experimental) {
    warnings.add('platform ${platform.name} is experimental');
  }

  for (final req in descriptor.userFiles.required) {
    if (userFilePresence[req.category] != true) missing.add(req.category);
  }

  // Experimental platforms warn but remain launchable; an unsupported
  // platform is a hard stop. Missing user files are always a hard stop.
  final unsupported = support == AdapterSupport.unsupported;
  return AdapterReadiness(
    ok: missing.isEmpty && !unsupported,
    missing: missing,
    warnings: warnings,
  );
}
