/*
 * spotplay: play an Ogg Vorbis stream from stdin on ALSA, with integer-only decoding.
 *
 * librespot runs with --passthrough and --backend pipe, so it writes Spotify's Ogg Vorbis
 * stream (one chained logical stream per track) to stdout without decoding it. The
 * Gramofon's CPU has no FPU, so decoding happens here with Tremor (fixed point).
 *
 * - The sound card is opened on the first decoded audio and closed after IDLE_MS of silence
 *   on stdin (pause, stop), so AirPlay can use it in between.
 * - Volume: the file named by -v holds an integer 0..65535 (librespot's volume, written by
 *   its --onevent hook). It is re-read when its mtime changes and mapped to a 60 dB log curve.
 * - Output is S32 native endian (the ath79-i2s PCM accepts only S32), 44.1 kHz stereo.
 *
 * Usage: spotplay [-D alsa-device] [-v volume-file]
 */
#include <alsa/asoundlib.h>
#include <errno.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <tremor/ivorbisfile.h>

#define IDLE_MS 1500
#define FRAMES 1024

static const char *device = "hw:0,0";
static const char *volfile = "/tmp/spotify-volume";
static snd_pcm_t *pcm;
static int32_t gain_q16 = 65536; /* applied to 16-bit samples, result fits S32 after << 16 */
static time_t vol_mtime;
static long long last_vol_check_ms;

static long long now_ms(void) {
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void log_msg(const char *m, const char *d) { fprintf(stderr, "spotplay: %s%s%s\n", m, d ? ": " : "", d ? d : ""); }

static void pcm_close(void) {
	if (!pcm) return;
	snd_pcm_drain(pcm);
	snd_pcm_close(pcm);
	pcm = NULL;
	log_msg("sound card released", NULL);
}

static int pcm_open(int rate, int channels) {
	int err = snd_pcm_open(&pcm, device, SND_PCM_STREAM_PLAYBACK, 0);
	if (err < 0) { pcm = NULL; log_msg("cannot open sound card (busy with AirPlay?)", snd_strerror(err)); return -1; }
	err = snd_pcm_set_params(pcm, SND_PCM_FORMAT_S32, SND_PCM_ACCESS_RW_INTERLEAVED, channels, rate, 0, 250000);
	if (err < 0) { log_msg("cannot configure sound card", snd_strerror(err)); snd_pcm_close(pcm); pcm = NULL; return -1; }
	log_msg("sound card opened", NULL);
	return 0;
}

static void check_volume(void) {
	long long t = now_ms();
	if (t - last_vol_check_ms < 300) return;
	last_vol_check_ms = t;
	struct stat st;
	if (stat(volfile, &st) != 0 || st.st_mtime == vol_mtime) return;
	vol_mtime = st.st_mtime;
	FILE *f = fopen(volfile, "r");
	if (!f) return;
	long v = -1;
	if (fscanf(f, "%ld", &v) == 1 && v >= 0 && v <= 65535) {
		/* computed only when the volume changes, so soft-float cost is irrelevant */
		double db = v == 0 ? -1000.0 : 60.0 * ((double)v / 65535.0 - 1.0);
		gain_q16 = v == 0 ? 0 : (int32_t)(65536.0 * pow(10.0, db / 20.0) + 0.5);
	}
	fclose(f);
}

/* Tremor read callback: wait for stdin with a timeout so an idle stream releases the card. */
static size_t read_cb(void *ptr, size_t size, size_t nmemb, void *src) {
	(void)src;
	struct pollfd p = { .fd = 0, .events = POLLIN };
	for (;;) {
		int r = poll(&p, 1, pcm ? IDLE_MS : -1);
		if (r > 0) break;
		if (r == 0) pcm_close();
		else if (errno != EINTR) return 0;
	}
	ssize_t n = read(0, ptr, size * nmemb);
	return n > 0 ? (size_t)n / size : 0;
}

static void write_frames(const int16_t *in, int frames, int channels, int rate) {
	static int32_t out[FRAMES * 2];
	if (!pcm && pcm_open(rate, channels) < 0) return; /* drop audio while the card is busy */
	check_volume();
	for (int i = 0; i < frames * channels; i++) out[i] = (int32_t)(((int64_t)in[i] * gain_q16));
	const int32_t *p = out;
	while (frames > 0) {
		snd_pcm_sframes_t w = snd_pcm_writei(pcm, p, frames);
		if (w < 0) {
			if (snd_pcm_recover(pcm, (int)w, 1) < 0) { log_msg("write failed", snd_strerror((int)w)); pcm_close(); return; }
			continue;
		}
		p += w * channels;
		frames -= (int)w;
	}
}

int main(int argc, char **argv) {
	int opt;
	while ((opt = getopt(argc, argv, "D:v:")) != -1) {
		if (opt == 'D') device = optarg;
		else if (opt == 'v') volfile = optarg;
		else { fprintf(stderr, "usage: %s [-D device] [-v volume-file]\n", argv[0]); return 2; }
	}
	signal(SIGPIPE, SIG_IGN);
	ov_callbacks cb = { read_cb, NULL, NULL, NULL };
	static int16_t buf[FRAMES * 2];
	for (;;) {
		OggVorbis_File vf;
		/* datasource must be non-NULL or vorbisfile treats the stream as empty; read_cb ignores it */
		int oerr = ov_open_callbacks(stdin, &vf, NULL, 0, cb);
		if (oerr < 0) {
			char e[16]; snprintf(e, sizeof e, "%d", oerr);
			log_msg("no Ogg Vorbis headers here, skipping ahead", e);
			/* not at a stream start (or EOF): skip ahead until headers come round again */
			if (feof(stdin)) return 0;
			char junk[4096];
			if (read_cb(junk, 1, sizeof junk, NULL) == 0) return 0;
			continue;
		}
		vorbis_info *vi = ov_info(&vf, -1);
		int rate = vi ? (int)vi->rate : 44100, channels = vi ? vi->channels : 2, cur = -1;
		for (;;) {
			int bs;
			long n = ov_read(&vf, (char *)buf, sizeof buf, &bs);
			if (n == 0) { ov_clear(&vf); pcm_close(); return 0; } /* librespot closed the pipe */
			if (n == OV_HOLE) continue;
			if (n < 0) { log_msg("stream error, resynchronising", NULL); break; }
			if (bs != cur) { /* new chained stream: a new track */
				cur = bs;
				vi = ov_info(&vf, -1);
				if (vi && ((int)vi->rate != rate || vi->channels != channels)) {
					pcm_close();
					rate = (int)vi->rate; channels = vi->channels;
				}
			}
			write_frames(buf, (int)(n / (2 * channels)), channels, rate);
		}
		ov_clear(&vf);
	}
}
