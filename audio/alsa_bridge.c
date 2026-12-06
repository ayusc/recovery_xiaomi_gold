/*
 * Copyright (C) 2026 AERA Recovery Project contributors
 * SPDX-License-Identifier: Apache-2.0
 *
 * ALSA playback bridge for MT6833/MT6359 + SiPA speaker amp in recovery.
 * Implements the @aera-browser-audio-v1 ARPA (48kHz/2ch/S16_LE) protocol
 * and honors /tmp/aera-audio-volume (0..100).
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/un.h>
#include <unistd.h>
#include <sound/asound.h>

static const uid_t kBrowserUid = 99090;
static const uid_t kMediaUid = 99092;
static const uid_t kDoomUid = 99094;
static const uint32_t kMagic = 0x41525041U; /* "ARPA" */
static const uint32_t kRate = 48000U;
static const uint32_t kChannels = 2U;
static const uint32_t kBits = 16U;
static const char kSocketName[] = "aera-browser-audio-v1";
static const char kVolumePath[] = "/tmp/aera-audio-volume";
static const unsigned kPeriodFrames = 1024U;
static const unsigned kPeriods = 4U;

static volatile sig_atomic_t g_stop = 0;

static void Stop(int sig) {
  (void)sig;
  g_stop = 1;
}

static int ReadVolumePercent(int fallback) {
  const int fd = open(kVolumePath, O_RDONLY | O_CLOEXEC);
  if (fd < 0) return fallback;
  char buf[16];
  const ssize_t n = read(fd, buf, sizeof(buf) - 1);
  close(fd);
  if (n <= 0) return fallback;
  buf[n] = '\0';
  char* end = NULL;
  const long v = strtol(buf, &end, 10);
  if (end == buf) return fallback;
  if (v < 0) return 0;
  if (v > 100) return 100;
  return (int)v;
}

static void ScalePcmS16(uint8_t* buffer, size_t bytes, int vol_percent) {
  if (vol_percent >= 100) return;
  if (vol_percent <= 0) {
    memset(buffer, 0, bytes);
    return;
  }
  /* Perceptual quadratic curve with 16-bit fixed-point multiplier. */
  const int32_t gain_q15 = (vol_percent * vol_percent * 32768) / 10000;
  int16_t* samples = (int16_t*)buffer;
  const size_t count = bytes / sizeof(int16_t);
  for (size_t i = 0; i < count; i++) {
    samples[i] = (int16_t)(((int32_t)samples[i] * gain_q15) >> 15);
  }
}

static int ReadAll(int fd, void* output, size_t size) {
  uint8_t* cursor = (uint8_t*)output;
  while (size && !g_stop) {
    const ssize_t count = read(fd, cursor, size);
    if (count > 0) {
      cursor += count;
      size -= (size_t)count;
      continue;
    }
    if (count < 0 && errno == EINTR) continue;
    return 0;
  }
  return size == 0;
}

static void MaskSet(struct snd_mask* m, unsigned bit) {
  m->bits[bit / 32] |= (1U << (bit % 32));
}

static int SetCtlInt(int ctl_fd, const char* name, long val) {
  struct snd_ctl_elem_info info;
  memset(&info, 0, sizeof(info));
  snprintf((char*)info.id.name, sizeof(info.id.name), "%s", name);
  info.id.iface = SNDRV_CTL_ELEM_IFACE_MIXER;
  if (ioctl(ctl_fd, SNDRV_CTL_IOCTL_ELEM_INFO, &info) < 0) return -1;

  struct snd_ctl_elem_value ev;
  memset(&ev, 0, sizeof(ev));
  ev.id = info.id;
  for (unsigned i = 0; i < info.count && i < 128; i++) {
    ev.value.integer.value[i] = val;
  }
  return ioctl(ctl_fd, SNDRV_CTL_IOCTL_ELEM_WRITE, &ev);
}

static int SetCtlEnum(int ctl_fd, const char* name, const char* enum_name) {
  struct snd_ctl_elem_info info;
  memset(&info, 0, sizeof(info));
  snprintf((char*)info.id.name, sizeof(info.id.name), "%s", name);
  info.id.iface = SNDRV_CTL_ELEM_IFACE_MIXER;
  if (ioctl(ctl_fd, SNDRV_CTL_IOCTL_ELEM_INFO, &info) < 0) return -1;
  if (info.type != SNDRV_CTL_ELEM_TYPE_ENUMERATED) return -1;

  int found = -1;
  const unsigned items = info.value.enumerated.items;
  for (unsigned i = 0; i < items; i++) {
    info.value.enumerated.item = i;
    if (ioctl(ctl_fd, SNDRV_CTL_IOCTL_ELEM_INFO, &info) == 0 &&
        strcmp(info.value.enumerated.name, enum_name) == 0) {
      found = (int)i;
      break;
    }
  }
  if (found < 0) return -1;

  struct snd_ctl_elem_value ev;
  memset(&ev, 0, sizeof(ev));
  ev.id = info.id;
  for (unsigned i = 0; i < info.count && i < 128; i++) {
    ev.value.enumerated.item[i] = (unsigned)found;
  }
  return ioctl(ctl_fd, SNDRV_CTL_IOCTL_ELEM_WRITE, &ev);
}

static void EnsureSipaFirmwareLoaded(void) {
  static int attempted = 0;
  if (attempted) return;
  attempted = 1;

  const int cmd_fd = open("/dev/sipa_cmd", O_RDWR | O_CLOEXEC);
  if (cmd_fd < 0) return;

  struct __attribute__((packed)) {
    uint8_t len;
    char fwname[50];
  } req;
  memset(&req, 0, sizeof(req));
  req.len = 8;
  memcpy(req.fwname, "sipa.bin", 9);
  (void)ioctl(cmd_fd, 0x403310a0U, &req);
  close(cmd_fd);
  usleep(50000);
}

static void SetSpeakerRoute(int ctl_fd, int enable) {
  if (ctl_fd < 0) return;
  if (enable) {
    SetCtlInt(ctl_fd, "ADDA_DL_GAIN", 65535);
    SetCtlInt(ctl_fd, "Lineout Volume", 0);
    SetCtlInt(ctl_fd, "ADDA_DL_CH1 DL1_CH1", 1);
    SetCtlInt(ctl_fd, "ADDA_DL_CH2 DL1_CH2", 1);
    SetCtlEnum(ctl_fd, "DAC In Mux", "Normal Path");
    SetCtlEnum(ctl_fd, "LOL Mux", "Playback_L_DAC");
    SetCtlInt(ctl_fd, "Ext_Speaker_Amp Switch", 1);
    SetCtlEnum(ctl_fd, "SpkrLeft Sipa Audio Scene", "Playback");
    SetCtlEnum(ctl_fd, "SpkrLeft Sipa Power", "On");
  } else {
    SetCtlEnum(ctl_fd, "SpkrLeft Sipa Power", "Off");
    SetCtlInt(ctl_fd, "Ext_Speaker_Amp Switch", 0);
    SetCtlEnum(ctl_fd, "LOL Mux", "Open");
    SetCtlInt(ctl_fd, "ADDA_DL_CH1 DL1_CH1", 0);
    SetCtlInt(ctl_fd, "ADDA_DL_CH2 DL1_CH2", 0);
  }
}

static int OpenAlsaPlayback(void) {
  const int pcm_fd = open("/dev/snd/pcmC0D0p", O_RDWR | O_CLOEXEC);
  if (pcm_fd < 0) return -1;

  struct snd_pcm_hw_params params;
  memset(&params, 0, sizeof(params));
  for (int i = 0; i <= SNDRV_PCM_HW_PARAM_LAST_MASK; i++) {
    memset(&params.masks[i - SNDRV_PCM_HW_PARAM_FIRST_MASK], 0xff,
           sizeof(struct snd_mask));
  }
  for (int i = SNDRV_PCM_HW_PARAM_FIRST_INTERVAL;
       i <= SNDRV_PCM_HW_PARAM_LAST_INTERVAL; i++) {
    struct snd_interval* iv =
        &params.intervals[i - SNDRV_PCM_HW_PARAM_FIRST_INTERVAL];
    iv->min = 0;
    iv->max = ~0U;
  }
  params.rmask = ~0U;
  params.info = ~0U;

  memset(&params.masks[SNDRV_PCM_HW_PARAM_ACCESS - SNDRV_PCM_HW_PARAM_FIRST_MASK],
         0, sizeof(struct snd_mask));
  MaskSet(&params.masks[SNDRV_PCM_HW_PARAM_ACCESS - SNDRV_PCM_HW_PARAM_FIRST_MASK],
          SNDRV_PCM_ACCESS_RW_INTERLEAVED);

  memset(&params.masks[SNDRV_PCM_HW_PARAM_FORMAT - SNDRV_PCM_HW_PARAM_FIRST_MASK],
         0, sizeof(struct snd_mask));
  MaskSet(&params.masks[SNDRV_PCM_HW_PARAM_FORMAT - SNDRV_PCM_HW_PARAM_FIRST_MASK],
          SNDRV_PCM_FORMAT_S16_LE);

  struct snd_interval* ch =
      &params.intervals[SNDRV_PCM_HW_PARAM_CHANNELS - SNDRV_PCM_HW_PARAM_FIRST_INTERVAL];
  ch->min = ch->max = kChannels;
  ch->integer = 1;

  struct snd_interval* rate =
      &params.intervals[SNDRV_PCM_HW_PARAM_RATE - SNDRV_PCM_HW_PARAM_FIRST_INTERVAL];
  rate->min = rate->max = kRate;
  rate->integer = 1;

  struct snd_interval* psize =
      &params.intervals[SNDRV_PCM_HW_PARAM_PERIOD_SIZE - SNDRV_PCM_HW_PARAM_FIRST_INTERVAL];
  psize->min = psize->max = kPeriodFrames;
  psize->integer = 1;

  struct snd_interval* periods =
      &params.intervals[SNDRV_PCM_HW_PARAM_PERIODS - SNDRV_PCM_HW_PARAM_FIRST_INTERVAL];
  periods->min = periods->max = kPeriods;
  periods->integer = 1;

  if (ioctl(pcm_fd, SNDRV_PCM_IOCTL_HW_PARAMS, &params) < 0) {
    close(pcm_fd);
    return -1;
  }

  struct snd_pcm_sw_params sw;
  memset(&sw, 0, sizeof(sw));
  sw.period_step = 1;
  sw.avail_min = kPeriodFrames;
  sw.start_threshold = kPeriodFrames;
  sw.stop_threshold = kPeriodFrames * kPeriods;
  sw.boundary = kPeriodFrames * kPeriods;
  while (sw.boundary * 2 <= (1UL << 30)) sw.boundary *= 2;
  (void)ioctl(pcm_fd, SNDRV_PCM_IOCTL_SW_PARAMS, &sw);

  if (ioctl(pcm_fd, SNDRV_PCM_IOCTL_PREPARE) < 0) {
    close(pcm_fd);
    return -1;
  }
  return pcm_fd;
}

static void StreamClient(int client) {
  struct ucred credentials = {0};
  socklen_t credentials_size = sizeof(credentials);
  if (getsockopt(client, SOL_SOCKET, SO_PEERCRED, &credentials,
                 &credentials_size) != 0 ||
      credentials_size != sizeof(credentials) ||
      (credentials.uid != kBrowserUid && credentials.uid != kMediaUid &&
       credentials.uid != kDoomUid)) {
    return;
  }

  uint32_t hello[4] = {0};
  if (!ReadAll(client, hello, sizeof(hello)) || hello[0] != kMagic ||
      hello[1] != kRate || hello[2] != kChannels || hello[3] != kBits) {
    return;
  }

  EnsureSipaFirmwareLoaded();

  const int ctl_fd = open("/dev/snd/controlC0", O_RDWR | O_CLOEXEC);
  SetSpeakerRoute(ctl_fd, 1);

  const int pcm_fd = OpenAlsaPlayback();
  const size_t frame_bytes = kChannels * (kBits / 8U);
  const size_t chunk_bytes = kPeriodFrames * frame_bytes;
  uint8_t buffer[kPeriodFrames * 4U];
  size_t filled = 0;
  int volume = ReadVolumePercent(50);
  unsigned chunk_counter = 0;

  while (!g_stop) {
    const ssize_t count = read(client, buffer + filled, chunk_bytes - filled);
    if (count < 0) {
      if (errno == EINTR) continue;
      break;
    }
    if (count == 0) break;
    filled += (size_t)count;
    if (filled < chunk_bytes) continue;

    if ((chunk_counter++ & 1U) == 0) {
      volume = ReadVolumePercent(volume);
    }
    ScalePcmS16(buffer, chunk_bytes, volume);

    if (pcm_fd >= 0) {
      struct snd_xferi xfer;
      memset(&xfer, 0, sizeof(xfer));
      xfer.buf = buffer;
      xfer.frames = kPeriodFrames;
      if (ioctl(pcm_fd, SNDRV_PCM_IOCTL_WRITEI_FRAMES, &xfer) < 0) {
        if (errno == EPIPE || errno == ESTRPIPE) {
          (void)ioctl(pcm_fd, SNDRV_PCM_IOCTL_PREPARE);
          (void)ioctl(pcm_fd, SNDRV_PCM_IOCTL_WRITEI_FRAMES, &xfer);
        }
      }
    }
    filled = 0;
  }

  if (pcm_fd >= 0) {
    if (filled >= frame_bytes) {
      volume = ReadVolumePercent(volume);
      ScalePcmS16(buffer, filled, volume);
      memset(buffer + filled, 0, chunk_bytes - filled);
      struct snd_xferi xfer;
      memset(&xfer, 0, sizeof(xfer));
      xfer.buf = buffer;
      xfer.frames = kPeriodFrames;
      (void)ioctl(pcm_fd, SNDRV_PCM_IOCTL_WRITEI_FRAMES, &xfer);
    }
    (void)ioctl(pcm_fd, SNDRV_PCM_IOCTL_DRAIN);
    close(pcm_fd);
  }

  SetSpeakerRoute(ctl_fd, 0);
  if (ctl_fd >= 0) close(ctl_fd);
}

int main(int argc, char** argv) {
  if (argc != 2 || strcmp(argv[1], "--browser-audio") != 0 || getuid() != 0) {
    fprintf(stderr,
            "Usage (root recovery only): aera-audio-bridge --browser-audio\n");
    return 64;
  }

  signal(SIGPIPE, SIG_IGN);
  signal(SIGTERM, Stop);
  signal(SIGINT, Stop);
  prctl(PR_SET_PDEATHSIG, SIGTERM, 0, 0, 0);

  const int server = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (server < 0) return 70;
  struct sockaddr_un address = {0};
  address.sun_family = AF_UNIX;
  memcpy(address.sun_path + 1, kSocketName, sizeof(kSocketName) - 1);
  const socklen_t address_size = (socklen_t)(
      offsetof(struct sockaddr_un, sun_path) + 1 + sizeof(kSocketName) - 1);
  if (bind(server, (const struct sockaddr*)&address, address_size) != 0 ||
      listen(server, 1) != 0) {
    close(server);
    return 70;
  }

  while (!g_stop) {
    const int client = accept4(server, NULL, NULL, SOCK_CLOEXEC);
    if (client < 0) {
      if (errno == EINTR) continue;
      break;
    }
    StreamClient(client);
    close(client);
  }

  close(server);
  return 0;
}
