// Backend-private smoke test. Apps never include these headers.
#include <assert.h>
#include <stdio.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/cpu.h>
#include <libavutil/mem.h>
#include <stdint.h>
#include "vd.h"
#include <libavutil/frame.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>

int main(void) {
	// Format, decoder, and frame resources.
	{
		const AVInputFormat *mov = av_find_input_format("mov");
		assert(mov != NULL);

		// Raw PCM and FLAC need stream parameters to open, so finding them has to do.
		const enum AVCodecID found_ids[] = {
			AV_CODEC_ID_ALAC, AV_CODEC_ID_FLAC, AV_CODEC_ID_OPUS,
			AV_CODEC_ID_PCM_S16LE, AV_CODEC_ID_PCM_S16BE, AV_CODEC_ID_PCM_S24LE, AV_CODEC_ID_PCM_S24BE,
			AV_CODEC_ID_PCM_S32LE, AV_CODEC_ID_PCM_S32BE, AV_CODEC_ID_PCM_F32LE, AV_CODEC_ID_PCM_F32BE,
		};
		for (size_t i = 0; i < sizeof(found_ids) / sizeof(found_ids[0]); i += 1) {
			assert(avcodec_find_decoder(found_ids[i]) != NULL);
		}
		const enum AVCodecID codec_ids[] = {
			AV_CODEC_ID_H264, AV_CODEC_ID_HEVC,
			AV_CODEC_ID_AAC, AV_CODEC_ID_MP3, AV_CODEC_ID_AC3, AV_CODEC_ID_EAC3,
		};
		for (size_t i = 0; i < sizeof(codec_ids) / sizeof(codec_ids[0]); i += 1) {
			const AVCodec *codec = avcodec_find_decoder(codec_ids[i]);
			assert(codec != NULL);
			AVCodecContext *decoder = avcodec_alloc_context3(codec);
			assert(decoder != NULL);
			int err = avcodec_open2(decoder, codec, NULL);
			assert(err == 0);
			avcodec_free_context(&decoder);
		}

		AVFormatContext *format = avformat_alloc_context();
		assert(format != NULL);
		avformat_free_context(format);

		AVFrame *frame = av_frame_alloc();
		assert(frame != NULL);
		av_frame_free(&frame);
	}

	// One RGB pixel to RGBA. Buffers include padding for SIMD access.
	{
		struct SwsContext *scale = sws_getContext(
			1, 1, AV_PIX_FMT_RGB24,
			1, 1, AV_PIX_FMT_RGBA,
			SWS_POINT, NULL, NULL, NULL
		);
		assert(scale != NULL);

		uint8_t rgb[64] = {17, 34, 51};
		uint8_t rgba[64] = {0};
		const uint8_t *src[4] = {rgb};
		uint8_t *dst[4] = {rgba};
		int src_stride[4] = {3};
		int dst_stride[4] = {4};

		int rows = sws_scale(scale, src, src_stride, 0, 1, dst, dst_stride);
		assert(rows == 1);
		assert(rgba[0] == 17 && rgba[1] == 34 && rgba[2] == 51 && rgba[3] == 255);
		sws_freeContext(scale);
	}

	// Mono signed-16 PCM to float, without changing sample rate.
	{
		AVChannelLayout mono = AV_CHANNEL_LAYOUT_MONO;
		SwrContext *resample = NULL;
		int err = swr_alloc_set_opts2(
			&resample,
			&mono, AV_SAMPLE_FMT_FLT, 48000,
			&mono, AV_SAMPLE_FMT_S16, 48000,
			0, NULL
		);
		assert(err == 0 && resample != NULL);
		err = swr_init(resample);
		assert(err == 0);

		int16_t pcm[1] = {16384};
		float samples[1] = {0};
		const uint8_t *src[1] = {(const uint8_t *)pcm};
		uint8_t *dst[1] = {(uint8_t *)samples};

		int count = swr_convert(resample, dst, 1, src, 1);
		assert(count == 1);
		assert(samples[0] == 0.5f);
		swr_free(&resample);
	}

	// Allocator hooks: av_malloc goes through VD (--malloc-prefix=vd_), keeps FFmpeg's
	// SIMD alignment, and is counted.
	{
		vd_heap_stats before = {0};
		vd_heap_stats after = {0};
		assert(vd_heap_stats_get(&before));
		assert(before.allocations > 0); // the codec/format work above allocated
		size_t align = av_cpu_max_align();
		void *blocks[8] = {0};
		for (int i = 0; i < 8; i += 1) {
			blocks[i] = av_malloc((size_t)(1 + i * 1000));
			assert(blocks[i] != NULL);
			assert(((uintptr_t)blocks[i] % align) == 0);
		}
		blocks[0] = av_realloc(blocks[0], 100000);
		assert(blocks[0] != NULL);
		assert(vd_heap_stats_get(&after));
		assert(after.allocations == before.allocations + 9);
		assert(after.frees == before.frees + 1);
		assert(after.peak_live_bytes >= after.live_bytes);
		for (int i = 0; i < 8; i += 1) {
			av_free(blocks[i]);
		}
		assert(vd_heap_stats_get(&after));
		assert(after.live_bytes == before.live_bytes);
		printf("[VD] FFmpeg heap: alignment %zu, counted through vd_* hooks\n", align);
	}

	puts("[VD] all five libraries: allocation/codec/scaling/resampling smoke passed");
	return 0;
}
