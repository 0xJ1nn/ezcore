// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* A core whose frame never ends must not take the host down with it: the
 * timed stop returns. With a working core it stops the loop as usual. */
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ezcore_runtime.h"

int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr, "usage: test_stuck_core <core> <stuck|works>\n");
    return 2;
  }
  const bool stuck = strcmp(argv[2], "stuck") == 0;
  char err[256] = {0};
  ezcore_session *session = ezcore_load(argv[1], err, sizeof(err));
  if (!session || !ezcore_init(session) ||
      !ezcore_load_game(session, "/dev/null", NULL, 0)) {
    fprintf(stderr, "FAIL: load: %s\n", err);
    return 1;
  }
  ezcore_loop_config config;
  memset(&config, 0, sizeof(config));
  config.target_fps = 60;
  config.audio_backend = EZCORE_AUDIO_BACKEND_NULL;
  ezcore_loop *loop = ezcore_loop_start(session, &config, err, sizeof(err));
  if (!loop) {
    fprintf(stderr, "FAIL: start: %s\n", err);
    return 1;
  }
  /* Controls run between frames: once the first is done, the thread goes into
   * a frame, and a stuck core never comes back for the second. */
  for (int i = 0; i < 2; i++) {
    bool applied = false;
    ezcore_loop_control_wait(loop, ezcore_loop_control_reset(loop), 300,
                             &applied);
  }
  const bool stopped = ezcore_loop_stop_within(loop, 500);
  if (stopped == stuck) {
    fprintf(stderr, "FAIL: the timed stop returned %d\n", stopped);
    return 1;
  }
  if (stopped) ezcore_unload(session);
  printf("ok\n");
  /* Leaves the stuck thread behind, as the app does. */
  fflush(stdout);
  _Exit(0);
}
