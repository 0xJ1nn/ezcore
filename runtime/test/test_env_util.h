// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_env_util.h — set/unset an environment variable from a test.
 *
 * Core fixtures read their test hooks with getenv() (EZCORE_SYNTH_*), so a
 * test that wants a hook to fire has to export it before loading the core.
 * POSIX has setenv/unsetenv; MSVCRT has neither, only _putenv_s, which takes
 * NAME=value and an empty value to remove the variable. The two shims below
 * keep the call sites identical everywhere, so the POSIX path is byte for
 * byte what the tests already did.
 *
 * Header-only and static: each test compiles it in, so nothing new is linked
 * and no target needs a new source file.
 */
#pragma once

#include <stdlib.h>

#ifdef _WIN32
#include <errno.h>

static int test_setenv(const char *name, const char *value) {
  /* _putenv_s builds "NAME=value" itself and returns 0 on success. */
  return _putenv_s(name, value);
}

static int test_unsetenv(const char *name) {
  /* An empty value is how MSVCRT deletes a variable. */
  return _putenv_s(name, "");
}

/* The CRT reports both calls through errno, not -1 like setenv does. */
static int test_env_ok(int rc) { return rc == 0; }
#else
static int test_setenv(const char *name, const char *value) {
  return setenv(name, value, 1);
}

static int test_unsetenv(const char *name) { return unsetenv(name); }

static int test_env_ok(int rc) { return rc == 0; }
#endif
