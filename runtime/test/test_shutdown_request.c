// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_shutdown_request.c -- a core that asks to shut down stops the session.
 *
 * ScummVM returns from its main loop, then its retro_run calls
 * RETRO_ENVIRONMENT_SHUTDOWN. The runtime used to answer "unsupported" and
 * keep calling retro_run into a core whose emulation was gone; on Windows the
 * core's exit then ended the whole process, and the harness never wrote a
 * result. The runtime now answers true, records the request and runs no
 * further frame for that session.
 *
 * synth_shutdown_core asks after three frames and logs every retro_run it
 * gets. The test counts the logged frames after ezcore_run_frame: exactly
 * three, the request accepted, and ezcore_shutdown_requested true. Loading a
 * game again clears the request.
 *
 * Exit: 0 = pass, 1 = a check failed, 9 = usage.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ezcore_runtime.h"
#include "test_env_util.h"

#define CHECK(cond, msg)                                                       \
  do {                                                                         \
    if (!(cond)) { fprintf(stderr, "FAIL: %s\n", msg); return 1; }               \
    else { printf("ok: %s\n", msg); }                                            \
  } while (0)

/* Number of retro_run lines the core logged, and what it last saw. */
static int logged_runs(const char *path, char *last, size_t last_len) {
  FILE *f = fopen(path, "r");
  if (!f) return -1;
  int n = 0;
  char line[128];
  if (last && last_len) last[0] = '\0';
  while (fgets(line, sizeof(line), f)) {
    n++;
    if (last && last_len) snprintf(last, last_len, "%s", line);
  }
  fclose(f);
  return n;
}

int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr, "usage: test_shutdown_request <synth_shutdown_core> <tmpfile>\n");
    return 9;
  }
  remove(argv[2]);
  test_setenv("EZCORE_SYNTH_SHUTDOWN_FILE", argv[2]);
  test_setenv("EZCORE_SYNTH_SHUTDOWN_AFTER", "3");

  char err[1024] = {0};
  ezcore_session *s = ezcore_load(argv[1], err, sizeof(err));
  CHECK(s != NULL, "shutdown core loaded");
  CHECK(ezcore_init(s), "core initialized");
  CHECK(ezcore_load_game(s, "x.probe", "x", 1), "content loaded");
  CHECK(!ezcore_shutdown_requested(s), "no shutdown request before a frame");

  for (int i = 0; i < 10; i++) ezcore_run_frame(s);

  char last[128];
  int runs = logged_runs(argv[2], last, sizeof(last));
  CHECK(runs == 3, "the runtime ran exactly the three frames up to the request");
  CHECK(strstr(last, "accepted") != NULL, "the core's shutdown request was accepted");
  CHECK(ezcore_shutdown_requested(s), "the request is visible through the API");
  /* A further frame is still a no-op: the core is not entered again. */
  ezcore_run_frame(s);
  CHECK(logged_runs(argv[2], last, sizeof(last)) == 3,
        "a frame after the request does not enter the core");

  /* A new game in the same session is a new start. */
  CHECK(ezcore_load_game(s, "y.probe", "y", 1), "a second game loaded");
  CHECK(!ezcore_shutdown_requested(s), "loading a game clears the request");

  ezcore_unload(s);
  printf("PASS\n");
  return 0;
}
