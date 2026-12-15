// Host side of iDroid's DigitalMic (9d2171f, MicLink.java) for the ikernel engine, native and without the app:
// makes <dir>/mic-demand.fifo and <dir>/mic-pcm.fifo (0600, before iOS boots: audiomxd opens them once), and while
// audiomxd keeps writing demand bytes records 48 kHz mono (VOICE_RECOGNITION) and writes it as stereo S16 to mic-pcm.
// 200 ms without demand closes the recorder. Usage: micbridge [dir] (default /data/local/tmp/oneios).
#include <aaudio/AAudio.h>
#include <dlfcn.h>
#include <errno.h>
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
    if (!mic) {
      struct pollfd p = {demand, POLLIN, 0};
      if (poll(&p, 1, -1) < 0 && errno != EINTR) return 1;
    }
    if (read(demand, req, sizeof req) > 0) last = now_ms();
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
      int v = mono[i] / 8;  // headroom: iOS's input chain adds its own gain
      if (fade + i < 48) v = v * (fade + i) / 48;
      out[(lead + i) * 2] = out[(lead + i) * 2 + 1] = (int16_t)v;
    }
    if (write(pcm, out, (size_t)(lead + n) * 4) < 0 && errno != EAGAIN) {
      fprintf(stderr, "micbridge: write: %s\n", strerror(errno));
    }
    if (fade < 48) fade += n;
  }
}
