// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* The run loop presents into an attached window, follows a mid-game size
 * change, stays within the fast-forward presentation limit, and lets detach
 * run safely against a present or a resize. The window calls are replaced by
 * a fake table, so this runs on every host without an Android device. No game
 * content is involved. */
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <windows.h>
#else
#include <time.h>
#endif

#include "ezcore_runtime.h"
#include "ezcore_video_internal.h"

#define EXPECTED_W 256u
#define EXPECTED_H 240u

static int failures = 0;

#define CHECK(cond, msg)                                                       \
  do {                                                                         \
    if (!(cond)) {                                                             \
      printf("FAIL: %s\n", msg);                                               \
      failures++;                                                              \
    }                                                                          \
  } while (0)

static void nap_ms(unsigned ms) {
#if defined(_WIN32)
  Sleep(ms);
#else
  struct timespec ts;
  ts.tv_sec = (time_t)(ms / 1000u);
  ts.tv_nsec = (long)(ms % 1000u) * 1000000L;
  nanosleep(&ts, NULL);
#endif
}

static double now_seconds(void) {
#if defined(_WIN32)
  return (double)GetTickCount64() / 1000.0;
#else
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
#endif
}

typedef struct {
  uint32_t *pixels;
  unsigned capacity;
  int width;
  int height;
  atomic_int acquired;
  atomic_int released;
  atomic_int geometry_calls;
  atomic_int locks;
  atomic_int posts;
  atomic_int in_present;
  atomic_int release_during_present;
  bool geometry_fail;
  unsigned present_ms;
} fake_window;

static fake_window g_fake;

static void fake_acquire(void *window) {
  fake_window *f = (fake_window *)window;
  atomic_fetch_add(&f->acquired, 1);
}

static void fake_release(void *window) {
  fake_window *f = (fake_window *)window;
  if (atomic_load(&f->in_present) != 0) {
    atomic_fetch_add(&f->release_during_present, 1);
  }
  /* Drop the buffer so a present that still touched it after detach would be
   * an obvious use-after-free in the test. */
  free(f->pixels);
  f->pixels = NULL;
  f->capacity = 0;
  f->width = 0;
  f->height = 0;
  atomic_fetch_add(&f->released, 1);
}

static bool fake_set_geometry(void *window, unsigned width, unsigned height) {
  fake_window *f = (fake_window *)window;
  atomic_fetch_add(&f->geometry_calls, 1);
  if (f->geometry_fail || width == 0 || height == 0) return false;
  size_t need = (size_t)width * height;
  if (need > f->capacity) {
    uint32_t *bigger = (uint32_t *)realloc(f->pixels, need * sizeof(*bigger));
    if (!bigger) return false;
    f->pixels = bigger;
    f->capacity = (unsigned)need;
  }
  f->width = (int)width;
  f->height = (int)height;
  return true;
}

static bool fake_lock(void *window, ezcore_window_buffer *out) {
  fake_window *f = (fake_window *)window;
  if (f->width <= 0 || f->height <= 0 || !f->pixels) return false;
  atomic_fetch_add(&f->locks, 1);
  atomic_store(&f->in_present, 1);
  if (f->present_ms) nap_ms(f->present_ms);
  memset(out, 0, sizeof(*out));
  out->pixels = f->pixels;
  out->stride = f->width;
  out->width = f->width;
  out->height = f->height;
  out->rgba32 = true;
  return true;
}

static void fake_post(void *window) {
  fake_window *f = (fake_window *)window;
  atomic_store(&f->in_present, 0);
  atomic_fetch_add(&f->posts, 1);
}

static const ezcore_window_ops g_ops = {fake_acquire, fake_release,
                                        fake_set_geometry, fake_lock,
                                        fake_post};

static void reset_fake(unsigned present_ms) {
  free(g_fake.pixels);
  memset(&g_fake, 0, sizeof(g_fake));
  g_fake.present_ms = present_ms;
  ezcore_video_set_window_ops(&g_ops);
}

static bool apply(ezcore_loop *loop, uint64_t token, bool *result) {
  return token != 0 && ezcore_loop_control_wait(loop, token, 2000, result);
}

static uint64_t wait_for_frames(ezcore_loop *loop, uint64_t target,
                                double timeout_s) {
  const double start = now_seconds();
  for (;;) {
    ezcore_loop_statistics st;
    if (!ezcore_loop_stats(loop, &st)) return 0;
    if (st.frames_run >= target) return st.frames_run;
    if (now_seconds() - start > timeout_s) return 0;
    nap_ms(1);
  }
}

static ezcore_session *load_core(const char *path, const char *what) {
  char err[512] = {0};
  ezcore_session *s = ezcore_load(path, err, sizeof(err));
  if (!s) {
    printf("FAIL: load %s: %s\n", what, err);
    failures++;
    return NULL;
  }
  if (!ezcore_init(s) || !ezcore_load_game(s, "/dev/null", NULL, 0)) {
    printf("FAIL: init/load %s\n", what);
    failures++;
    ezcore_unload(s);
    return NULL;
  }
  return s;
}

static ezcore_loop *start_loop(ezcore_session *s) {
  ezcore_loop_config config;
  memset(&config, 0, sizeof(config));
  config.audio_backend = EZCORE_AUDIO_BACKEND_NONE;
  char err[512] = {0};
  ezcore_loop *loop = ezcore_loop_start(s, &config, err, sizeof(err));
  if (!loop) {
    printf("FAIL: start loop: %s\n", err);
    failures++;
  }
  return loop;
}

static void test_every_frame_reaches_window(const char *core) {
  reset_fake(0);
  ezcore_session *s = load_core(core, "frame core");
  if (!s) return;
  ezcore_loop *loop = start_loop(s);
  if (loop) {
    CHECK(ezcore_video_attach(s, &g_fake, EXPECTED_W, EXPECTED_H),
          "window attached before the loop starts");
    CHECK(atomic_load(&g_fake.acquired) == 1,
          "attach takes one reference to the window");

    CHECK(wait_for_frames(loop, 30, 4.0) >= 30, "loop ran thirty frames");
    bool result = false;
    CHECK(apply(loop, ezcore_loop_control_pause(loop, true), &result) &&
              result,
          "paused the loop to read its counters");
    nap_ms(5); /* let the paused loop publish its last frame count */

    ezcore_loop_statistics st;
    CHECK(ezcore_loop_stats(loop, &st), "loop statistics readable");
    ezcore_video_statistics vs;
    memset(&vs, 0, sizeof(vs));
    CHECK(ezcore_video_stats(s, &vs), "video stats readable after the loops");
    CHECK(vs.attached, "window still attached until detach");
    CHECK(vs.presents == st.frames_run,
          "every completed loop frame reached the window");
    CHECK(vs.failed_presents == 0, "no present failed on a matching window");
    CHECK(atomic_load(&g_fake.posts) == (int)vs.presents,
          "one window post for every counted present");
    CHECK(atomic_load(&g_fake.locks) == (int)vs.presents,
          "one window lock for every counted present");
    CHECK(g_fake.width == (int)EXPECTED_W &&
              g_fake.height == (int)EXPECTED_H,
          "window kept the frame geometry");
    CHECK(g_fake.pixels != NULL &&
              ((const uint8_t *)g_fake.pixels)[3] == 0xFFu,
          "the copied frame has opaque alpha");
    CHECK(atomic_load(&g_fake.release_during_present) == 0,
          "no release ran during a present");

    ezcore_video_detach(s);
    CHECK(atomic_load(&g_fake.released) == atomic_load(&g_fake.acquired),
          "detach releases the reference attach acquired");
    ezcore_loop_stop(loop);
  }
  ezcore_unload(s);
}

static void test_size_change_followed(const char *dynamic_core) {
  reset_fake(0);
  ezcore_session *s = load_core(dynamic_core, "dynamic-AV core");
  if (!s) return;
  ezcore_loop *loop = start_loop(s);
  if (loop) {
    /* Attach smaller than the core's first frame, then let the core switch to
     * its smaller mid-session size: the window has to grow once and shrink
     * once, and a frame larger than the old window must not be dropped. */
    CHECK(ezcore_video_attach(s, &g_fake, 128, 120),
          "window attached smaller than the first frame");
    CHECK(wait_for_frames(loop, 12, 4.0) >= 12,
          "loop ran past the resolution switch");
    ezcore_video_statistics vs;
    memset(&vs, 0, sizeof(vs));
    CHECK(ezcore_video_stats(s, &vs), "video stats after the switch");
    CHECK(vs.geometry_changes >= 2,
          "both the growth to the first frame and the shrink are counted");
    CHECK(vs.width == 192 && vs.height == 160,
          "window geometry shrank to the core's new size");
    CHECK(g_fake.width == 192 && g_fake.height == 160,
          "the window was told the new geometry");
    CHECK(vs.failed_presents == 0,
          "a frame larger than the old window is presented, not dropped");
    CHECK(atomic_load(&g_fake.geometry_calls) >= 3,
          "attach set the first geometry and present set both changes");

    ezcore_loop_stop(loop);
    ezcore_video_detach(s);
    CHECK(atomic_load(&g_fake.released) == atomic_load(&g_fake.acquired),
          "one release for every acquire after the size changes");
  }
  ezcore_unload(s);
}

static void test_fast_forward_present_limit(const char *core) {
  reset_fake(0);
  ezcore_session *s = load_core(core, "fast-forward core");
  if (!s) return;
  ezcore_loop *loop = start_loop(s);
  if (loop) {
    bool result = false;
    CHECK(apply(loop, ezcore_loop_control_fast_forward(loop, 4), &result) &&
              result,
          "fast-forward 4x applied");
    /* Attach after fast-forward is on, so every frame counted below is in a
     * batch of four. */
    CHECK(ezcore_video_attach(s, &g_fake, EXPECTED_W, EXPECTED_H),
          "window attached during fast-forward");
    ezcore_loop_statistics base;
    CHECK(ezcore_loop_stats(loop, &base), "base stats before the batch run");
    uint64_t target = base.frames_run + 80;
    CHECK(wait_for_frames(loop, target, 6.0) >= target,
          "loop ran eighty fast-forward frames");
    ezcore_loop_statistics after;
    CHECK(ezcore_loop_stats(loop, &after), "stats after the fast-forward run");
    ezcore_video_statistics vs;
    memset(&vs, 0, sizeof(vs));
    CHECK(ezcore_video_stats(s, &vs), "video stats after fast-forward");
    uint64_t ran = after.frames_run - base.frames_run;
    /* One present per completed batch, plus the partial batch the attach
     * landed in and one batch that can finish before stop joins the thread. */
    uint64_t limit = (ran + 3u) / 4u + 2u;
    CHECK(vs.presents > 0, "fast-forward still shows frames");
    CHECK(vs.presents <= limit,
          "fast-forward does not present more than about once per batch");
    CHECK(vs.presents * 2u < ran,
          "fast-forward presents far fewer frames than it runs");
    ezcore_loop_stop(loop);
    ezcore_video_detach(s);
  }
  ezcore_unload(s);
}

static void test_detach_during_present(const char *core) {
  reset_fake(4);
  ezcore_session *s = load_core(core, "detach core");
  if (!s) return;
  ezcore_loop *loop = start_loop(s);
  if (loop) {
    unsigned overlaps = 0;
    const unsigned rounds = 30;
    for (unsigned i = 0; i < rounds; i++) {
      CHECK(ezcore_video_attach(s, &g_fake, EXPECTED_W, EXPECTED_H),
            "window attached for a detach round");
      /* Wait until a present is inside the window lock, then detach while it
       * is copying. Detach must wait for the copy instead of releasing the
       * buffer under it. */
      const double start = now_seconds();
      bool seen = false;
      while (now_seconds() - start < 0.2) {
        if (atomic_load(&g_fake.in_present) != 0) {
          seen = true;
          break;
        }
        nap_ms(1);
      }
      if (seen) overlaps++;
      ezcore_video_detach(s);
      CHECK(atomic_load(&g_fake.in_present) == 0,
            "detach returned only after the present finished");
      nap_ms(1);
    }
    CHECK(overlaps > 0, "at least one detach raced an in-flight present");
    CHECK(atomic_load(&g_fake.release_during_present) == 0,
          "no window was released while a present was using it");
    CHECK(atomic_load(&g_fake.acquired) == (int)rounds &&
              atomic_load(&g_fake.released) == (int)rounds,
          "one release for each acquire across attach/detach rounds");

    /* Re-attaching over an active slot drops the old reference first, and a
     * failed geometry releases the reference it just took. */
    int base_acquired = atomic_load(&g_fake.acquired);
    int base_released = atomic_load(&g_fake.released);
    CHECK(ezcore_video_attach(s, &g_fake, EXPECTED_W, EXPECTED_H),
          "first attach of the re-attach check");
    CHECK(ezcore_video_attach(s, &g_fake, 128, 128),
          "second attach replaces the first");
    ezcore_video_detach(s);
    CHECK(atomic_load(&g_fake.acquired) == base_acquired + 2 &&
              atomic_load(&g_fake.released) == base_released + 2,
          "re-attaching releases once per acquire");
    g_fake.geometry_fail = true;
    CHECK(!ezcore_video_attach(s, &g_fake, EXPECTED_W, EXPECTED_H),
          "attach fails when the window refuses geometry");
    ezcore_video_detach(s);
    CHECK(atomic_load(&g_fake.acquired) == base_acquired + 3 &&
              atomic_load(&g_fake.released) == base_released + 3,
          "a failed attach still releases the reference it took");
    ezcore_loop_stop(loop);
  }
  ezcore_unload(s);
}

int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr,
            "usage: test_video_loop <synth core> <dynamic-AV core>\n");
    return 9;
  }
  test_every_frame_reaches_window(argv[1]);
  test_size_change_followed(argv[2]);
  test_fast_forward_present_limit(argv[1]);
  test_detach_during_present(argv[1]);
  free(g_fake.pixels);
  if (failures) {
    printf("video loop: %d failure(s)\n", failures);
    return 1;
  }
  printf("ok: loop presents every frame and follows size changes\n");
  printf("ok: fast-forward presentation is limited and detach waits\n");
  return 0;
}
