// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_play_audio.c -- the play harness's sound statistics must measure sound.
 *
 * The harness's audio accumulator (ezplay.c) is compiled in here with its
 * file-local names mapped, so this test measures exactly the code a play run
 * uses, not a copy of it. The synthetic sequences are the shapes a core's
 * output takes, generated here (no game content):
 *
 *   - silence with a DC level is not sound,
 *   - DC plus a real tone is,
 *   - a slow ramp of the level is not sound: it carries power, but it is a
 *     drift, not something a listener hears,
 *   - the same ramp plus a tone is sound,
 *   - and longest_silent_run is counted on the same corrected signal: an
 *     inaudible offset is not a break in silence, a tone is.
 *
 * The first two are also run against a plain mean-square RMS, the old rule,
 * to show it passes the DC case: the test proves the new rule is stronger,
 * not that it is different.
 *
 * Exit: 0 = pass, 1 = a check failed, 9 = usage.
 */
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "ezcore_runtime.h"

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

/* The harness's accumulator, under its own code with its own names. */
#define drain_audio play_audio_drain
#define audio_acc play_audio_acc
#define audio_acc_start play_audio_acc_start
#define audio_push play_audio_push
#include "ezplay_audio.inc"

#define CHECK(cond, msg)                                                       \
  do {                                                                         \
    if (!(cond)) { fprintf(stderr, "FAIL: %s\n", msg); return 1; }               \
    printf("ok: %s\n", msg);                                                     \
  } while (0)

#define RATE 44100.0
#define CHUNK 4096

/* Pushes n stereo frames from one generator into a fresh accumulator. */
typedef double (*gen_t)(uint64_t i);

static void feed(audio_acc *a, gen_t gen, uint64_t n) {
  audio_acc_start(a, RATE);
  int16_t buf[CHUNK * 2];
  uint64_t i = 0;
  while (i < n) {
    uint64_t chunk = n - i < CHUNK ? n - i : CHUNK;
    for (uint64_t k = 0; k < chunk; k++) {
      double v = gen(i + k);
      if (v > 1.0) v = 1.0;
      if (v < -1.0) v = -1.0;
      int16_t sample = (int16_t)(v * 32767.0);
      buf[k * 2] = sample;
      buf[k * 2 + 1] = sample;
    }
    play_audio_push(buf, chunk, a);
    i += chunk;
  }
}

static double rms_of(const audio_acc *a) {
  return a->measured ? sqrt(a->sum_sq / (double)a->measured) : 0.0;
}

static double dc_of(const audio_acc *a) {
  return a->dc_samples ? a->dc_sum / (double)a->dc_samples : 0.0;
}

/* The old rule: mean square of the raw signal. */
static double plain_rms;

static void feed_plain(gen_t gen, uint64_t n) {
  double sum = 0.0;
  for (uint64_t i = 0; i < n; i++) {
    double v = gen(i);
    if (v > 1.0) v = 1.0;
    if (v < -1.0) v = -1.0;
    sum += v * v;
  }
  plain_rms = sqrt(sum / (double)n);
}

static double gen_silence(uint64_t i) { (void)i; return 0.0; }
static double gen_dc(uint64_t i) { (void)i; return 0.5; }
static double gen_dc_tone(uint64_t i) {
  return 0.5 + 0.25 * sin(2.0 * M_PI * 440.0 * (double)i / RATE);
}
/* Full scale over five seconds, held after: a drift, not a tone. */
static double gen_ramp(uint64_t i) {
  double total = 5.0 * RATE;
  return (double)i < total ? (double)i / total : 1.0;
}
static double gen_ramp_tone(uint64_t i) {
  return gen_ramp(i) + 0.25 * sin(2.0 * M_PI * 440.0 * (double)i / RATE);
}

int main(void) {
  const uint64_t frames = (uint64_t)(8.0 * RATE); /* eight seconds */
  audio_acc a;

  feed(&a, gen_silence, frames);
  CHECK(rms_of(&a) == 0.0, "silence measures as silence");

  feed(&a, gen_dc, frames);
  CHECK(rms_of(&a) < 0.005, "a DC level alone is not sound");
  CHECK(fabs(dc_of(&a) - 0.5) < 0.01, "the DC offset is reported");
  feed_plain(gen_dc, frames);
  CHECK(plain_rms > 0.4, "a plain mean square wrongly calls the DC level sound");

  feed(&a, gen_dc_tone, frames);
  CHECK(rms_of(&a) > 0.005, "a tone on the DC level is sound");
  CHECK(fabs(dc_of(&a) - 0.5) < 0.01, "the DC offset is still reported beside it");

  feed(&a, gen_ramp, frames);
  CHECK(rms_of(&a) < 0.005, "a slow ramp of the level is not sound");
  feed_plain(gen_ramp, frames);
  CHECK(plain_rms > 0.1, "a plain mean square wrongly calls the ramp sound");

  feed(&a, gen_ramp_tone, frames);
  CHECK(rms_of(&a) > 0.005, "a tone on the ramp is sound");

  /* longest_silent_run follows the same signal: the DC level is one long
   * silence, the tone is not silence at all. */
  feed(&a, gen_dc, frames);
  CHECK((uint64_t)a.longest > frames / 2, "an inaudible DC level counts as silence");
  feed(&a, gen_dc_tone, frames);
  CHECK((uint64_t)a.longest < (uint64_t)(RATE / 10.0),
        "a tone breaks the silent run");

  printf("PASS\n");
  return 0;
}
