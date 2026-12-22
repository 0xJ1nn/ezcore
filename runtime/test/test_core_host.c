// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_core_host.c — drives ezcore_core_host over its pipe protocol (P6).
 *
 * The question this answers is the one crash containment exists for: when a core
 * crashes, does only the process hosting it die? The test spawns the host as
 * a child, talks to it exactly as the app will (length-prefixed frames on its
 * stdin/stdout), and checks three things:
 *
 *   1. A well-behaved core (synth) works end to end through the protocol:
 *      open, frames with real pixels and audio, a held button, save/restore,
 *      option read-back, and a clean close (exit 0).
 *   2. A core that faults mid-frame (crash_libretro, EZCORE_CRASH_AFTER=3)
 *      kills the HOST, which this process observes as EOF on the pipe and a
 *      signal death from waitpid -- while this process carries on. That
 *      survival is the containment property.
 *   3. If the app goes away (its end of the pipe closes) the host exits by
 *      itself instead of lingering as an orphan.
 *
 * The host is a separate process on every platform: POSIX forks and execs,
 * Windows uses CreateProcess with two anonymous pipes. A Windows fault shows
 * up as an exit code (0xC0000005, access violation) where POSIX reports
 * WIFSIGNALED/SIGSEGV; child_death_kind() below is the one place that
 * difference lives, so every assertion reads the same on both.
 *
 * Exit: 0 pass, 1 a check failed, 9 usage.
 */
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#include <windows.h>
#include "test_env_util.h"
#define ACCESS_VIOLATION 0xC0000005u
#else
#include <signal.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

#include "../host/ezcore_core_host_protocol.h"

/* Directories handed to the core in OPEN. The test gets them from its
 * environment (EZCORE_TEST_DIRS, set by CMake to the build tree) so a core
 * that writes its own files cannot put them in the working directory, and
 * falls back to the temp directory when run by hand. */
static const char *test_subdir(const char *fallback, char *buf, size_t len,
                               const char *name) {
  const char *root = getenv("EZCORE_TEST_DIRS");
  if (!root || !root[0]) root = fallback;
  snprintf(buf, len, "%s/%s", root, name);
  return buf;
}

#define CHECK(cond, msg)                                                       \
  do {                                                                         \
    if (!(cond)) {                                                             \
      fprintf(stderr, "FAIL: %s\n", msg);                                      \
      return 1;                                                                \
    } else {                                                                   \
      printf("ok: %s\n", msg);                                                 \
    }                                                                          \
  } while (0)

typedef struct {
#ifdef _WIN32
  PROCESS_INFORMATION pi;
  int has_pi;
#else
  pid_t pid;
#endif
  int to_host;   /* write end: the host's stdin */
  int from_host; /* read end: the host's protocol output */
} host_t;

#ifdef _WIN32

/* Windows spawn: CreateProcessA with two anonymous pipes, wrapped so the
 * caller sees file descriptors and talks to the host with read()/write(),
 * exactly as the POSIX branch does. stdin/stdout are inherited into the
 * child; the CRT in the child serves the fds whether or not it was built
 * against the same CRT. */
static int spawn_host(const char *host_path, const char *crash_after,
                      host_t *h) {
  SECURITY_ATTRIBUTES sa = {sizeof(sa), NULL, TRUE};
  HANDLE in_r = NULL, in_w = NULL, out_r = NULL, out_w = NULL;
  h->to_host = -1;
  h->from_host = -1;
  h->has_pi = 0;
  if (!CreatePipe(&in_r, &in_w, &sa, 0)) return -1;
  if (!CreatePipe(&out_r, &out_w, &sa, 0)) {
    CloseHandle(in_r); CloseHandle(in_w);
    return -1;
  }
  /* Only the child's ends are inherited; ours stay private. */
  SetHandleInformation(in_w, HANDLE_FLAG_INHERIT, 0);
  SetHandleInformation(out_r, HANDLE_FLAG_INHERIT, 0);

  STARTUPINFOA si;
  PROCESS_INFORMATION pi;
  memset(&si, 0, sizeof(si));
  memset(&pi, 0, sizeof(pi));
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESTDHANDLES;
  si.hStdInput = in_r;
  si.hStdOutput = out_w;
  si.hStdError = GetStdHandle(STD_ERROR_HANDLE);

  /* CreateProcess wants a writable command line; quote the executable. */
  char cmdline[1024];
  snprintf(cmdline, sizeof(cmdline), "\"%s\"", host_path);

  /* The environment is inherited, then edited through the test shim so the
   * child alone carries (or lacks) EZCORE_CRASH_AFTER before it starts: it
   * reads the trigger in retro_load_game. Undo the edit right after the
   * spawn so later cases are not contaminated. */
  char prev[256] = {0};
  int restore_prev = 0;
  const char *old = getenv("EZCORE_CRASH_AFTER");
  if (old) { snprintf(prev, sizeof(prev), "%s", old); restore_prev = 1; }
  if (crash_after) test_setenv("EZCORE_CRASH_AFTER", crash_after);
  else test_unsetenv("EZCORE_CRASH_AFTER");

  BOOL ok = CreateProcessA(NULL, cmdline, NULL, NULL, TRUE, 0, NULL, NULL,
                           &si, &pi);
  if (restore_prev) test_setenv("EZCORE_CRASH_AFTER", prev);
  else test_unsetenv("EZCORE_CRASH_AFTER");

  CloseHandle(in_r);
  CloseHandle(out_w);
  if (!ok) {
    CloseHandle(in_w); CloseHandle(out_r);
    return -1;
  }
  CloseHandle(pi.hThread);
  h->pi = pi;
  h->has_pi = 1;
  /* _open_osfhandle takes ownership of the HANDLE; from here the pipe is a
   * CRT fd and closes with close(). */
  h->to_host = _open_osfhandle((intptr_t)in_w, _O_BINARY);
  h->from_host = _open_osfhandle((intptr_t)out_r, _O_BINARY);
  if (h->to_host == -1 || h->from_host == -1) {
    TerminateProcess(pi.hProcess, 1);
    CloseHandle(pi.hProcess);
    h->has_pi = 0;
    return -1;
  }
  return 0;
}

#else

static int spawn_host(const char *host_path, const char *crash_after,
                      host_t *h) {
  int in[2], out[2];
  h->to_host = -1;
  h->from_host = -1;
  if (pipe(in) || pipe(out)) return -1;
  pid_t pid = fork();
  if (pid < 0) return -1;
  if (pid == 0) {
    dup2(in[0], 0);
    dup2(out[1], 1);
    close(in[0]); close(in[1]); close(out[0]); close(out[1]);
    if (crash_after) setenv("EZCORE_CRASH_AFTER", crash_after, 1);
    else unsetenv("EZCORE_CRASH_AFTER");
    execl(host_path, host_path, (char *)NULL);
    _exit(127);
  }
  close(in[0]);
  close(out[1]);
  h->pid = pid;
  h->to_host = in[1];
  h->from_host = out[0];
  return 0;
}

#endif

/* ---- waiting for the host ---- */

/* How the host process ended, in the vocabulary both platforms share: a
 * normal exit with its code, or a fault with the POSIX signal number /
 * Windows exception code. WIFEXITED/WIFSIGNALED and GetExitCodeProcess say
 * the same thing in different words; this is the only place that translates
 * them, so the assertions below read identically everywhere. */
typedef struct {
  int exited;
  int code;
} host_end_t;

#ifdef _WIN32
static host_end_t host_reap(host_t *h) {
  host_end_t end = {0, -1};
  if (!h->has_pi) return end;
  WaitForSingleObject(h->pi.hProcess, INFINITE);
  DWORD code = 0;
  if (GetExitCodeProcess(h->pi.hProcess, &code)) {
    /* NTSTATUS-shaped codes (>= 0xC0000000) are exception terminations,
     * which is what a faulting core turns into here. */
    end.exited = code < 0xC0000000u;
    end.code = (int)code;
  }
  CloseHandle(h->pi.hProcess);
  h->has_pi = 0;
  return end;
}
#else
static host_end_t host_reap(host_t *h) {
  host_end_t end = {0, -1};
  int status = 0;
  waitpid(h->pid, &status, 0);
  if (WIFEXITED(status)) {
    end.exited = 1;
    end.code = WEXITSTATUS(status);
  } else if (WIFSIGNALED(status)) {
    end.exited = 0;
    end.code = WTERMSIG(status);
  }
  return end;
}
#endif

/* ---- tiny little-endian message builder / reader ---- */

typedef struct {
  uint8_t buf[1 << 16];
  size_t len;
} msg_t;

static void put_u8(msg_t *m, uint8_t v) { m->buf[m->len++] = v; }
static void put_u32(msg_t *m, uint32_t v) {
  for (int i = 0; i < 4; i++) m->buf[m->len++] = (uint8_t)(v >> (8 * i));
}
static void put_str(msg_t *m, const char *s) {
  uint32_t n = (uint32_t)strlen(s);
  put_u32(m, n);
  memcpy(m->buf + m->len, s, n);
  m->len += n;
}

static int write_all(int fd, const void *p, size_t n) {
  const uint8_t *b = p;
  while (n) {
#ifdef _WIN32
    int w = _write(fd, b, (unsigned)(n > 1u << 20 ? 1u << 20 : n));
#else
    ssize_t w = write(fd, b, n);
#endif
    if (w < 0 && errno == EINTR) continue;
    if (w <= 0) return -1;
    b += w; n -= (size_t)w;
  }
  return 0;
}

static int read_all(int fd, void *p, size_t n) {
  uint8_t *b = p;
  while (n) {
#ifdef _WIN32
    int r = _read(fd, b, (unsigned)(n > 1u << 20 ? 1u << 20 : n));
#else
    ssize_t r = read(fd, b, n);
#endif
    if (r < 0 && errno == EINTR) continue;
    if (r <= 0) return -1; /* EOF: the host is gone */
    b += r; n -= (size_t)r;
  }
  return 0;
}

static uint32_t get_u32(const uint8_t *p) {
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
         ((uint32_t)p[3] << 24);
}

/* Sends one request; reads one response into *resp (malloc'd, caller frees).
 * Returns the status byte, or -1 if the host died before answering. */
static int call(host_t *h, const msg_t *req, uint8_t **resp, uint32_t *len) {
  uint8_t hdr[4];
  uint32_t n = (uint32_t)req->len;
  for (int i = 0; i < 4; i++) hdr[i] = (uint8_t)(n >> (8 * i));
  if (write_all(h->to_host, hdr, 4) || write_all(h->to_host, req->buf, n))
    return -1;
  if (read_all(h->from_host, hdr, 4)) return -1;
  uint32_t rn = get_u32(hdr);
  if (rn == 0) return -1;
  uint8_t *body = malloc(rn);
  if (!body || read_all(h->from_host, body, rn)) { free(body); return -1; }
  *resp = body;
  *len = rn;
  return body[0];
}

static int open_core(host_t *h, const char *core, uint8_t **resp,
                     uint32_t *len) {
  char sysdir[1024], savedir[1024];
  const char *tmp = getenv("TMPDIR");
  test_subdir(tmp && tmp[0] ? tmp : "/tmp", sysdir, sizeof(sysdir),
              "ezcore-core-host-system");
  test_subdir(tmp && tmp[0] ? tmp : "/tmp", savedir, sizeof(savedir),
              "ezcore-core-host-save");
  msg_t m = {.len = 0};
  put_u8(&m, EZH_OP_OPEN);
  put_str(&m, core);
  put_str(&m, "/dev/null"); /* content: synthetic cores need none */
  /* Absolute, and outside the checkout: a core's own files must land in the
   * directories the host names, never in the working directory (the runtime
   * test `core_dirs` checks the same contract in-process). */
  put_str(&m, sysdir);
  put_str(&m, savedir);
  put_u32(&m, 0); /* no options */
  put_u32(&m, 0); /* no save carry-over entries */
  return call(h, &m, resp, len);
}

/* Reads the trailing `can_save` flag out of an OPEN reply body. Returns -1
 * when the reply is too short to hold one, so an older host is visible as
 * "unknown" rather than silently "cannot save". */
static int open_can_save(const uint8_t *r, uint32_t n) {
  if (n < 2) return -1;
  uint32_t at = 1;                          /* status byte */
  uint32_t name_len = get_u32(r + at);      /* core name string */
  at += 4 + name_len;
  at += 4 + 4 + 8 + 8;                      /* w, h, fps, sample rate */
  uint32_t rejected = get_u32(r + at);
  at += 4;
  for (uint32_t i = 0; i < rejected && at + 4 <= n; i++) {
    at += 4 + get_u32(r + at);
  }
  if (at + 1 > n) return -1;
  return r[at] != 0;
}

static int test_good_core(const char *host, const char *synth) {
  host_t h;
  CHECK(spawn_host(host, NULL, &h) == 0, "host spawned");
  uint8_t *r = NULL;
  uint32_t n = 0;

  CHECK(open_core(&h, synth, &r, &n) == EZH_OK, "open synth core");
  CHECK(open_can_save(r, n) == 1, "OPEN reports that this core can save");
  free(r);

  msg_t m = {.len = 0};
  put_u8(&m, EZH_OP_FRAME);
  put_u32(&m, 1);
  CHECK(call(&h, &m, &r, &n) == EZH_OK, "frame request answered");
  CHECK(n >= 1 + 1 + 4 + 4 + 4 && r[1] == 1, "a frame came back");
  uint32_t w = get_u32(r + 2), hgt = get_u32(r + 6), rgba = get_u32(r + 10);
  CHECK(w == 256 && hgt == 240, "geometry is the synth core's 256x240");
  CHECK(rgba == w * hgt * 4, "rgba payload is width*height*4 bytes");
  uint32_t pcm = get_u32(r + 14 + rgba);
  CHECK(pcm > 0, "audio came back with the frame");
  free(r);

  m.len = 0;
  put_u8(&m, EZH_OP_BUTTON);
  put_u32(&m, 0); put_u32(&m, 0); put_u8(&m, 1);
  CHECK(call(&h, &m, &r, &n) == EZH_OK, "button accepted");
  free(r);

  m.len = 0;
  put_u8(&m, EZH_OP_SAVE);
  CHECK(call(&h, &m, &r, &n) == EZH_OK, "save state taken");
  uint32_t state_len = get_u32(r + 1);
  CHECK(state_len > 0 && n == 1 + 4 + state_len, "state bytes returned");
  msg_t rs = {.len = 0};
  put_u8(&rs, EZH_OP_RESTORE);
  put_u32(&rs, state_len);
  memcpy(rs.buf + rs.len, r + 5, state_len);
  rs.len += state_len;
  free(r);
  CHECK(call(&h, &rs, &r, &n) == EZH_OK, "state restored");
  free(r);

  m.len = 0;
  put_u8(&m, EZH_OP_OPTIONS);
  CHECK(call(&h, &m, &r, &n) == EZH_OK, "options read back");
  free(r);

  m.len = 0;
  put_u8(&m, EZH_OP_BOGUS_FOR_TEST);
  CHECK(call(&h, &m, &r, &n) == EZH_ERROR, "unknown op is an error, not a crash");
  free(r);

  m.len = 0;
  put_u8(&m, EZH_OP_CLOSE);
  CHECK(call(&h, &m, &r, &n) == EZH_OK, "close acknowledged");
  free(r);
  host_end_t end = host_reap(&h);
  CHECK(end.exited && end.code == 0, "host exits 0 on close");
  close(h.to_host);
  close(h.from_host);
  return 0;
}

static int test_crashing_core(const char *host, const char *crash) {
  host_t h;
  CHECK(spawn_host(host, "3", &h) == 0, "host spawned for crash core");
  uint8_t *r = NULL;
  uint32_t n = 0;
  CHECK(open_core(&h, crash, &r, &n) == EZH_OK, "crash core opens cleanly");
  free(r);

  int died_at = 0;
  for (int i = 1; i <= 10; i++) {
    msg_t m = {.len = 0};
    put_u8(&m, EZH_OP_FRAME);
    put_u32(&m, 1);
    int st = call(&h, &m, &r, &n);
    if (st < 0) { died_at = i; break; }
    free(r);
  }
  CHECK(died_at == 3, "host died on exactly the frame the core faults");
  host_end_t end = host_reap(&h);
  /* A fault is a signal death on POSIX and an exception exit code on
   * Windows; both mean the host process died instead of carrying on. */
  CHECK(!end.exited, "host death is not a clean exit");
#ifdef _WIN32
  CHECK(end.code == (int)ACCESS_VIOLATION,
        "the exit code is the core's access violation");
#else
  CHECK(end.code == SIGSEGV, "the signal is the core's SIGSEGV");
#endif
  printf("ok: this process is still running after the core crashed\n");
  close(h.to_host);
  close(h.from_host);
  return 0;
}

/* A core with no save states must say so at OPEN, before the app offers a
 * snapshot: the reply carries can_save = 0, and a SAVE attempt is an error
 * that names the reason instead of crashing or hanging. */
static int test_no_saves(const char *host, const char *core) {
  host_t h;
  CHECK(spawn_host(host, NULL, &h) == 0, "host spawned for no-save core");
  uint8_t *r = NULL;
  uint32_t n = 0;
  CHECK(open_core(&h, core, &r, &n) == EZH_OK, "no-save core opens cleanly");
  CHECK(open_can_save(r, n) == 0, "OPEN reports that this core cannot save");
  free(r);

  msg_t m = {.len = 0};
  put_u8(&m, EZH_OP_FRAME);
  put_u32(&m, 1);
  CHECK(call(&h, &m, &r, &n) == EZH_OK, "it still draws a frame");
  free(r);

  m.len = 0;
  put_u8(&m, EZH_OP_SAVE);
  CHECK(call(&h, &m, &r, &n) == EZH_ERROR,
        "an explicit SAVE is refused, not a crash");
  CHECK(n > 1 && strstr((char *)r + 1, "save states") != NULL,
        "the refusal names save states");
  free(r);

  m.len = 0;
  put_u8(&m, EZH_OP_CLOSE);
  CHECK(call(&h, &m, &r, &n) == EZH_OK, "close acknowledged");
  free(r);
  host_end_t end = host_reap(&h);
  CHECK(end.exited && end.code == 0,
        "host exits 0 after a no-save session");
  close(h.to_host);
  close(h.from_host);
  return 0;
}

static int test_parent_gone(const char *host, const char *synth) {
  host_t h;
  CHECK(spawn_host(host, NULL, &h) == 0, "host spawned for orphan check");
  uint8_t *r = NULL;
  uint32_t n = 0;
  CHECK(open_core(&h, synth, &r, &n) == EZH_OK, "open before parent leaves");
  free(r);
  close(h.to_host); /* the app vanished */
  host_end_t end = host_reap(&h);
  CHECK(end.exited && end.code == 0,
        "host exits cleanly when its input closes");
  close(h.from_host);
  return 0;
}

int main(int argc, char **argv) {
  if (argc < 5) {
    fprintf(stderr,
            "usage: test_core_host <host> <synth_core> <crash_core> "
            "<no-save_core>\n");
    return 9;
  }
#ifndef _WIN32
  signal(SIGPIPE, SIG_IGN); /* a dead host must surface as EOF, not kill us */
#endif
  if (test_good_core(argv[1], argv[2])) return 1;
  if (test_crashing_core(argv[1], argv[3])) return 1;
  if (test_no_saves(argv[1], argv[4])) return 1;
  if (test_parent_gone(argv[1], argv[2])) return 1;
  printf("PASS\n");
  return 0;
}
