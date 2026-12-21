// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_loop_port_device.c -- the control channel can select a port's device.
 *
 * The run loop is the only thread allowed to enter the core while a session
 * runs, so a device change made through the app's control channel is queued
 * and applied on that thread between frames, like every other control. This
 * starts the loop on a core that records the device of each port
 * (EZCORE_SYNTH_CONTROLLER_INFO), queues a paddle for port 0 and a mouse for
 * port 1 through ezcore_loop_control_port_device, waits for the results, and
 * only then stops the loop and reads the runtime's record back -- the record
 * is written on the loop thread, so reading it while the loop runs would race.
 *
 * Exit: 0 pass, 1 a check failed, 9 usage.
 */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "libretro.h"
#include "ezcore_runtime.h"

#define CHECK(cond, msg)                                                       \
  do {                                                                         \
    if (!(cond)) { fprintf(stderr, "FAIL: %s\n", msg); return 1; }               \
    printf("ok: %s\n", msg);                                                     \
  } while (0)

int main(int argc, char **argv) {
  if (argc < 2) { fprintf(stderr, "usage: test_loop_port_device <core>\n"); return 9; }
  char err[512] = {0};
  ezcore_session *s = ezcore_load(argv[1], err, sizeof(err));
  CHECK(s != NULL, "controller core loaded");
  CHECK(ezcore_init(s), "init");
  CHECK(ezcore_load_game(s, "/dev/null", NULL, 0), "load_game");

  ezcore_loop_config config;
  memset(&config, 0, sizeof(config));
  config.target_fps = 60;
  config.audio_backend = EZCORE_AUDIO_BACKEND_NONE;
  ezcore_loop *loop = ezcore_loop_start(s, &config, err, sizeof(err));
  CHECK(loop != NULL, "loop started");

  const unsigned paddle = RETRO_DEVICE_SUBCLASS(RETRO_DEVICE_ANALOG, 1);
  bool result = false;
  uint64_t token = ezcore_loop_control_port_device(loop, 0, paddle);
  CHECK(token != 0, "a paddle control is queued for port 0");
  CHECK(ezcore_loop_control_wait(loop, token, 2000, &result) && result,
        "the loop applied the paddle to port 0");

  token = ezcore_loop_control_port_device(loop, 1, RETRO_DEVICE_MOUSE);
  CHECK(token != 0, "a mouse control is queued for port 1");
  CHECK(ezcore_loop_control_wait(loop, token, 2000, &result) && result,
        "the loop applied the mouse to port 1");

  CHECK(ezcore_loop_control_port_device(loop, 4, RETRO_DEVICE_JOYPAD) == 0,
        "port 4 is refused before it reaches the queue");
  ezcore_loop_stop(loop);

  CHECK(ezcore_get_controller_port_device(s, 0) == paddle,
        "port 0 reports the paddle");
  CHECK(ezcore_get_controller_port_device(s, 1) == RETRO_DEVICE_MOUSE,
        "port 1 reports the mouse");

  ezcore_unload(s);
  printf("PASS\n");
  return 0;
}
