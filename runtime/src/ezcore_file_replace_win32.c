// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* Windows side of the atomic-replace seam. The C runtime's rename() fails
 * when the target exists, so a battery save would never be refreshed after
 * the first write; MoveFileEx with REPLACE_EXISTING is the Win32 equivalent.
 * Both paths are UTF-8 and go through the wide call, so a save in a folder
 * named 日本語 is replaced like any other. */
#include "ezcore_file_replace.h"

#include "ezcore_path.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

bool ezcore_file_replace(const char *from, const char *to) {
  if (!from || !to) return false;
  wchar_t *wfrom = ezcore_path_wide(from);
  wchar_t *wto = ezcore_path_wide(to);
  bool ok = wfrom && wto && MoveFileExW(wfrom, wto, MOVEFILE_REPLACE_EXISTING);
  free(wfrom);
  free(wto);
  return ok;
}
