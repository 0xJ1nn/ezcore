// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_controller_ports.c -- the app can choose the device a core port is.
 *
 * A core publishes the device types a port accepts through
 * SET_CONTROLLER_INFO, but until the runtime also calls
 * retro_set_controller_port_device those types can only be listed, never
 * selected: a light gun, paddle, mouse or analog pad the core offers is
 * unreachable, and a core that defaults to 'none' on a port never gets the
 * pad the game needs. This drives synth_test_core built with
 * EZCORE_SYNTH_CONTROLLER_INFO, which publishes two ports with several
 * devices each and records every selection. The recorded devices are echoed
 * back through the audio stream, one port per frame, so every check is the
 * core's own record, not the runtime's.
 *
 * Exit: 0 pass, 1 a check failed, 9 usage.
 */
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

/* The core echoes g_port_device[frame_counter % 4] into every audio sample
 * and bumps its counter once per frame, so four frames after load echo every
 * port once. This tracks that counter and fills out[] with each port's
 * recorded device. */
static unsigned g_frame_counter;

static void read_all_ports(ezcore_session *s, uint8_t out[4]) {
  int16_t buf[4096];
  for (unsigned frame = 0; frame < 4; frame++) {
    while (ezcore_audio_pending(s) > 0) ezcore_audio_drain(s, buf, 2048);
    ezcore_run_frame(s);
    size_t got = ezcore_audio_drain(s, buf, 2048);
    unsigned echoed = g_frame_counter++ % 4;
    if (got >= 4) out[echoed] = (uint8_t)((buf[0] - 0x2000) & 0xFF);
  }
}

int main(int argc, char **argv) {
  if (argc < 2) { fprintf(stderr, "usage: test_controller_ports <core>\n"); return 9; }
  char err[512] = {0};
  ezcore_session *s = ezcore_load(argv[1], err, sizeof(err));
  CHECK(s != NULL, "controller core loaded");
  CHECK(ezcore_init(s), "init");

  const unsigned paddle = RETRO_DEVICE_SUBCLASS(RETRO_DEVICE_ANALOG, 1);
  /* The published types are readable, which is what the app lists. */
  CHECK(ezcore_get_controller_port_count(s) == 2, "two controller ports");
  CHECK(ezcore_get_controller_port_type_count(s, 0) == 3,
        "port 0 publishes three devices");
  unsigned id = 0;
  const char *desc = NULL;
  CHECK(ezcore_get_controller_port_type(s, 0, 1, &id, &desc) && id == paddle,
        "port 0's second device is the paddle subclass");

  /* Nothing is driven before a game loads. */
  CHECK(!ezcore_set_controller_port_device(s, 0, paddle),
        "a device set before load_game is refused");
  CHECK(ezcore_get_controller_port_device(s, 0) == 0,
        "no device recorded before load_game");

  CHECK(ezcore_load_game(s, "/dev/null", NULL, 0), "load_game");
  /* Loading sends every port's device again, a plain joypad by default. The
   * counter starts at 0 for the first frame after load. */
  g_frame_counter = 0;
  uint8_t ports[4] = {0xFF, 0xFF, 0xFF, 0xFF};
  read_all_ports(s, ports);
  CHECK(ports[0] == RETRO_DEVICE_JOYPAD && ports[1] == RETRO_DEVICE_JOYPAD &&
        ports[2] == RETRO_DEVICE_JOYPAD && ports[3] == RETRO_DEVICE_JOYPAD,
        "every port starts as a joypad after load_game");

  /* The choice reaches the core, on the port it names. */
  CHECK(ezcore_set_controller_port_device(s, 0, paddle),
        "port 0 accepts the paddle");
  CHECK(ezcore_set_controller_port_device(s, 1, RETRO_DEVICE_MOUSE),
        "port 1 accepts the mouse");
  CHECK(ezcore_get_controller_port_device(s, 0) == paddle,
        "the runtime reports the chosen device");
  memset(ports, 0xFF, sizeof(ports));
  read_all_ports(s, ports);
  CHECK(ports[0] == (paddle & 0xFF) && ports[1] == RETRO_DEVICE_MOUSE,
        "the core records paddle on port 0 and mouse on port 1");
  CHECK(ports[2] == RETRO_DEVICE_JOYPAD && ports[3] == RETRO_DEVICE_JOYPAD,
        "other ports are unchanged");

  /* Changing a port again forwards the new device. */
  CHECK(ezcore_set_controller_port_device(s, 0, RETRO_DEVICE_LIGHTGUN),
        "port 0 switches to the light gun");
  memset(ports, 0xFF, sizeof(ports));
  read_all_ports(s, ports);
  CHECK(ports[0] == RETRO_DEVICE_LIGHTGUN, "the core records the light gun");

  /* Out-of-range and NULL are refused, not forwarded. */
  CHECK(!ezcore_set_controller_port_device(s, 4, RETRO_DEVICE_JOYPAD),
        "port 4 is refused");
  CHECK(!ezcore_set_controller_port_device(NULL, 0, RETRO_DEVICE_JOYPAD),
        "a NULL session is refused");
  CHECK(ezcore_get_controller_port_device(s, 4) == 0, "port 4 reads none");
  CHECK(ezcore_get_controller_port_device(NULL, 0) == 0,
        "a NULL session reads none");

  ezcore_unload(s);
  printf("PASS\n");
  return 0;
}
