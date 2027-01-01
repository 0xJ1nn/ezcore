// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ezcore/cores/core_registry.dart';
import 'package:ezcore/models/core_manifest.dart';

String _json(CoreManifest m) => json.encode(m.toJson());

CoreManifest _advancebit() => const CoreManifest(
      id: 'advancebit',
      name: 'mGBA',
      version: '0.10.5',
      license: 'MPL-2.0',
      systems: ['gba'],
      extensions: ['gba'],
      cheatFamilies: ['gba_actionreplay'],
      cheatsSupported: true,
      delivery: {'ios': 'bundled'},
      artifacts: {'macos-arm64': 'sha-advancebit'},
    );

CoreManifest _blocked() => const CoreManifest(
      id: 'switch_tainted',
      name: 'Tainted Switch core',
      version: '0.0.0',
      license: 'GPL-3.0',
      systems: ['switch'],
      extensions: ['nsp'],
      cheatFamilies: [],
      cheatsSupported: false,
      delivery: {'ios': 'absent'},
      artifacts: {},
      blockedReason: 'requires prod.keys + TPM circumvention (DMCA 1201)',
    );

void main() {
  test('install / update / remove round-trip', () {
    final reg = CoreRegistry();
    final errors = reg.loadCatalog({'advancebit': _json(_advancebit())});
    expect(errors, isEmpty);
    expect(reg.statusOf(_advancebit()), CoreStatus.notInstalled);

    reg.install(_advancebit(), expectedSha256: 'sha-advancebit');
    expect(reg.isInstalled('advancebit'), isTrue);

    final newer = CoreManifest.fromJson({
      ..._advancebit().toJson(),
      'version': '0.10.6',
      'artifacts': {'macos-arm64': 'sha-advancebit2'},
    });
    reg.loadCatalog({'advancebit': json.encode(newer.toJson())});
    expect(reg.statusOf(newer), CoreStatus.updateAvailable);
    reg.update(newer, expectedSha256: 'sha-advancebit2');
    expect(reg.statusOf(newer), CoreStatus.installed);

    expect(reg.remove('advancebit'), 0);
    expect(reg.isInstalled('advancebit'), isFalse);
  });

  test('unpinned hash is refused', () {
    final reg = CoreRegistry();
    reg.loadCatalog({'advancebit': _json(_advancebit())});
    expect(
      () => reg.install(_advancebit(), expectedSha256: 'evil'),
      throwsStateError,
    );
  });

  test('blocked core cannot install', () {
    final reg = CoreRegistry();
    reg.loadCatalog({'switch_tainted': _json(_blocked())});
    expect(reg.statusOf(_blocked()), CoreStatus.blocked);
    expect(
      () => reg.install(_blocked(), expectedSha256: 'x'),
      throwsStateError,
    );
  });

  test('compatibleCores matches installed extensions only', () {
    final reg = CoreRegistry();
    reg.loadCatalog({'advancebit': _json(_advancebit())});
    expect(reg.compatibleCores('gba'), isEmpty);
    reg.install(_advancebit(), expectedSha256: 'sha-advancebit');
    expect(reg.compatibleCores('.GBA').map((m) => m.id), ['advancebit']);
    expect(reg.compatibleCores('sfc'), isEmpty);
  });

  test('malformed manifest is reported, not thrown', () {
    final reg = CoreRegistry();
    final errors = reg.loadCatalog({'broken': '{nope'});
    expect(errors.keys, ['broken']);
    expect(reg.catalog, isEmpty);
  });

  test('resolveStatus covers every core status honestly', () {
    final reg = CoreRegistry();
    final bundled = _advancebit();
    final biosCore = CoreManifest.fromJson({
      ..._advancebit().toJson(),
      'id': 'psx_core',
      'name': 'Geometry1',
      'bios_required': true,
      'bios_files': ['scph5501.bin'],
    });
    final blocked = _blocked();
    reg.loadCatalog({
      bundled.id: _json(bundled),
      biosCore.id: _json(biosCore),
      blocked.id: _json(blocked),
    });

    // Installing / downloading
    expect(
      reg.resolveStatus(bundled, needsDownload: false, busy: true).kind,
      CoreStatusKind.installing,
    );
    expect(
      reg.resolveStatus(bundled, needsDownload: true, busy: true).label,
      'Downloading…',
    );

    // Blocked / held
    final blockedInfo = reg.resolveStatus(blocked, needsDownload: false);
    expect(blockedInfo.kind, CoreStatusKind.blocked);
    expect(blockedInfo.canInstall, isFalse);

    // Unavailable on this device
    final unavail = reg.resolveStatus(
      bundled,
      needsDownload: true,
      unavailableReason: 'Not available on this device',
    );
    expect(unavail.kind, CoreStatusKind.unavailable);
    expect(unavail.canInstall, isFalse);

    // Bundled & downloadable (not installed)
    final bundledInfo = reg.resolveStatus(bundled, needsDownload: false);
    expect(bundledInfo.kind, CoreStatusKind.bundled);
    expect(bundledInfo.canInstall, isTrue);

    final dlInfo = reg.resolveStatus(bundled, needsDownload: true);
    expect(dlInfo.kind, CoreStatusKind.downloadable);
    expect(dlInfo.canInstall, isTrue);

    // Failed download
    final failedInfo = reg.resolveStatus(
      bundled,
      needsDownload: true,
      failureMessage: 'Download could not be verified.',
    );
    expect(failedInfo.kind, CoreStatusKind.downloadFailed);
    expect(failedInfo.label, 'Download could not be verified.');
    expect(failedInfo.canInstall, isTrue);

    // Installed ready & needs BIOS
    reg.install(bundled, expectedSha256: 'sha-advancebit');
    reg.install(biosCore, expectedSha256: 'sha-advancebit');
    expect(
      reg.resolveStatus(bundled, needsDownload: false).kind,
      CoreStatusKind.ready,
    );
    expect(
      reg.resolveStatus(biosCore, needsDownload: false).kind,
      CoreStatusKind.needsBios,
    );

    // Update available
    final newer = CoreManifest.fromJson({
      ...bundled.toJson(),
      'version': '0.10.6',
    });
    reg.loadCatalog({newer.id: _json(newer)});
    final upd = reg.resolveStatus(newer, needsDownload: false);
    expect(upd.kind, CoreStatusKind.updateAvailable);
    expect(upd.canUpdate, isTrue);
  });
}
