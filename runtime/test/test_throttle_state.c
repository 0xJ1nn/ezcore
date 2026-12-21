// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_throttle_state.c -- the frontend answers a core's speed questions.

 * A core that limits its own frame rate asks the frontend two questions
 * before it decides how long to wait: GET_FASTFORWARDING ("am I being run
 * faster than real time?") and GET_THROTTLE_STATE (the mode and the rate the
 * frontend aims to call retro_run at). The DOS core asks both; a frontend
 * that stays silent leaves it throttling itself to the DOS clock, so
 * fast-forward measures the same at 2x as at 4x -- the whole point of the
 * change being measured here.
 *
 * The synthetic core asks both every frame and exposes the last answers
 * through the memory API: [ff answered, ff value, throttle mode, throttle
 * answered, rate as float bits]. The test drives it without a run loop (the
 * host sets the speed directly), then with one (the loop's controls set it),
 * and checks that each control reaches the core as the mode and rate the
 * frontend is actually running at.
 *
 * Exit: 0 pass, 1 a check failed, 9 usage.
 */
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#if defined(_WIN32)
#include <windows.h>
#else
#include <time.h>
#endif

#include "ezcore_runtime.h"
#include "libretro.h"

/* A short sleep, so the wait below is a wait and not a spin. */
static void ez_nap(int ms) {
#if defined(_WIN32)
  Sleep((DWORD)ms);
#else
  struct timespec ts = {0, (long)ms * 1000000L};
  nanosleep(&ts, NULL);
#endif
}

#define CHECK(cond, msg)                                                       \
  do {                                                                         \
    if (!(cond)) {                                                             \
      fprintf(stderr, "FAIL: %s\n", msg);                                      \
      return 1;                                                                \
    } else {                                                                   \
      printf("ok: %s\n", msg);                                                  \
    }                                                                          \
  } while (0)

/* The probe the synthetic core exposes through RETRO_MEMORY_SYSTEM_RAM. */
typedef struct {
  bool ff_answered;
  bool ff;
  unsigned mode;
  bool throttle_answered;
  float rate;
  bool language_answered;
  unsigned language;
  bool username_answered;
  char username[5];
} probe_t;

static probe_t read_probe(const int32_t *raw) {
  probe_t p;
  memset(&p, 0, sizeof(p));
  p.ff_answered = raw[0] != 0;
  p.ff = raw[1] != 0;
  p.mode = (unsigned)raw[2];
  p.throttle_answered = raw[3] != 0;
  memcpy(&p.rate, &raw[4], sizeof(float));
  p.language_answered = raw[5] != 0;
  p.language = (unsigned)raw[6];
  p.username_answered = raw[7] != 0;
  memcpy(p.username, &raw[8], 4);
  return p;
}

static probe_t probe(ezcore_session *s) {
  void *ptr = NULL;
  size_t size = 0;
  if (!ezcore_get_legacy_memory(s, RETRO_MEMORY_SYSTEM_RAM, &ptr, &size) ||
      !ptr || size < 10 * sizeof(int32_t))
    return (probe_t){0};
  return read_probe((const int32_t *)ptr);
}

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: test_throttle_state <synth_throttle library>\n");
    return 9;
  }
  char err[512] = {0};
  /* Identity is set before the core loads, because a game asks for it while
   * loading. 3 is libretro's Italian; the name is what a game greets with. */
  ezcore_set_language(3);
  ezcore_set_username("Ada");
  ezcore_session *s = ezcore_load(argv[1], err, sizeof(err));
  CHECK(s != NULL, "throttle core loads");
  CHECK(ezcore_init(s), "init ok");
  CHECK(ezcore_load_game(s, "/dev/null", NULL, 0), "game loaded");

  /* The identity questions, asked once at load and answered from the host. */
  probe_t id = probe(s);
  CHECK(id.language_answered && id.language == 3,
        "GET_LANGUAGE is answered with the host's language");
  CHECK(id.username_answered && strcmp(id.username, "Ada") == 0,
        "GET_USERNAME is answered with the player's name");

  /* Nothing asked yet: every answer is still unset. */
  bool ff = true;
  ezcore_throttle_state state = {99, 99.0f};
  CHECK(!ezcore_last_fastforwarding_answer(s, &ff), "no FF answer before the first frame");
  CHECK(!ff, "an unanswered FF query zeroes its out value");
  CHECK(!ezcore_last_throttle_answer(s, &state), "no throttle answer before the first frame");
  CHECK(state.mode == 0 && state.rate == 0.0f, "an unanswered throttle query zeroes its out value");

  /* One frame at normal speed: both answered, normal mode, the core's rate. */
  ezcore_run_frame(s);
  probe_t p = probe(s);
  CHECK(p.ff_answered, "the core's GET_FASTFORWARDING was answered");
  CHECK(!p.ff, "fast-forward is off at normal speed");
  CHECK(p.throttle_answered, "the core's GET_THROTTLE_STATE was answered");
  CHECK(p.mode == EZCORE_THROTTLE_NONE, "throttle mode is NONE at normal speed");
  CHECK(fabsf(p.rate - 60.0f) < 0.01f, "throttle rate is the core's 60 fps");
  CHECK(ezcore_last_fastforwarding_answer(s, &ff) && !ff,
        "the last FF answer is recorded");
  CHECK(ezcore_last_throttle_answer(s, &state), "the last throttle answer is recorded");
  CHECK(state.mode == EZCORE_THROTTLE_NONE && fabsf(state.rate - 60.0f) < 0.01f,
        "the recorded throttle answer is what the core saw");

  /* Fast-forward 4x, set by the host that runs the frames itself. */
  ezcore_set_throttle(s, EZCORE_THROTTLE_FAST_FORWARD, 0.0f);
  ezcore_run_frame(s);
  p = probe(s);
  CHECK(p.ff, "fast-forward is reported on");
  CHECK(p.mode == EZCORE_THROTTLE_FAST_FORWARD, "throttle mode is FAST_FORWARD");

  /* Slow motion, then back to normal: the answer follows. */
  ezcore_set_throttle(s, EZCORE_THROTTLE_SLOW_MOTION, 15.0f);
  ezcore_run_frame(s);
  p = probe(s);
  CHECK(!p.ff, "fast-forward is off in slow motion");
  CHECK(p.mode == EZCORE_THROTTLE_SLOW_MOTION, "throttle mode is SLOW_MOTION");
  CHECK(fabsf(p.rate - 15.0f) < 0.01f, "throttle rate is the slow-motion rate");
  ezcore_set_throttle(s, EZCORE_THROTTLE_NONE, 60.0f);
  ezcore_run_frame(s);
  p = probe(s);
  CHECK(p.mode == EZCORE_THROTTLE_NONE && !p.ff, "normal speed is reported again");

  /* The run loop's own controls drive the same answers: the core must see
   * FAST_FORWARD while the player fast-forwards, at the doubled rate, and
   * SLOW_MOTION at a quarter of the core's rate. Each control is read back
   * from the core after the frame that applied it: the loop's own frame
   * counter says when that frame has run. */
  ezcore_loop_config config;
  memset(&config, 0, sizeof(config));
  config.target_fps = 60;
  config.audio_backend = EZCORE_AUDIO_BACKEND_NONE;
  ezcore_loop *loop = ezcore_loop_start(s, &config, err, sizeof(err));
  CHECK(loop != NULL, "run loop starts");
  uint64_t token = ezcore_loop_control_fast_forward(loop, 2);
  bool applied = false;
  CHECK(ezcore_loop_control_wait(loop, token, 2000, &applied) && applied,
        "2x fast-forward applied");
  /* The probe is the core's own last answer, so waiting on it waits for the
   * frame that ran at the new speed -- the loop's frame counter lags a fresh
   * loop, whose first snapshot is published before the thread exists. */
  for (int i = 0; i < 2000 && !probe(s).ff; i++) ez_nap(1);
  p = probe(s);
  CHECK(p.ff && p.mode == EZCORE_THROTTLE_FAST_FORWARD,
        "the core sees fast-forward from the loop's control");
  CHECK(fabsf(p.rate - 120.0f) < 1.0f, "the rate is the core's 60 fps doubled");

  token = ezcore_loop_control_slow_motion(loop, 4);
  CHECK(ezcore_loop_control_wait(loop, token, 2000, &applied) && applied,
        "quarter-speed slow motion applied");
  for (int i = 0; i < 2000 && probe(s).mode != EZCORE_THROTTLE_SLOW_MOTION; i++)
    ez_nap(1);
  p = probe(s);
  CHECK(!p.ff && p.mode == EZCORE_THROTTLE_SLOW_MOTION,
        "the core sees slow motion from the loop's control");
  CHECK(fabsf(p.rate - 15.0f) < 1.0f, "the rate is a quarter of the core's 60 fps");

  ezcore_loop_stop(loop);
  ezcore_unload(s);
  printf("throttle state: all checks passed\n");
  return 0;
}
