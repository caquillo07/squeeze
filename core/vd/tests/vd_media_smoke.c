#include "vd.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Opens, reads, decodes and seeks tests/media/bars_bframes_aac.mp4 through the public API.
// See media/README.md for what is in it. Set by CMake.
#ifndef VD_TEST_MEDIA
#error "Define VD_TEST_MEDIA as the path of the test clip"
#endif

#define FrameCount 50
#define Width 64
#define Height 64

typedef struct memory_file {
	uint8_t *bytes;
	int64_t size;
	bool fail_reads;
} memory_file;

static int64_t memory_read(void *user, int64_t offset, void *buffer, int64_t length) {
	const memory_file *file = user;
	if (file->fail_reads) {
		return -1;
	}
	if (offset >= file->size) {
		return 0;
	}
	int64_t count = length < file->size - offset ? length : file->size - offset;
	memcpy(buffer, file->bytes + offset, (size_t)count);
	return count;
}

static uint8_t file_bytes[256 * 1024];
static uint32_t pixels[Width * Height];
// Smaller than what a packet decodes to, so sound has to come out in pieces.
#define SoundCapacity 700
static float samples[SoundCapacity * VD_SOUND_CHANNELS];

// Sends packets until the decoder has a picture. Returns VD_END after the last one.
static vd_status next_picture(vd_media *media, vd_decoder *decoder, vd_frame *frame) {
	vd_error error;
	for (;;) {
		vd_status status = vd_decoder_receive_picture(decoder, frame, &error);
		if (status != VD_NEEDS_PACKET) {
			assert(status != VD_ERROR);
			return status;
		}
		vd_packet packet;
		status = vd_media_read(media, &packet, &error);
		assert(status == VD_OK || status == VD_END);
		vd_status sent = vd_decoder_send(decoder, status == VD_OK ? &packet : NULL, &error);
		assert(sent == VD_OK);
		vd_packet_release(&packet);
	}
}

static void check_channel(uint32_t pixel, int shift, int expected) {
	int value = (int)(pixel >> shift & 255);
	assert(abs(value - expected) < 24);
}

static void check_pixel(int x, int red, int green, int blue) {
	uint32_t pixel = pixels[Height / 2 * Width + x];
	check_channel(pixel, 0, red);
	check_channel(pixel, 8, green);
	check_channel(pixel, 16, blue);
	assert(pixel >> 24 == 255);
}

int main(void) {
	FILE *clip = fopen(VD_TEST_MEDIA, "rb");
	assert(clip != NULL);
	memory_file file = {.bytes = file_bytes};
	file.size = (int64_t)fread(file_bytes, 1, sizeof(file_bytes), clip);
	assert(file.size > 0 && file.size < (int64_t)sizeof(file_bytes));
	(void)fclose(clip);

	vd_error error;
	vd_media *media = NULL;
	vd_source source = {.user = &file, .read = memory_read, .size = file.size};
	vd_status status = vd_media_open(&source, &media, &error);
	assert(status == VD_OK);

	vd_video_info video;
	vd_media_video_info(media, &video);
	assert(video.width == Width && video.height == Height && video.rotation == 0);
	assert(video.packet_count == FrameCount);
	assert(video.frames_per_second > 24.99 && video.frames_per_second < 25.01);
	vd_audio_info audio;
	vd_media_audio_info(media, &audio);
	assert(audio.present && audio.decodable && audio.ticks_per_second == 44100);
	assert(audio.track == 1 && audio.track_count == 1);
	printf("[VD] %s | %s | %s | %s\n", video.codec, video.pixel_format, video.color, audio.codec);

	// Packets come in decode order: a P frame before the two B frames that refer to it.
	const int64_t frame_ticks = video.ticks_per_second / 25;
	int video_packets = 0;
	int keyframes = 0;
	int b_frames = 0;
	int64_t last_dts = INT64_MIN;
	vd_packet packet;
	while ((status = vd_media_read(media, &packet, &error)) == VD_OK) {
		if (packet.stream == VD_STREAM_VIDEO) {
			assert(packet.dts > last_dts && packet.dts <= packet.pts);
			last_dts = packet.dts;
			video_packets += 1;
			keyframes += packet.keyframe ? 1 : 0;
			b_frames += packet.kind == VD_FRAME_B ? 1 : 0;
			assert(!packet.keyframe || packet.kind == VD_FRAME_I);
		}
		vd_packet_release(&packet);
	}
	assert(status == VD_END);
	assert(video_packets == FrameCount && keyframes == 3 && b_frames > 25);

	// Pictures come in the order they are shown, evenly spaced, with the right colors.
	vd_decoder *pictures = NULL;
	status = vd_decoder_open(media, VD_STREAM_VIDEO, &pictures, &error);
	assert(status == VD_OK);
	vd_media_select(media, true, false);
	status = vd_media_seek(media, 0, &error);
	assert(status == VD_OK);
	vd_frame frame;
	int shown = 0;
	while (next_picture(media, pictures, &frame) == VD_OK) {
		assert(frame.pts == shown * frame_ticks);
		status = vd_decoder_copy_picture(pictures, pixels, Width * Height, &error);
		assert(status == VD_OK);
		check_pixel(8, 255, 0, 0);
		check_pixel(24, 0, 255, 0);
		check_pixel(40, 0, 0, 255);
		check_pixel(56, 255, 255, 255);
		shown += 1;
	}
	assert(shown == FrameCount);
	status = vd_decoder_copy_picture(pictures, pixels, 1, &error);
	assert(status == VD_ERROR);

	// A seek lands on the keyframe at or before the time asked for.
	status = vd_media_seek(media, 33 * frame_ticks, &error);
	assert(status == VD_OK);
	vd_decoder_flush(pictures);
	assert(next_picture(media, pictures, &frame) == VD_OK);
	assert(frame.pts == 20 * frame_ticks && frame.kind == VD_FRAME_I);

	// All of the sound, resampled to 48 kHz.
	vd_decoder *sound = NULL;
	status = vd_decoder_open(media, VD_STREAM_AUDIO, &sound, &error);
	assert(status == VD_OK);
	vd_media_select(media, false, true);
	status = vd_media_seek(media, 0, &error);
	assert(status == VD_OK);
	int total = 0;
	float loudest = 0;
	int64_t next_pts = 0;
	for (;;) {
		status = vd_decoder_receive_sound(sound, samples, SoundCapacity, &frame, &error);
		if (status == VD_END) {
			break;
		}
		if (status == VD_NEEDS_PACKET) {
			vd_status read = vd_media_read(media, &packet, &error);
			assert(read == VD_OK || read == VD_END);
			vd_status sent = vd_decoder_send(sound, read == VD_OK ? &packet : NULL, &error);
			assert(sent == VD_OK);
			vd_packet_release(&packet);
			continue;
		}
		assert(status == VD_OK);
		for (int i = 0; i < frame.samples * VD_SOUND_CHANNELS; i += 1) {
			loudest = samples[i] > loudest ? samples[i] : loudest;
		}
		assert(frame.samples > 0 && frame.samples <= SoundCapacity);
		assert(llabs(frame.pts - next_pts) < audio.ticks_per_second / 1000);
		total += frame.samples;
		next_pts = (int64_t)total * audio.ticks_per_second / VD_SOUND_RATE;
	}
	assert(abs(total - 2 * VD_SOUND_RATE) < VD_SOUND_RATE / 100);
	assert(loudest > 0.05f && loudest < 0.5f);

	vd_decoder_close(sound);
	vd_decoder_close(pictures);
	vd_media_close(media);

	// Bad files say what is wrong and leave nothing behind.
	file.size = 1000;
	source.size = file.size;
	status = vd_media_open(&source, &media, &error);
	assert(status == VD_ERROR && media == NULL && error.message[0] != '\0');
	file.fail_reads = true;
	status = vd_media_open(&source, &media, &error);
	assert(status == VD_ERROR && media == NULL && error.message[0] != '\0');
	vd_heap_stats heap;
	assert(vd_heap_stats_get(&heap) && heap.live_bytes == 0);

	printf("[VD] media: %d pictures, %d B frames, %.2f s of sound\n", shown, b_frames, total / (double)VD_SOUND_RATE);
	return 0;
}
