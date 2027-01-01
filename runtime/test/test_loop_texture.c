// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_loop_texture.c — the desktop texture fed by the runtime run loop.
 *
 * Part one runs a core that changes its picture size every few frames while
 * one thread publishes to the texture and another reads it as fast as they
 * can; every picture read must be one whole frame. Part two models a display
 * reading at 60 Hz against a 60 fps loop: no frame may be lost after the
 * first second, a slow reader must be counted, and fast-forward's intentional
 * skips must not count as lost.
 *
 * Exit: 0 = pass, 1-9 = step that failed.
 */
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#if defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#else
#include <pthread.h>
#endif

#include "ezcore_runtime.h"
#include "ezcore_video_texture.h"

#define CHECK(cond, msg)                                                       \
  do {                                                                         \
    if (!(cond)) {                                                             \
      fprintf(stderr, "FAIL: %s\n", msg);                                      \
      return 1;                                                                \
    }                                                                          \
    printf("ok: %s\n", msg);                                                   \
  } while (0)

static double now_seconds(void) {
#if defined(_WIN32)
  LARGE_INTEGER freq, counter;
  QueryPerformanceFrequency(&freq);
  QueryPerformanceCounter(&counter);
  return freq.QuadPart ? (double)counter.QuadPart / (double)freq.QuadPart : 0.0;
#else
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
#endif
}

static void nap_seconds(double seconds) {
  if (seconds <= 0.0) return;
#if defined(_WIN32)
  Sleep((DWORD)(seconds * 1000.0 + 0.5));
#else
  struct timespec ts;
  ts.tv_sec = (time_t)seconds;
  ts.tv_nsec = (long)((seconds - (double)ts.tv_sec) * 1e9);
  if (ts.tv_nsec < 0) ts.tv_nsec = 0;
  nanosleep(&ts, NULL);
#endif
}

#if defined(_WIN32)
typedef HANDLE test_thread;
typedef DWORD(WINAPI *test_thread_proc)(LPVOID);
static bool thread_start(test_thread *out, test_thread_proc proc, void *arg) {
  *out = CreateThread(NULL, 0, proc, arg, 0, NULL);
  return *out != NULL;
}
static void thread_join(test_thread thread) {
  WaitForSingleObject(thread, INFINITE);
  CloseHandle(thread);
}
#else
typedef pthread_t test_thread;
typedef void *(*test_thread_proc)(void *);
static bool thread_start(test_thread *out, test_thread_proc proc, void *arg) {
  return pthread_create(out, NULL, proc, arg) == 0;
}
static void thread_join(test_thread thread) { pthread_join(thread, NULL); }
#endif

typedef struct {
  ezcore_video_texture *texture;
  ezcore_session *session;
  _Atomic int stop;
  _Atomic uint64_t published;
  _Atomic uint64_t checked;
  _Atomic int bad_frames;
} bridge_workers;

static void publish_as_fast_as_possible(bridge_workers *work) {
  while (!atomic_load_explicit(&work->stop, memory_order_acquire)) {
    if (ezcore_video_texture_publish_session(work->texture, work->session))
      atomic_fetch_add_explicit(&work->published, 1, memory_order_relaxed);
  }
}

static void read_as_fast_as_possible(bridge_workers *work) {
  while (!atomic_load_explicit(&work->stop, memory_order_acquire)) {
    uint32_t w = 0, h = 0;
    const uint8_t *pixels = ezcore_video_texture_pixels(work->texture, &w, &h);
    if (!pixels || w == 0 || h == 0) continue;
    const size_t count = (size_t)w * h;
    bool torn = false;
    const uint8_t r = pixels[0], g = pixels[1], b = pixels[2];
    if (pixels[3] != 255) torn = true;
    for (size_t i = 1; i < count && !torn; i++) {
      const uint8_t *p = pixels + i * 4;
      if (p[0] != r || p[1] != g || p[2] != b || p[3] != 255) torn = true;
    }
    if (torn) atomic_fetch_add_explicit(&work->bad_frames, 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&work->checked, 1, memory_order_relaxed);
  }
}

#if defined(_WIN32)
static DWORD WINAPI publish_main(LPVOID arg) {
  publish_as_fast_as_possible((bridge_workers *)arg);
  return 0;
}
static DWORD WINAPI read_main(LPVOID arg) {
  read_as_fast_as_possible((bridge_workers *)arg);
  return 0;
}
#else
static void *publish_main(void *arg) {
  publish_as_fast_as_possible((bridge_workers *)arg);
  return NULL;
}
static void *read_main(void *arg) {
  read_as_fast_as_possible((bridge_workers *)arg);
  return NULL;
}
#endif

static ezcore_session *open_core(const char *path) {
  char err[512] = {0};
  ezcore_session *session = ezcore_load(path, err, sizeof(err));
  if (!session) {
    fprintf(stderr, "FAIL: load core %s: %s\n", path, err);
    return NULL;
  }
  if (!ezcore_init(session) ||
      !ezcore_load_game(session, "/dev/null", NULL, 0)) {
    fprintf(stderr, "FAIL: core %s did not start\n", path);
    ezcore_unload(session);
    return NULL;
  }
  return session;
}

static bool wait_control(ezcore_loop *loop, uint64_t token, bool *result) {
  return token != 0 && ezcore_loop_control_wait(loop, token, 2000, result);
}

/* A display reading at `hz`, decoding the synthetic core's frame counter from
 * the first pixel so every frame it saw can be counted. */
typedef struct {
  uint64_t reads;
  uint64_t changes;
  uint32_t last;
} display_reader;

static void display_read_once(ezcore_loop *loop, display_reader *reader) {
  unsigned w = 0, h = 0;
  const uint32_t *pixels = ezcore_loop_frame(loop, &w, &h);
  if (!pixels || w == 0 || h == 0) return;
  uint32_t value = pixels[0];
  ezcore_loop_frame_release(loop);
  if (reader->reads == 0 || value != reader->last) reader->changes++;
  reader->last = value;
  reader->reads++;
}

/* Reads at `hz` until `until_seconds` on the monotonic clock. */
static void display_run(ezcore_loop *loop, display_reader *reader, double hz,
                        double until_seconds) {
  double next = now_seconds();
  for (;;) {
    display_read_once(loop, reader);
    next += 1.0 / hz;
    double wait = next - now_seconds();
    if (wait > 0.0) nap_seconds(wait);
    if (now_seconds() >= until_seconds) break;
  }
}

static int check_texture_under_resize(const char *resizing_core) {
  ezcore_session *session = open_core(resizing_core);
  if (!session) return 1;
  ezcore_loop_config config;
  memset(&config, 0, sizeof(config));
  config.target_fps = 300;
  config.audio_backend = EZCORE_AUDIO_BACKEND_NONE;
  char err[512] = {0};
  ezcore_loop *loop = ezcore_loop_start(session, &config, err, sizeof(err));
  if (!loop) {
    fprintf(stderr, "FAIL: start loop: %s\n", err);
    ezcore_unload(session);
    return 1;
  }
  ezcore_video_texture *texture = ezcore_video_texture_create();
  if (!texture) {
    ezcore_loop_stop(loop);
    ezcore_unload(session);
    fprintf(stderr, "FAIL: texture bridge not created\n");
    return 1;
  }

  bridge_workers work;
  memset(&work, 0, sizeof(work));
  work.texture = texture;
  work.session = session;
  atomic_init(&work.stop, 0);
  atomic_init(&work.published, 0);
  atomic_init(&work.checked, 0);
  atomic_init(&work.bad_frames, 0);

  test_thread publisher, reader;
  if (!thread_start(&publisher, publish_main, &work) ||
      !thread_start(&reader, read_main, &work)) {
    fprintf(stderr, "FAIL: worker threads not started\n");
    ezcore_video_texture_destroy(texture);
    ezcore_loop_stop(loop);
    ezcore_unload(session);
    return 1;
  }
  const double deadline = now_seconds() + 4.0;
  while (now_seconds() < deadline &&
         atomic_load_explicit(&work.published, memory_order_relaxed) < 120)
    nap_seconds(0.005);
  atomic_store_explicit(&work.stop, 1, memory_order_release);
  thread_join(publisher);
  thread_join(reader);

  uint64_t published = atomic_load(&work.published);
  uint64_t checked = atomic_load(&work.checked);
  int bad = atomic_load(&work.bad_frames);
  printf("resize: published=%llu checked=%llu torn=%d\n",
         (unsigned long long)published, (unsigned long long)checked, bad);
  ezcore_video_texture_destroy(texture);
  ezcore_loop_stop(loop);
  ezcore_unload(session);
  CHECK(published >= 40, "the loop published resized frames to the texture");
  CHECK(checked > 0, "the renderer read snapshots while frames were published");
  CHECK(bad == 0, "every picture read was one whole frame");
  return 0;
}

static int check_display_rate_reader(const char *synth_core) {
  ezcore_session *session = open_core(synth_core);
  if (!session) return 1;
  ezcore_loop_config config;
  memset(&config, 0, sizeof(config));
  config.target_fps = 60;
  config.audio_backend = EZCORE_AUDIO_BACKEND_NONE;
  char err[512] = {0};
  ezcore_loop *loop = ezcore_loop_start(session, &config, err, sizeof(err));
  if (!loop) {
    fprintf(stderr, "FAIL: start loop: %s\n", err);
    ezcore_unload(session);
    return 1;
  }

  display_reader reader;
  memset(&reader, 0, sizeof(reader));
  /* The first second is the window opening: the measurement starts after it. */
  display_run(loop, &reader, 60.0, now_seconds() + 1.0);
  /* Short rounds, and one good round is enough: other work on this computer can
   * delay either thread at any time, but a loop that loses frames by itself
   * loses them in every round. */
  bool fast_ok = false;
  bool p99_ok = false;
  double last_p99_ms = 0.0;
  for (unsigned round = 0; round < 8 && !fast_ok; round++) {
    /* The reader and the loop run at the same rate. If both happened to tick
     * at the same moment, the smallest delay would skip a frame. Read halfway
     * between two frames, so that only a real delay does. */
    uint64_t changes = reader.changes;
    while (reader.changes == changes) {
      nap_seconds(0.0005);
      display_read_once(loop, &reader);
    }
    nap_seconds(0.5 / 60.0);
    display_read_once(loop, &reader);
    ezcore_loop_statistics before, after;
    changes = reader.changes;
    bool counted = ezcore_loop_stats(loop, &before);
    display_run(loop, &reader, 60.0, now_seconds() + 2.5);
    counted = ezcore_loop_stats(loop, &after) && counted;
    if (!counted) break;
    const uint64_t frames_run = after.frames_run - before.frames_run;
    const uint64_t dropped = after.dropped_frames - before.dropped_frames;
    const uint64_t shown = reader.changes - changes;
    last_p99_ms = after.frame_p99_ms;
    printf("display60: frames=%llu shown=%llu dropped=%llu p99=%.2fms\n",
           (unsigned long long)frames_run, (unsigned long long)shown,
           (unsigned long long)dropped, last_p99_ms);
    p99_ok = last_p99_ms > 0.0 && last_p99_ms < 20.0;
    fast_ok = frames_run >= 120 && dropped == 0 && shown + 3 >= frames_run &&
              p99_ok;
  }
  bool got = fast_ok;

  /* A slow reader cannot keep up: the loop replaces frames it never pinned. */
  uint64_t slow_dropped = 0;
  if (got) {
    ezcore_loop_statistics slow_before, slow_after;
    got = ezcore_loop_stats(loop, &slow_before);
    display_run(loop, &reader, 10.0, now_seconds() + 0.8);
    got = got && ezcore_loop_stats(loop, &slow_after);
    if (got)
      slow_dropped = slow_after.dropped_frames - slow_before.dropped_frames;
  }
  printf("display10: dropped=%llu\n", (unsigned long long)slow_dropped);
  got = got && slow_dropped > 0;

  /* Fast-forward runs several frames per period on purpose: the display can
   * only show the last of each batch and none of those skips is a fault. */
  uint64_t ff_dropped = 1, ff_frames = 0;
  if (got) {
    display_run(loop, &reader, 60.0, now_seconds() + 0.3);
    ezcore_loop_statistics ff_before, ff_after;
    bool result = false;
    got = ezcore_loop_stats(loop, &ff_before) &&
          wait_control(loop, ezcore_loop_control_fast_forward(loop, 4), &result) &&
          result;
    display_run(loop, &reader, 60.0, now_seconds() + 0.8);
    got = got && ezcore_loop_stats(loop, &ff_after);
    if (got) {
      ff_dropped = ff_after.dropped_frames - ff_before.dropped_frames;
      ff_frames = ff_after.frames_run - ff_before.frames_run;
    }
  }
  printf("fast-forward: frames=%llu dropped=%llu\n",
         (unsigned long long)ff_frames, (unsigned long long)ff_dropped);
  bool result = false;
  wait_control(loop, ezcore_loop_control_fast_forward(loop, 1), &result);
  ezcore_loop_stop(loop);
  ezcore_unload(session);
  CHECK(fast_ok,
        "a 60 Hz reader keeps up with a 60 fps loop after the first second with zero drops");
  CHECK(p99_ok, "p99 frame time stays below 20 ms");
  CHECK(slow_dropped > 0, "a slow reader is counted as losing frames");
  CHECK(got, "fast-forward control and statistics available");
  CHECK(ff_frames > 120, "fast-forward produced more frames than display refreshes");
  CHECK(ff_dropped == 0, "fast-forward skips are not counted as lost");
  return 0;
}

int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr,
            "usage: test_loop_texture <resizing core> <synthetic core>\n");
    return 9;
  }
  if (check_texture_under_resize(argv[1]) != 0) return 1;
  if (check_display_rate_reader(argv[2]) != 0) return 1;
  printf("PASS: loop texture\n");
  return 0;
}
