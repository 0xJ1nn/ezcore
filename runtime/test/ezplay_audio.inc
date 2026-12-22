// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* ezplay_audio.inc -- the play harness's audio statistics, as one include.
 *
 * ezplay.c includes it as it is, and test_play_audio.c includes it with its
 * names mapped, so the test measures the same code a play run uses instead of
 * a copy that can drift from it. It is not a translation unit of its own: it
 * needs <math.h>, <stdint.h>, <string.h> and the audio_acc type defined here.
 *
 * Audio statistics of the measured part of a session.
 *
 * rms is taken on a high-passed signal, one filter per channel: a
 * first-order high-pass at 20 Hz, state kept across every window of the
 * session, so a constant offset (a DC level) and a slow drift of the level
 * are both removed. A mean removed per 100 ms window does not do that: an
 * offset that drifts inside the window survives it, and a drift is not
 * audible, so a core outputting silence with a wandering DC level would pass
 * a plain mean-square RMS. The filter's own settling time (about 100 ms) is
 * skipped before anything is measured.
 *
 * dc_offset is the plain mean of the unfiltered signal, reported beside the
 * RMS so a reader can tell a quiet signal from a loud offset.
 *
 * longest_silent_run counts, in samples, the longest stretch of the
 * high-passed signal whose every sample is below SILENCE_FLOOR -- the same
 * corrected signal the RMS is taken on, so an inaudible offset is not
 * silence and a quiet passage is.
 */
/* Audio statistics of the measured part of a session.
 *
 * rms is taken on a high-passed signal, one filter per channel: a
 * first-order high-pass at 20 Hz, state kept across every window of the
 * session, so a constant offset (a DC level) and a slow drift of the level
 * are both removed. A mean removed per 100 ms window does not do that: an
 * offset that drifts inside the window survives it, and a drift is not
 * audible, so a core outputting silence with a wandering DC level would pass
 * a plain mean-square RMS. The filter's own settling time (about 100 ms) is
 * skipped before anything is measured.
 *
 * dc_offset is the plain mean of the unfiltered signal, reported beside the
 * RMS so a reader can tell a quiet signal from a loud offset.
 *
 * longest_silent_run counts, in samples, the longest stretch of the
 * high-passed signal whose every sample is below SILENCE_FLOOR -- the same
 * corrected signal the RMS is taken on, so an inaudible offset is not
 * silence and a quiet passage is. */
typedef struct {
  double hp[2];         /* the running filter output, per channel */
  double prev_in[2];    /* the previous unfiltered sample, per channel */
  double sum_sq;        /* sum of the high-passed samples' squares */
  uint64_t measured;    /* high-passed samples measured, after settling */
  uint64_t seen;        /* samples pushed through the filter */
  uint64_t total;       /* stereo frames the core produced */
  double dc_sum;        /* sum of the measured unfiltered samples */
  uint64_t dc_samples;
  int silent, longest;
  double rate;          /* sample rate: the filter and the skip derive from it */
  uint64_t settle;      /* samples to skip at the start */
} audio_acc;

/* Below this, a high-passed sample is silence: one 16-bit step is
 * 1/32768, and dither and resampler ringing sit far below this. */
#define SILENCE_FLOOR (2.0 / 32768.0)
#define HP_CUTOFF_HZ 20.0
/* The settling skip at the start of the measured part: at 20 Hz one time
 * constant is 8 ms, so 100 ms is more than ten of them and the transient of
 * the filter starting is gone before the first sample is measured. */
#define HP_SETTLE_SECONDS 0.1

static void audio_acc_start(audio_acc *a, double rate) {
  memset(a, 0, sizeof(*a));
  a->rate = rate > 0 ? rate : 44100.0;
  a->settle = (uint64_t)(HP_SETTLE_SECONDS * a->rate);
}

static void audio_push(const int16_t *buf, size_t n, audio_acc *a) {
  /* The result's total_samples keeps its old meaning: interleaved s16
   * samples, two per stereo frame. */
  a->total += n * 2;
  /* The one-pole high-pass y[n] = c (y[n-1] + x[n] - x[n-1]), with
   * c = 1 / (1 + 2 pi fc / fs): unity gain well above the corner, zero at DC,
   * and a slow drift is DC to it. One filter per channel, state kept across
   * every window of the session.
   *
   * A core that repeats one sample also repeats it across the window
   * boundary, so the filter reaches its steady state within a few samples
   * and the skipped settling costs nothing of the measured part. */
  double c = 1.0 / (1.0 + 2.0 * 3.14159265358979323846 * HP_CUTOFF_HZ / a->rate);
  for (size_t i = 0; i < n; i++) {
    for (int ch = 0; ch < 2; ch++) {
      double x = (double)buf[i * 2 + ch] / 32768.0;
      double y = c * (a->hp[ch] + x - a->prev_in[ch]);
      a->hp[ch] = y;
      a->prev_in[ch] = x;
      a->seen++;
      if (a->seen <= a->settle) continue;
      a->sum_sq += y * y;
      a->measured++;
      a->dc_sum += x;
      a->dc_samples++;
      if (y > -SILENCE_FLOOR && y < SILENCE_FLOOR) {
        a->silent++;
        if (a->silent > a->longest) a->longest = a->silent;
      } else {
        a->silent = 0;
      }
    }
  }
}


