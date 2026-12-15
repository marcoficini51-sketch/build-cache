// Host side of iDroid's DigitalMic (9d2171f, MicLink.java) for the ikernel engine, native and without the app:
// makes <dir>/mic-demand.fifo and <dir>/mic-pcm.fifo (0600, before iOS boots: audiomxd opens them once), and while
// audiomxd keeps writing demand bytes records 48 kHz mono (VOICE_RECOGNITION) and writes it as stereo S16 to mic-pcm.
// 200 ms without demand closes the recorder. Usage: micbridge [dir] (default /data/local/tmp/oneios).
#include <aaudio/AAudio.h>
#include <dlfcn.h>
#include <errno.h>
#include <stdlib.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static long long now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

static int make_fifo(const char *path) {
  struct stat st;
  if (lstat(path, &st) == 0 && (!S_ISFIFO(st.st_mode) || (st.st_mode & 07777) != 0600) && unlink(path) != 0) return -1;
  if (mkfifo(path, 0600) != 0 && errno != EEXIST) return -1;
  return chmod(path, 0600);
}

// Without system_server an MMAP stream waits forever for scheduling_policy (as oneios-audio's mmap_off says):
// AAudio_setMMapPolicy(NEVER) is a system API of libaaudio, looked up because the NDK does not declare it.
static void mmap_never(void) {
  int (*set)(int) = (int (*)(int))dlsym(RTLD_DEFAULT, "AAudio_setMMapPolicy");
  if (set) set(1 /* AAUDIO_POLICY_NEVER */);
  else fprintf(stderr, "micbridge: no AAudio_setMMapPolicy\n");
}

static AAudioStream *open_mic(void) {
  AAudioStreamBuilder *b;
  AAudioStream *s = NULL;
  if (AAudio_createStreamBuilder(&b) != AAUDIO_OK) return NULL;
  AAudioStreamBuilder_setDirection(b, AAUDIO_DIRECTION_INPUT);
  AAudioStreamBuilder_setSampleRate(b, 48000);
  AAudioStreamBuilder_setChannelCount(b, 1);
  AAudioStreamBuilder_setFormat(b, AAUDIO_FORMAT_PCM_I16);
  AAudioStreamBuilder_setInputPreset(b, AAUDIO_INPUT_PRESET_VOICE_RECOGNITION);
  AAudioStreamBuilder_setSharingMode(b, AAUDIO_SHARING_MODE_SHARED);
  AAudioStreamBuilder_setPerformanceMode(b, AAUDIO_PERFORMANCE_MODE_NONE);
  aaudio_result_t r = AAudioStreamBuilder_openStream(b, &s);
  AAudioStreamBuilder_delete(b);
  if (r != AAUDIO_OK) {
    fprintf(stderr, "micbridge: open: %s\n", AAudio_convertResultToText(r));
    return NULL;
  }
  if ((r = AAudioStream_requestStart(s)) != AAUDIO_OK) {
    fprintf(stderr, "micbridge: start: %s\n", AAudio_convertResultToText(r));
    AAudioStream_close(s);
    return NULL;
  }
  fprintf(stderr, "micbridge: recording %d Hz, %d ch\n", AAudioStream_getSampleRate(s), AAudioStream_getChannelCount(s));
  return s;
}

int main(int argc, char **argv) {
  const char *dir = argc > 1 ? argv[1] : "/data/local/tmp/oneios";
  // shortcut: keep=1 holds Android's mic open all the time (Android silences a capture started without system_server);
  // costs the mic indicator and a little power, upgrade by opening it only around a session.
  int keep = !(argc > 2 && argv[2][0] == '0');
  char demand_path[256], pcm_path[256];
  snprintf(demand_path, sizeof demand_path, "%s/mic-demand.fifo", dir);
  snprintf(pcm_path, sizeof pcm_path, "%s/mic-pcm.fifo", dir);
  if (make_fifo(demand_path) || make_fifo(pcm_path)) {
    perror("micbridge: fifo");
    return 1;
  }
  int demand = open(demand_path, O_RDWR | O_NONBLOCK | O_CLOEXEC);
  if (demand < 0) {
    perror("micbridge: demand");
    return 1;
  }
  mmap_never();
  fprintf(stderr, "micbridge: ready in %s\n", dir);
  char req[4096];
  int16_t mono[480];
  int16_t out[960 * 2];  // 10 ms of lead silence + one read, stereo
  AAudioStream *mic = NULL;
  int pcm = -1, fade = 0;
  long long last = 0;
  for (;;) {
    if (!mic && !keep) {
      struct pollfd p = {demand, POLLIN, 0};
      if (poll(&p, 1, -1) < 0 && errno != EINTR) return 1;
    }
    ssize_t got = read(demand, req, sizeof req);
    if (got > 0) {
      last = now_ms();
      static long ev[128];
      static long long evshown;
      for (ssize_t i = 0; i < got; i++) ev[req[i] & 127]++;
      for (ssize_t i = 0; i < got; i++)
        if (strchr("STst", req[i])) fprintf(stderr, "micbridge: driver event %c\n", req[i]);
      if (now_ms() - evshown >= 1000) {
        fprintf(stderr, "micbridge: driver 1 s: %ld reads with data, %ld empty\n", ev['R'], ev['E']);
        ev['R'] = ev['E'] = 0;
        evshown = now_ms();
      }
    }
    if (keep && !mic && !(mic = open_mic())) { usleep(500000); continue; }
    if (keep && mic && (!last || now_ms() - last > 200)) {  // nobody listening: drain the recorder, send nothing
      last = 0;
      if (pcm >= 0) { close(pcm); pcm = -1; fprintf(stderr, "micbridge: idle\n"); }
      aaudio_result_t d = AAudioStream_read(mic, mono, 480, 20 * 1000000LL);
      if (d < 0) { AAudioStream_close(mic); mic = NULL; usleep(100000); }
      else if (d == 0) usleep(5000);
      continue;
    }
    if (keep && mic && pcm < 0) {
      pcm = open(pcm_path, O_WRONLY | O_NONBLOCK | O_CLOEXEC);
      if (pcm < 0) { last = 0; continue; }
      fade = 0;
      fprintf(stderr, "micbridge: sending\n");
    }
    if (!last || now_ms() - last > 200) {
      last = 0;
      if (mic) {
        AAudioStream_close(mic);
        mic = NULL;
        close(pcm);
        pcm = -1;
        fprintf(stderr, "micbridge: idle\n");
      }
      continue;
    }
    if (!mic) {
      pcm = open(pcm_path, O_WRONLY | O_NONBLOCK | O_CLOEXEC);  // ENXIO: audiomxd has not opened it (yet)
      if (pcm < 0 || !(mic = open_mic())) {
        if (pcm >= 0) close(pcm);
        pcm = -1;
        last = 0;
        usleep(100000);
        continue;
      }
      fade = 0;
    }
    aaudio_result_t n = AAudioStream_read(mic, mono, 480, 20 * 1000000LL);
    if (n < 0) {
      fprintf(stderr, "micbridge: read: %s\n", AAudio_convertResultToText(n));
      AAudioStream_close(mic);
      mic = NULL;
      close(pcm);
      pcm = -1;
      continue;
    }
    if (n == 0) continue;
    // The first block goes with 10 ms of silence (the device's warm-up) and a 48-frame fade-in, as MicLink does.
    int lead = fade == 0 ? 480 : 0;
    memset(out, 0, sizeof out);
    for (int i = 0; i < n; i++) {
      int v = mono[i] * 8;  // the Android mic gives about -30 dBFS speech: x8 (+18 dB), clipped
      if (v > 32767) v = 32767; else if (v < -32768) v = -32768;
      if (fade + i < 48) v = v * (fade + i) / 48;
      out[(lead + i) * 2] = out[(lead + i) * 2 + 1] = (int16_t)v;
    }
    ssize_t w = write(pcm, out, (size_t)(lead + n) * 4);
    static long frames, written, failed, peak;
    static long long shown;
    frames += n;
    if (w > 0) written += w; else failed++;
    for (int i = 0; i < n; i++) if (abs(mono[i]) > peak) peak = abs(mono[i]);
    if (now_ms() - shown >= 1000) {  // one line a second: what Android gave and what iOS took
      fprintf(stderr, "micbridge: 1 s: %ld frames, peak %ld, %ld bytes written, %ld writes refused (%s)\n", frames, peak,
              written, failed, w < 0 ? strerror(errno) : "ok");
      shown = now_ms();
      frames = written = failed = peak = 0;
    }
    if (fade < 48) fade += n;
  }
}
