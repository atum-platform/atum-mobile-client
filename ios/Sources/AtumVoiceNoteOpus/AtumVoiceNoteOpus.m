#import "AtumVoiceNoteOpus.h"

@import YbridOpus;
@import YbridOgg;

#include <stdlib.h>
#include <string.h>

enum { sample_rate = 48000, bitrate = 48000, packet_frames = 960 };

static int write_pages(ogg_stream_state *stream, FILE *output, int flush) {
    ogg_page page;
    while (flush ? ogg_stream_flush(stream, &page) : ogg_stream_pageout(stream, &page)) {
        if (fwrite(page.header, 1, page.header_len, output) != (size_t)page.header_len ||
            fwrite(page.body, 1, page.body_len, output) != (size_t)page.body_len) {
            return -1;
        }
    }
    return 0;
}

static int write_headers(ogg_stream_state *stream, FILE *output, int pre_skip) {
    // RFC 7845 identification header. The byte order is little endian regardless of the host.
    unsigned char head[] = {
        'O', 'p', 'u', 's', 'H', 'e', 'a', 'd', 1, 1,
        pre_skip & 0xff, (pre_skip >> 8) & 0xff,
        sample_rate & 0xff, (sample_rate >> 8) & 0xff, 0, 0,
        0, 0, 0
    };
    // Empty vendor and comment list. These fields are required even for an untagged note.
    unsigned char tags[] = { 'O', 'p', 'u', 's', 'T', 'a', 'g', 's', 0, 0, 0, 0, 0, 0, 0, 0 };
    ogg_packet identification = { .packet = head, .bytes = sizeof(head), .b_o_s = 1 };
    ogg_packet comments = { .packet = tags, .bytes = sizeof(tags), .packetno = 1 };
    if (ogg_stream_packetin(stream, &identification) || write_pages(stream, output, 1) ||
        ogg_stream_packetin(stream, &comments) || write_pages(stream, output, 1)) {
        return -1;
    }
    return 0;
}

static int write_audio(OpusEncoder *encoder, ogg_stream_state *stream, FILE *output,
                       const float *pcm, int frame_count, int pre_skip) {
    const int end = frame_count + pre_skip;
    for (int start = 0; start < end; start += packet_frames) {
        const int available = frame_count - start;
        float tail[packet_frames] = { 0 };
        const float *input = tail;
        if (available >= packet_frames) {
            input = pcm + start;
        } else if (available > 0) {
            memcpy(tail, pcm + start, (size_t)available * sizeof(float));
        }

        unsigned char encoded[1275];
        int size = opus_encode_float(encoder, input, packet_frames, encoded, sizeof(encoded));
        if (size < 0) {
            return -1;
        }
        const int next = start + packet_frames;
        const int last = next >= end;
        ogg_packet packet = {
            .packet = encoded, .bytes = size, .e_o_s = last,
            .granulepos = last ? end : next, .packetno = 2 + start / packet_frames
        };
        if (ogg_stream_packetin(stream, &packet) || write_pages(stream, output, last)) {
            return -1;
        }
    }
    return 0;
}

int atum_voice_note_encode(const float *pcm, int frame_count, FILE *output) {
    if (!pcm || frame_count <= 0 || frame_count > 120 * sample_rate || !output) {
        return -1;
    }

    int status;
    OpusEncoder *encoder = opus_encoder_create(sample_rate, 1, OPUS_APPLICATION_VOIP, &status);
    if (!encoder) {
        return -1;
    }

    int result = -1;
    int pre_skip = 0;
    ogg_stream_state stream;
    if (opus_encoder_ctl(encoder, OPUS_SET_BITRATE(bitrate)) == OPUS_OK &&
        opus_encoder_ctl(encoder, OPUS_GET_LOOKAHEAD(&pre_skip)) == OPUS_OK &&
        ogg_stream_init(&stream, (int)arc4random()) == 0) {
        if (write_headers(&stream, output, pre_skip) == 0) {
            result = write_audio(encoder, &stream, output, pcm, frame_count, pre_skip);
        }
        ogg_stream_clear(&stream);
    }
    opus_encoder_destroy(encoder);
    return result;
}
