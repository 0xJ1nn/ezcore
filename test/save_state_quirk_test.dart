// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter_test/flutter_test.dart';
import 'package:ezcore/runtime/ezcore_runtime.dart';

/// A core can declare through SET_SERIALIZATION_QUIRKS that its state only
/// makes sense in the session, byte order or platform that wrote it. The
/// runtime keeps such a declaration only when it can honour it -- and it
/// cannot, because a snapshot is written to disk and loaded by a later
/// session -- but the app must still refuse to export a state carrying one.
/// This pins that rule per quirk, and pins that the quirks which leave a
/// state usable never refuse it: a warning is not a refusal.
void main() {
  group('SaveStateQuirk.exportable', () {
    test('a state with no quirks is exportable', () {
      expect(SaveStateQuirk.exportable(0), isTrue);
    });

    test('single-session states cannot be exported', () {
      expect(
        SaveStateQuirk.exportable(SaveStateQuirk.singleSession),
        isFalse,
      );
    });

    test('endian-dependent states cannot be exported', () {
      expect(
        SaveStateQuirk.exportable(SaveStateQuirk.endianDependent),
        isFalse,
      );
    });

    test('platform-dependent states cannot be exported', () {
      expect(
        SaveStateQuirk.exportable(SaveStateQuirk.platformDependent),
        isFalse,
      );
    });

    test('one unexportable quirk among exportable ones still refuses', () {
      const flags = SaveStateQuirk.incomplete |
          SaveStateQuirk.mustInitialize |
          SaveStateQuirk.coreVariableSize |
          SaveStateQuirk.frontVariableSize |
          SaveStateQuirk.endianDependent;
      expect(SaveStateQuirk.exportable(flags), isFalse);
    });

    test('the quirks that leave a state usable do not refuse it', () {
      const flags = SaveStateQuirk.incomplete |
          SaveStateQuirk.mustInitialize |
          SaveStateQuirk.coreVariableSize |
          SaveStateQuirk.frontVariableSize;
      expect(SaveStateQuirk.exportable(flags), isTrue);
    });

    test('notExportable names exactly the three refusing quirks', () {
      expect(
        SaveStateQuirk.notExportable,
        SaveStateQuirk.singleSession |
            SaveStateQuirk.endianDependent |
            SaveStateQuirk.platformDependent,
      );
    });
  });
}
