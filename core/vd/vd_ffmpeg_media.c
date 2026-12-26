// Included by vd.c (FFmpeg backend); do not compile separately.
#include <errno.h>
#include <math.h>
#include <stdarg.h>
#include <string.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/common.h>
#include <libavutil/display.h>
#include <libavutil/mem.h>
#include <libavutil/mathematics.h>
#include <libavutil/pixdesc.h>
#include <libavutil/samplefmt.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
#include "vd_trace.h"

// Implements the Media half of vd.h with FFmpeg. Our two structs come from FFmpeg's own
// allocator, like everything else it hands us, so they show up in its heap counters.

struct vd_media {
	vd_source source;
	int64_t offset; // where the next read starts; FFmpeg reads like a file with a cursor
	AVIOContext *io;
	AVFormatContext *format;
	AVStream *video;
	AVStream *audio; // NULL without one we can decode
	int audio_index; // -1 when the file has no sound at all
	// Reads the frame type out of each video packet, without decoding it.
	AVCodecParserContext *parser;
	AVCodecContext *parser_codec;
};

struct vd_decoder {
	AVCodecContext *codec;
	AVFrame *frame;

	// Pictures
	struct SwsContext *scale;
	int width; // as vd_video_info has it
	int height;
	int rotation;
	// The converted picture on its way to the caller's pixels, when it can't go straight
	// there: it still has to be turned, or its rows need padding. NULL otherwise.
	uint32_t *staging;
	int staging_stride; // pixels

	// Sound
	SwrContext *resample;
	int samples_used; // of the frame; the rest did not fit yet
	int sample_rate; // what resample was set up for
	enum AVSampleFormat sample_format;
	AVChannelLayout layout;
};

// ── Errors ──────────────────────────────────

__attribute__((format(printf, 2, 3)))
static vd_status vd_fail(vd_error *error, const char *format, ...) {
	va_list args;
	va_start(args, format);
	(void)vsnprintf(error->message, sizeof(error->message), format, args);
	va_end(args);
	return VD_ERROR;
}

static vd_status vd_fail_ffmpeg(vd_error *error, const char *what, int code) {
	char reason[AV_ERROR_MAX_STRING_SIZE] = {0};
	(void)av_strerror(code, reason, sizeof(reason));
	return vd_fail(error, "%s: %s", what, reason);
}

// ── Reading ─────────────────────────────────

static int vd_io_read(void *opaque, uint8_t *buffer, int length) {
	vd_media *media = opaque;
	int64_t count = media->source.read(media->source.user, media->offset, buffer, length);
	if (count < 0 || count > length) {
		return AVERROR(EIO);
	}
	if (count == 0) {
		return AVERROR_EOF;
	}
	media->offset += count;
	return (int)count;
}

static int64_t vd_io_seek(void *opaque, int64_t offset, int whence) {
	vd_media *media = opaque;
	int64_t target = 0;
	switch (whence & ~AVSEEK_FORCE) {
	case AVSEEK_SIZE:
		return media->source.size;
	case SEEK_SET:
		target = offset;
		break;
	case SEEK_CUR:
		target = media->offset + offset;
		break;
	case SEEK_END:
		target = media->source.size + offset;
		break;
	default:
		return AVERROR(EINVAL);
	}
	if (target < 0) {
		return AVERROR(EINVAL);
	}
	media->offset = target;
	return target;
}

// Our clocks count whole ticks per second, and so does every MP4 and MOV.
static bool vd_has_tick_rate(const AVStream *stream) {
	return stream->time_base.num == 1 && stream->time_base.den > 0;
}

static int vd_rotation_of(const AVStream *stream) {
	const AVPacketSideData *side = av_packet_side_data_get(
		stream->codecpar->coded_side_data, stream->codecpar->nb_coded_side_data, AV_PKT_DATA_DISPLAYMATRIX
	);
	if (side == NULL || side->size < 9 * sizeof(int32_t)) {
		return 0;
	}
	double counterclockwise = av_display_rotation_get((const int32_t *)(const void *)side->data);
	if (isnan(counterclockwise)) {
		return 0;
	}
	// Phones only ever ask for quarter turns.
	int quarters = (int)lround(-counterclockwise / 90.0) % 4;
	if (quarters < 0) {
		quarters += 4;
	}
	return quarters * 90;
}

// Not av_find_best_stream: it goes by bitrate, so next to a stereo track it picks the 5.1
// one, and we would only mix that down to stereo again.
static void vd_media_pick_audio(vd_media *media) {
	media->audio_index = -1;
	bool picked_default = false;
	for (unsigned i = 0; i < media->format->nb_streams; i += 1) {
		AVStream *stream = media->format->streams[i];
		if (stream->codecpar->codec_type != AVMEDIA_TYPE_AUDIO) {
			continue;
		}
		if (media->audio_index < 0) {
			media->audio_index = (int)i; // at least there is something to name
		}
		if (avcodec_find_decoder(stream->codecpar->codec_id) == NULL || !vd_has_tick_rate(stream)
			|| stream->codecpar->sample_rate <= 0) {
			continue;
		}
		bool is_default = (stream->disposition & AV_DISPOSITION_DEFAULT) != 0;
		if (media->audio == NULL || (is_default && !picked_default)) {
			media->audio = stream;
			media->audio_index = (int)i;
			picked_default = is_default;
		}
	}
}

static vd_status vd_media_open_streams(vd_media *media, vd_error *error) {
	const int IoBufferSize = 64 * 1024;
	uint8_t *io_buffer = av_malloc((size_t)IoBufferSize);
	if (io_buffer == NULL) {
		return vd_fail(error, "Out of memory");
	}
	media->io = avio_alloc_context(io_buffer, IoBufferSize, 0, media, vd_io_read, NULL, vd_io_seek);
	if (media->io == NULL) {
		av_free(io_buffer);
		return vd_fail(error, "Out of memory");
	}
	media->format = avformat_alloc_context();
	if (media->format == NULL) {
		return vd_fail(error, "Out of memory");
	}
	media->format->pb = media->io;

	// On failure this frees the context and sets it to NULL.
	int err = avformat_open_input(&media->format, NULL, NULL, NULL);
	if (err == AVERROR_INVALIDDATA) {
		return vd_fail(error, "Not a video file this build can read (it reads MP4 and MOV)");
	}
	if (err < 0) {
		return vd_fail_ffmpeg(error, "Could not open the file", err);
	}
	// Decodes a little to learn what the container does not say: pixel format, reordering.
	err = avformat_find_stream_info(media->format, NULL);
	if (err < 0) {
		return vd_fail_ffmpeg(error, "Could not read the stream info", err);
	}

	const AVCodec *decoder = NULL;
	int video = av_find_best_stream(media->format, AVMEDIA_TYPE_VIDEO, -1, -1, &decoder, 0);
	if (video == AVERROR_DECODER_NOT_FOUND) {
		int undecodable = av_find_best_stream(media->format, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
		enum AVCodecID id = undecodable >= 0 ? media->format->streams[undecodable]->codecpar->codec_id : AV_CODEC_ID_NONE;
		return vd_fail(error, "This build has no decoder for %s video", avcodec_get_name(id));
	}
	if (video < 0) {
		return vd_fail(error, "The file has no video");
	}
	media->video = media->format->streams[video];
	if (media->video->codecpar->width <= 0 || media->video->codecpar->height <= 0) {
		return vd_fail(error, "The video has no picture size");
	}
	if (!vd_has_tick_rate(media->video)) {
		return vd_fail(error, "The video's clock does not count whole ticks per second");
	}

	vd_media_pick_audio(media);

	media->parser = av_parser_init(media->video->codecpar->codec_id);
	media->parser_codec = avcodec_alloc_context3(NULL);
	if (media->parser == NULL || media->parser_codec == NULL) {
		return vd_fail(error, "Could not set up the packet parser");
	}
	err = avcodec_parameters_to_context(media->parser_codec, media->video->codecpar);
	if (err < 0) {
		return vd_fail_ffmpeg(error, "Could not set up the packet parser", err);
	}
	media->parser->flags |= PARSER_FLAG_COMPLETE_FRAMES;

	vd_media_select(media, true, true);
	return VD_OK;
}

vd_status vd_media_open(const vd_source *source, vd_media **out, vd_error *error) {
	trace_begin(zone, "vd_media_open");
	*out = NULL;
	vd_status status = VD_OK;
	vd_media *media = av_mallocz(sizeof(*media));
	if (media == NULL) {
		status = vd_fail(error, "Out of memory");
	} else {
		media->source = *source;
		media->audio_index = -1;
		status = vd_media_open_streams(media, error);
		if (status == VD_OK) {
			*out = media;
		} else {
			vd_media_close(media);
		}
	}
	trace_end(zone);
	return status;
}

void vd_media_close(vd_media *media) {
	if (media == NULL) {
		return;
	}
	if (media->parser != NULL) {
		av_parser_close(media->parser);
	}
	avcodec_free_context(&media->parser_codec);
	avformat_close_input(&media->format);
	if (media->io != NULL) {
		// FFmpeg may have replaced the buffer we gave it.
		av_freep(&media->io->buffer);
		avio_context_free(&media->io);
	}
	av_free(media);
}

static const char *vd_codec_label(enum AVCodecID id) {
	if (id == AV_CODEC_ID_H264) {
		return "H.264";
	}
	if (id == AV_CODEC_ID_HEVC) {
		return "HEVC";
	}
	if (id == AV_CODEC_ID_AAC) {
		return "AAC";
	}
	if (id == AV_CODEC_ID_MP3) {
		return "MP3";
	}
	if (id == AV_CODEC_ID_AC3) {
		return "AC-3";
	}
	if (id == AV_CODEC_ID_EAC3) {
		return "E-AC-3";
	}
	return avcodec_get_name(id);
}

void vd_media_video_info(const vd_media *media, vd_video_info *out) {
	const AVStream *stream = media->video;
	const AVCodecParameters *par = stream->codecpar;
	*out = (vd_video_info){0};
	out->ticks_per_second = stream->time_base.den;
	out->packet_count = avformat_index_get_entries_count(stream);
	out->frames_per_second = stream->avg_frame_rate.den > 0 ? av_q2d(stream->avg_frame_rate) : 0;
	AVRational aspect = av_guess_sample_aspect_ratio(media->format, media->video, NULL);
	out->pixel_aspect = aspect.num > 0 && aspect.den > 0 ? av_q2d(aspect) : 1;
	out->width = par->width;
	out->height = par->height;
	out->rotation = vd_rotation_of(stream);
	if (out->rotation % 180 != 0) {
		out->width = par->height;
		out->height = par->width;
		out->pixel_aspect = 1 / out->pixel_aspect;
	}

	const char *profile = avcodec_profile_name(par->codec_id, par->profile);
	// H.264 counts levels in tenths and HEVC in thirtieths.
	double level = par->codec_id == AV_CODEC_ID_HEVC ? par->level / 30.0 : par->level / 10.0;
	(void)snprintf(
		out->codec, sizeof(out->codec), "%s %s L%.1f",
		vd_codec_label(par->codec_id), profile != NULL ? profile : "", level
	);
	const AVPixFmtDescriptor *format = av_pix_fmt_desc_get((enum AVPixelFormat)par->format);
	if (format != NULL) {
		(void)snprintf(
			out->pixel_format, sizeof(out->pixel_format), "%s, %d bit", format->name, format->comp[0].depth
		);
	} else {
		(void)snprintf(out->pixel_format, sizeof(out->pixel_format), "unknown");
	}

	const char *range = par->color_range == AVCOL_RANGE_JPEG ? "full range" : "limited range";
	const char *space = av_color_space_name(par->color_space);
	if (par->color_space == AVCOL_SPC_UNSPECIFIED || space == NULL) {
		(void)snprintf(out->color, sizeof(out->color), "not tagged");
	} else if (par->color_trc == AVCOL_TRC_SMPTE2084 || par->color_trc == AVCOL_TRC_ARIB_STD_B67) {
		// We convert HDR like SDR, so it looks flat. Say so where the user will look.
		const char *curve = par->color_trc == AVCOL_TRC_SMPTE2084 ? "PQ" : "HLG";
		(void)snprintf(out->color, sizeof(out->color), "%s %s, not tone mapped", space, curve);
	} else {
		(void)snprintf(out->color, sizeof(out->color), "%s, %s", space, range);
	}
}

void vd_media_audio_info(const vd_media *media, vd_audio_info *out) {
	*out = (vd_audio_info){0};
	if (media->audio_index < 0) {
		(void)snprintf(out->codec, sizeof(out->codec), "none");
		return;
	}
	for (unsigned i = 0; i < media->format->nb_streams; i += 1) {
		if (media->format->streams[i]->codecpar->codec_type == AVMEDIA_TYPE_AUDIO) {
			out->track_count += 1;
			if ((int)i == media->audio_index) {
				out->track = out->track_count;
			}
		}
	}
	const AVStream *stream = media->format->streams[media->audio_index];
	const AVCodecParameters *par = stream->codecpar;
	out->present = true;
	out->decodable = media->audio != NULL;
	out->ticks_per_second = stream->time_base.den;
	const char *name = vd_codec_label(par->codec_id);
	if (!out->decodable) {
		if (par->codec_id == AV_CODEC_ID_NONE) {
			// Not even FFmpeg knows it, so all there is to show is the file's own code for it.
			char tag[AV_FOURCC_MAX_STRING_SIZE] = {0};
			name = av_fourcc_make_string(tag, par->codec_tag);
		}
		(void)snprintf(out->codec, sizeof(out->codec), "%s", name);
		return;
	}
	char layout[24] = {0};
	(void)av_channel_layout_describe(&par->ch_layout, layout, sizeof(layout));
	const char *profile = avcodec_profile_name(par->codec_id, par->profile);
	(void)snprintf(
		out->codec, sizeof(out->codec), "%s%s%s, %g kHz, %s",
		name, profile != NULL ? " " : "", profile != NULL ? profile : "", par->sample_rate / 1000.0, layout
	);
}

void vd_media_select(vd_media *media, bool video, bool audio) {
	for (unsigned i = 0; i < media->format->nb_streams; i += 1) {
		media->format->streams[i]->discard = AVDISCARD_ALL;
	}
	if (video) {
		media->video->discard = AVDISCARD_DEFAULT;
	}
	if (audio && media->audio != NULL) {
		media->audio->discard = AVDISCARD_DEFAULT;
	}
}

static vd_frame_kind vd_kind_of(enum AVPictureType type) {
	if (type == AV_PICTURE_TYPE_I || type == AV_PICTURE_TYPE_SI) {
		return VD_FRAME_I;
	}
	if (type == AV_PICTURE_TYPE_P || type == AV_PICTURE_TYPE_SP) {
		return VD_FRAME_P;
	}
	if (type == AV_PICTURE_TYPE_B) {
		return VD_FRAME_B;
	}
	return VD_FRAME_UNKNOWN;
}

// FFmpeg skips the streams vd_media_select turned off, except for the packets it already
// read while opening. A new stream can also appear halfway.
static bool vd_media_wants(const vd_media *media, int stream) {
	if (stream == media->video->index) {
		return media->video->discard != AVDISCARD_ALL;
	}
	return media->audio != NULL && stream == media->audio->index && media->audio->discard != AVDISCARD_ALL;
}

vd_status vd_media_read(vd_media *media, vd_packet *out, vd_error *error) {
	trace_begin(zone, "vd_media_read");
	*out = (vd_packet){0};
	vd_status status = VD_OK;
	AVPacket *packet = av_packet_alloc();
	int err = packet != NULL ? av_read_frame(media->format, packet) : AVERROR(ENOMEM);
	while (err >= 0 && !vd_media_wants(media, packet->stream_index)) {
		av_packet_unref(packet);
		err = av_read_frame(media->format, packet);
	}

	if (err == AVERROR_EOF) {
		status = VD_END;
	} else if (err < 0) {
		status = vd_fail_ffmpeg(error, "Could not read a packet", err);
	} else {
		out->pts = packet->pts != AV_NOPTS_VALUE ? packet->pts : packet->dts;
		out->dts = packet->dts != AV_NOPTS_VALUE ? packet->dts : packet->pts;
		out->duration = packet->duration;
		out->size = packet->size;
		out->keyframe = (packet->flags & AV_PKT_FLAG_KEY) != 0;
		out->hidden = (packet->flags & AV_PKT_FLAG_DISCARD) != 0;
		if (out->pts == AV_NOPTS_VALUE) {
			status = vd_fail(error, "A packet has no timestamp");
		} else if (packet->stream_index == media->video->index) {
			out->stream = VD_STREAM_VIDEO;
			uint8_t *parsed = NULL;
			int parsed_size = 0;
			(void)av_parser_parse2(
				media->parser, media->parser_codec, &parsed, &parsed_size,
				packet->data, packet->size, packet->pts, packet->dts, packet->pos
			);
			out->kind = vd_kind_of((enum AVPictureType)media->parser->pict_type);
		} else {
			out->stream = VD_STREAM_AUDIO;
		}
	}

	if (status == VD_OK) {
		out->data = packet;
	} else {
		av_packet_free(&packet);
	}
	trace_end(zone);
	return status;
}

void vd_packet_release(vd_packet *packet) {
	AVPacket *data = packet->data;
	av_packet_free(&data);
	packet->data = NULL;
}

vd_status vd_media_seek(vd_media *media, int64_t pts, vd_error *error) {
	trace_begin(zone, "vd_media_seek");
	int err = av_seek_frame(media->format, media->video->index, pts, AVSEEK_FLAG_BACKWARD);
	trace_end(zone);
	if (err < 0) {
		return vd_fail_ffmpeg(error, "Could not seek", err);
	}
	return VD_OK;
}

vd_status vd_media_rewind(vd_media *media, vd_error *error) {
	// FFmpeg moves every stream to the time of the one it is given, so give it the one that
	// starts first.
	const AVStream *first = media->video;
	const AVIndexEntry *start = avformat_index_get_entry(media->video, 0);
	const AVIndexEntry *sound = media->audio != NULL ? avformat_index_get_entry(media->audio, 0) : NULL;
	if (start != NULL && sound != NULL
		&& av_compare_ts(sound->timestamp, media->audio->time_base, start->timestamp, media->video->time_base) < 0) {
		first = media->audio;
		start = sound;
	}
	if (start == NULL) {
		return vd_fail(error, "Could not go back to the start");
	}
	int err = av_seek_frame(media->format, first->index, start->timestamp, AVSEEK_FLAG_BACKWARD);
	if (err < 0) {
		return vd_fail_ffmpeg(error, "Could not go back to the start", err);
	}
	return VD_OK;
}

// ── Decoding ────────────────────────────────

vd_status vd_decoder_open(const vd_media *media, vd_stream stream, vd_decoder **out, vd_error *error) {
	*out = NULL;
	const AVStream *source = stream == VD_STREAM_VIDEO ? media->video : media->audio;
	if (source == NULL) {
		return vd_fail(error, "The file has no sound this build can decode");
	}
	const AVCodec *codec = avcodec_find_decoder(source->codecpar->codec_id);
	if (codec == NULL) {
		return vd_fail(error, "This build has no decoder for %s", avcodec_get_name(source->codecpar->codec_id));
	}
	vd_decoder *decoder = av_mallocz(sizeof(*decoder));
	if (decoder == NULL) {
		return vd_fail(error, "Out of memory");
	}
	decoder->codec = avcodec_alloc_context3(codec);
	decoder->frame = av_frame_alloc();
	if (decoder->codec == NULL || decoder->frame == NULL) {
		vd_decoder_close(decoder);
		return vd_fail(error, "Out of memory");
	}
	int err = avcodec_parameters_to_context(decoder->codec, source->codecpar);
	if (err >= 0) {
		decoder->codec->pkt_timebase = source->time_base;
		if (stream == VD_STREAM_VIDEO) {
			decoder->codec->thread_count = 0; // one per core
		}
		err = avcodec_open2(decoder->codec, codec, NULL);
	}
	if (err < 0) {
		vd_decoder_close(decoder);
		return vd_fail_ffmpeg(error, "Could not open the decoder", err);
	}

	if (stream == VD_STREAM_VIDEO) {
		vd_video_info info = {0};
		vd_media_video_info(media, &info);
		decoder->width = info.width;
		decoder->height = info.height;
		decoder->rotation = info.rotation;
		// swscale works on blocks of up to 16 pixels, and leaves the end of a row blank when
		// the last block does not fit in it.
		const int RowBlock = 16;
		bool sideways = decoder->rotation % 180 != 0;
		int coded_width = sideways ? info.height : info.width;
		int coded_height = sideways ? info.width : info.height;
		if (decoder->rotation != 0 || coded_width % RowBlock != 0) {
			decoder->staging_stride = FFALIGN(coded_width, RowBlock);
			decoder->staging = av_malloc_array(
				(size_t)decoder->staging_stride * (size_t)coded_height, sizeof(uint32_t)
			);
			if (decoder->staging == NULL) {
				vd_decoder_close(decoder);
				return vd_fail(error, "Out of memory");
			}
		}
	}
	*out = decoder;
	return VD_OK;
}

void vd_decoder_close(vd_decoder *decoder) {
	if (decoder == NULL) {
		return;
	}
	av_free(decoder->staging);
	sws_freeContext(decoder->scale);
	swr_free(&decoder->resample);
	av_channel_layout_uninit(&decoder->layout);
	av_frame_free(&decoder->frame);
	avcodec_free_context(&decoder->codec);
	av_free(decoder);
}

void vd_decoder_flush(vd_decoder *decoder) {
	avcodec_flush_buffers(decoder->codec);
	// The resampler holds the last few samples. Freeing it drops them; the next sound makes
	// a new one.
	swr_free(&decoder->resample);
	av_frame_unref(decoder->frame);
	decoder->samples_used = 0;
}

vd_status vd_decoder_send(vd_decoder *decoder, const vd_packet *packet, vd_error *error) {
	trace_begin(zone, "vd_decoder_send");
	int err = avcodec_send_packet(decoder->codec, packet != NULL ? packet->data : NULL);
	trace_end(zone);
	if (err < 0) {
		return vd_fail_ffmpeg(error, "Could not decode a packet", err);
	}
	return VD_OK;
}

static vd_status vd_decoder_receive(vd_decoder *decoder, vd_frame *out, vd_error *error) {
	*out = (vd_frame){0};
	trace_begin(zone, "vd_decoder_receive");
	int err = avcodec_receive_frame(decoder->codec, decoder->frame);
	trace_end(zone);
	if (err == AVERROR(EAGAIN)) {
		return VD_NEEDS_PACKET;
	}
	if (err == AVERROR_EOF) {
		return VD_END;
	}
	if (err < 0) {
		return vd_fail_ffmpeg(error, "Could not decode a packet", err);
	}
	// Fills in a missing pts from the packets' dts.
	out->pts = decoder->frame->best_effort_timestamp;
	return VD_OK;
}

vd_status vd_decoder_receive_picture(vd_decoder *decoder, vd_frame *out, vd_error *error) {
	vd_status status = vd_decoder_receive(decoder, out, error);
	if (status == VD_OK) {
		out->kind = vd_kind_of(decoder->frame->pict_type);
	}
	return status;
}

// Copies a picture turned clockwise. width and height are the result's, stride is the input's.
static void vd_copy_rotated(uint32_t *out, const uint32_t *in, int stride, int width, int height, int rotation) {
	if (rotation == 0) {
		for (int y = 0; y < height; y += 1) {
			memcpy(&out[(ptrdiff_t)y * width], &in[(ptrdiff_t)y * stride], (size_t)width * sizeof(uint32_t));
		}
		return;
	}
	// Walking the output in small blocks keeps the input rows they read in the cache.
	const int Block = 32;
	for (int block_y = 0; block_y < height; block_y += Block) {
		for (int block_x = 0; block_x < width; block_x += Block) {
			int end_y = FFMIN(block_y + Block, height);
			int end_x = FFMIN(block_x + Block, width);
			for (int y = block_y; y < end_y; y += 1) {
				for (int x = block_x; x < end_x; x += 1) {
					int in_x = 0;
					int in_y = 0;
					if (rotation == 90) {
						in_x = y;
						in_y = width - 1 - x;
					} else if (rotation == 180) {
						in_x = width - 1 - x;
						in_y = height - 1 - y;
					} else {
						in_x = height - 1 - y;
						in_y = x;
					}
					out[(ptrdiff_t)y * width + x] = in[(ptrdiff_t)in_y * stride + in_x];
				}
			}
		}
	}
}

vd_status vd_decoder_copy_picture(vd_decoder *decoder, uint32_t *pixels, size_t capacity, vd_error *error) {
	if (capacity < (size_t)decoder->width * (size_t)decoder->height) {
		return vd_fail(error, "The picture does not fit");
	}
	const AVFrame *frame = decoder->frame;
	bool sideways = decoder->rotation % 180 != 0;
	int width = sideways ? decoder->height : decoder->width;
	int height = sideways ? decoder->width : decoder->height;

	// A stream may change size or format halfway. The picture always comes out at the size
	// vd_video_info promised, so it cannot overrun the caller's pixels.
	decoder->scale = sws_getCachedContext(
		decoder->scale,
		frame->width, frame->height, (enum AVPixelFormat)frame->format,
		width, height, AV_PIX_FMT_RGBA,
		SWS_BILINEAR, NULL, NULL, NULL
	);
	if (decoder->scale == NULL) {
		return vd_fail(error, "Could not convert the picture");
	}

	// Untagged video is BT.709 when it is HD and BT.601 when it is smaller, by convention.
	int matrix = (int)frame->colorspace;
	if (frame->colorspace == AVCOL_SPC_UNSPECIFIED) {
		matrix = frame->height >= 720 ? SWS_CS_ITU709 : SWS_CS_ITU601;
	}
	const int *coefficients = sws_getCoefficients(matrix);
	int from_full_range = frame->color_range == AVCOL_RANGE_JPEG;
	const int One = 1 << 16;
	(void)sws_setColorspaceDetails(
		decoder->scale, coefficients, from_full_range, sws_getCoefficients(SWS_CS_DEFAULT), 1, 0, One, One
	);

	trace_begin(zone, "vd_convert_picture");
	uint32_t *converted = decoder->staging != NULL ? decoder->staging : pixels;
	int stride = decoder->staging != NULL ? decoder->staging_stride : width;
	uint8_t *planes[4] = {(uint8_t *)converted};
	int strides[4] = {stride * (int)sizeof(uint32_t)};
	int rows = sws_scale(
		decoder->scale, (const uint8_t *const *)frame->data, frame->linesize, 0, frame->height, planes, strides
	);
	if (rows > 0 && decoder->staging != NULL) {
		vd_copy_rotated(pixels, decoder->staging, stride, decoder->width, decoder->height, decoder->rotation);
	}
	trace_end(zone);
	if (rows <= 0) {
		return vd_fail(error, "Could not convert the picture");
	}
	return VD_OK;
}

// Sound can change rate or layout halfway too, so the resampler follows the frames.
static int vd_resampler_prepare(vd_decoder *decoder) {
	const AVFrame *frame = decoder->frame;
	bool same = decoder->resample != NULL
		&& decoder->sample_rate == frame->sample_rate
		&& decoder->sample_format == (enum AVSampleFormat)frame->format
		&& av_channel_layout_compare(&decoder->layout, &frame->ch_layout) == 0;
	if (same) {
		return 0;
	}
	swr_free(&decoder->resample);
	decoder->sample_rate = frame->sample_rate;
	decoder->sample_format = (enum AVSampleFormat)frame->format;
	int err = av_channel_layout_copy(&decoder->layout, &frame->ch_layout);
	if (err < 0) {
		return err;
	}
	const AVChannelLayout stereo = AV_CHANNEL_LAYOUT_STEREO;
	err = swr_alloc_set_opts2(
		&decoder->resample,
		&stereo, AV_SAMPLE_FMT_FLT, VD_SOUND_RATE,
		&frame->ch_layout, (enum AVSampleFormat)frame->format, frame->sample_rate,
		0, NULL
	);
	if (err < 0) {
		return err;
	}
	return swr_init(decoder->resample);
}

vd_status vd_decoder_receive_sound(
	vd_decoder *decoder, float *samples, int32_t capacity, vd_frame *out, vd_error *error
) {
	enum { MaxChannels = 64 }; // what the resampler takes
	*out = (vd_frame){0};
	AVFrame *frame = decoder->frame;
	if (decoder->samples_used >= frame->nb_samples) {
		decoder->samples_used = 0;
		vd_status status = vd_decoder_receive(decoder, out, error);
		if (status != VD_OK) {
			return status;
		}
	}
	int err = vd_resampler_prepare(decoder);
	if (err < 0) {
		decoder->samples_used = frame->nb_samples;
		return vd_fail_ffmpeg(error, "Could not convert the sound", err);
	}

	// Hand over only as many samples as are sure to fit. The resampler would keep the rest,
	// and fall further behind with every packet.
	int left = frame->nb_samples - decoder->samples_used;
	int used = left;
	while (used > 0 && swr_get_out_samples(decoder->resample, used) > capacity) {
		used /= 2;
	}
	if (used == 0 || frame->ch_layout.nb_channels > MaxChannels) {
		decoder->samples_used = frame->nb_samples;
		return vd_fail(error, used == 0 ? "The sound does not fit" : "The sound has too many channels");
	}

	// Planar sound has a plane per channel, and the others keep all channels in the first.
	enum AVSampleFormat format = (enum AVSampleFormat)frame->format;
	bool planar = av_sample_fmt_is_planar(format) != 0;
	int plane_count = planar ? frame->ch_layout.nb_channels : 1;
	int sample_bytes = av_get_bytes_per_sample(format) * (planar ? 1 : frame->ch_layout.nb_channels);
	const uint8_t *in[MaxChannels] = {0};
	for (int i = 0; i < plane_count; i += 1) {
		in[i] = frame->extended_data[i] + (ptrdiff_t)decoder->samples_used * sample_bytes;
	}
	uint8_t *planes[1] = {(uint8_t *)samples};
	int count = swr_convert(decoder->resample, planes, capacity, in, used);
	if (count < 0) {
		decoder->samples_used = frame->nb_samples;
		return vd_fail_ffmpeg(error, "Could not convert the sound", count);
	}

	const AVRational sample_time = {1, frame->sample_rate};
	out->pts = frame->best_effort_timestamp
		+ av_rescale_q(decoder->samples_used, sample_time, decoder->codec->pkt_timebase);
	out->samples = count;
	decoder->samples_used += used;
	return VD_OK;
}
