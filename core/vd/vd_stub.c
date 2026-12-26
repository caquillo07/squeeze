// Included by vd.c; do not compile separately.
#include <stdio.h>
#include "vd_trace.h"

size_t vd_backend_describe(char *buffer, size_t capacity) {
	trace_begin(zone, "vd_backend_describe");
	int length = snprintf(buffer, capacity, "stub (no decoding backend)");
	trace_end(zone);
	if (length < 0) {
		if (capacity > 0) {
			buffer[0] = '\0';
		}
		return 0;
	}
	return (size_t)length;
}

bool vd_heap_stats_get(vd_heap_stats *out) {
	*out = (vd_heap_stats){0};
	return false;
}

void vd_hello(void) {
	trace_begin(zone, "vd_hello");
	printf("[VD] backend unavailable (stub build)\n");
	trace_end(zone);
}

// Nothing opens without a backend, so no vd_media or vd_decoder ever exists and the calls
// that take one only have to link.
static vd_status vd_stub_unavailable(vd_error *error) {
	*error = (vd_error){"This build of Squeeze has no decoder (stub backend)"};
	return VD_ERROR;
}

vd_status vd_media_open(const vd_source *source, vd_media **out, vd_error *error) {
	(void)source;
	*out = NULL;
	return vd_stub_unavailable(error);
}

void vd_media_close(vd_media *media) {
	(void)media;
}

void vd_media_video_info(const vd_media *media, vd_video_info *out) {
	(void)media;
	*out = (vd_video_info){0};
}

void vd_media_audio_info(const vd_media *media, vd_audio_info *out) {
	(void)media;
	*out = (vd_audio_info){0};
}

void vd_media_select(vd_media *media, bool video, bool audio) {
	(void)media;
	(void)video;
	(void)audio;
}

vd_status vd_media_read(vd_media *media, vd_packet *out, vd_error *error) {
	(void)media;
	*out = (vd_packet){0};
	return vd_stub_unavailable(error);
}

void vd_packet_release(vd_packet *packet) {
	(void)packet;
}

vd_status vd_media_seek(vd_media *media, int64_t pts, vd_error *error) {
	(void)media;
	(void)pts;
	return vd_stub_unavailable(error);
}

vd_status vd_media_rewind(vd_media *media, vd_error *error) {
	(void)media;
	return vd_stub_unavailable(error);
}

vd_status vd_decoder_open(const vd_media *media, vd_stream stream, vd_decoder **out, vd_error *error) {
	(void)media;
	(void)stream;
	*out = NULL;
	return vd_stub_unavailable(error);
}

void vd_decoder_close(vd_decoder *decoder) {
	(void)decoder;
}

void vd_decoder_flush(vd_decoder *decoder) {
	(void)decoder;
}

vd_status vd_decoder_send(vd_decoder *decoder, const vd_packet *packet, vd_error *error) {
	(void)decoder;
	(void)packet;
	return vd_stub_unavailable(error);
}

vd_status vd_decoder_receive_picture(vd_decoder *decoder, vd_frame *out, vd_error *error) {
	(void)decoder;
	*out = (vd_frame){0};
	return vd_stub_unavailable(error);
}

vd_status vd_decoder_copy_picture(vd_decoder *decoder, uint32_t *pixels, size_t capacity, vd_error *error) {
	(void)decoder;
	(void)pixels;
	(void)capacity;
	return vd_stub_unavailable(error);
}

vd_status vd_decoder_receive_sound(
	vd_decoder *decoder, float *samples, int32_t capacity, vd_frame *out, vd_error *error
) {
	(void)decoder;
	(void)samples;
	(void)capacity;
	*out = (vd_frame){0};
	return vd_stub_unavailable(error);
}
