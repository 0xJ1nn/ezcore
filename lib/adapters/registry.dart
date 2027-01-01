// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'adapter.dart';
import 'azahar.dart';
import 'descriptor.dart';
import 'eden.dart';
import 'external_adapter.dart';
import 'probe.dart';
import 'process_adapter.dart';
import 'wine_proton.dart';

/// Resolves a game and platform to an external adapter, paralleling how
/// `CoreRegistry` resolves a game to a libretro core. First ready adapter wins;
/// callers remember the choice per game and do not re-resolve on every launch.
class AdapterRegistry {
  AdapterRegistry(Iterable<EmulatorAdapter> adapters)
    : _adapters = List<EmulatorAdapter>.from(adapters);

  /// Creates a registry populated with the built-in external adapters
  /// (Azahar, Eden, Proton, Wine). All require user-supplied or system builds.
  factory AdapterRegistry.withBuiltIns({
    ProcessStarter processStarter = RealProcess.start,
    ProbeRunner probeRunner = defaultProbeRunner,
  }) => AdapterRegistry([
    createAzaharAdapter(
      processStarter: processStarter,
      probeRunner: probeRunner,
    ),
    createEdenAdapter(
      processStarter: processStarter,
      probeRunner: probeRunner,
    ),
    createProtonAdapter(
      processStarter: processStarter,
      probeRunner: probeRunner,
    ),
    createWineAdapter(
      processStarter: processStarter,
      probeRunner: probeRunner,
    ),
  ]);

  final List<EmulatorAdapter> _adapters;

  List<EmulatorAdapter> get adapters => List.unmodifiable(_adapters);

  /// Registers an adapter (replacing any existing entry with the same id).
  void register(EmulatorAdapter adapter) {
    final errors = adapter.descriptor.validate();
    if (errors.isNotEmpty) {
      throw FormatException(
        'Invalid adapter descriptor "${adapter.descriptor.id}": '
        '${errors.join('; ')}',
      );
    }
    _adapters.removeWhere((a) => a.descriptor.id == adapter.descriptor.id);
    _adapters.add(adapter);
  }

  /// Removes a registered adapter by id. Returns true when an entry was removed.
  bool unregister(String id) {
    final before = _adapters.length;
    _adapters.removeWhere((a) => a.descriptor.id == id);
    return _adapters.length != before;
  }

  /// Looks up a registered adapter by id, or returns null when absent.
  EmulatorAdapter? byId(String id) {
    for (final adapter in _adapters) {
      if (adapter.descriptor.id == id) return adapter;
    }
    return null;
  }

  List<EmulatorAdapter> candidatesFor(String fileName) => _adapters
      .where((a) => a.descriptor.delivery != DeliveryMode.absent)
      .where((a) => a.descriptor.handlesExtension(fileName))
      .toList();

  /// Picks the first candidate whose platform and user-file checks pass.
  /// [presence] is keyed by adapter id then file category.
  Future<EmulatorAdapter?> resolve({
    required String fileName,
    required AdapterPlatform platform,
    required Map<String, Map<String, bool>> presence,
    required List<AdapterInstallation> Function(EmulatorAdapter adapter)
    installs,
  }) async {
    for (final adapter in candidatesFor(fileName)) {
      if (!adapter.descriptor.supports(platform)) continue;
      final install = installs(adapter);
      if (install.isEmpty) continue;
      final readiness = await adapter.readiness(
        install: install.first,
        platform: platform,
        userFilePresence: presence[adapter.descriptor.id] ?? const {},
      );
      if (readiness.ok) return adapter;
    }
    return null;
  }
}
