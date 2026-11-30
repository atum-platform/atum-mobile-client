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

// SwiftOGG 0.0.4 converts OpusHead's unsigned input rate to Int32 and
// multiplies each signed granule by the sample rate using checked arithmetic.
static bool safe_opus_head(const ogg_packet *packet) {
    const unsigned char *head = packet->packet;
    return packet->bytes == 19 && memcmp(head, "OpusHead", 8) == 0 &&
        head[8] == 1 && (head[9] == 1 || head[9] == 2) && head[18] == 0 &&
        (head[15] & 0x80) == 0;
}

static bool check_pages(ogg_sync_state *sync, size_t size, int maximum_frames) {
    ogg_page page;
    long consumed = ogg_sync_pageseek(sync, &page);
    if (consumed <= 0 || !ogg_page_bos(&page)) {
        return false;
    }
    const int serial = ogg_page_serialno(&page);
    ogg_stream_state stream;
    if (ogg_stream_init(&stream, serial) != 0) {
        return false;
    }

    int packets = 0;
    int64_t frames = 0;
    // Pre-skip is a UInt16. A final packet can add up to 120 ms of padding.
    const int64_t frame_limit = (int64_t)maximum_frames + UINT16_MAX + sample_rate * 120 / 1000;
    bool valid = false;
    bool first = true;
    size_t remaining = size;
    while (consumed > 0 && (size_t)consumed <= remaining) {
        remaining -= (size_t)consumed;
        const int64_t granule = ogg_page_granulepos(&page);
        if (ogg_page_serialno(&page) != serial || ogg_page_version(&page) != 0 ||
            (page.header[5] & ~7) != 0 ||
            (!first && ogg_page_bos(&page)) ||
            granule < -1 || granule > INT64_MAX / sample_rate ||
            ogg_stream_pagein(&stream, &page) != 0) {
            break;
        }

        const int before = packets;
        ogg_packet packet;
        int found;
        while ((found = ogg_stream_packetout(&stream, &packet)) == 1) {
            ++packets;
            if (packets == 1) {
                if (!first || !safe_opus_head(&packet)) {
                    goto done;
                }
            } else if (packets == 2) {
                if (packet.bytes < 16 || memcmp(packet.packet, "OpusTags", 8) != 0) {
                    goto done;
                }
            } else {
                if (packet.bytes <= 0) {
                    goto done;
                }
                const int samples = opus_packet_get_nb_samples(packet.packet, (opus_int32)packet.bytes, sample_rate);
                // Duration alone does not validate VBR frame lengths, CBR
                // divisibility or padding. Use the same RFC 6716 parser as
                // libopus decoding before handing the file to SwiftOGG.
                opus_int16 frame_sizes[48];
                if (samples <= 0 || (frames += samples) > frame_limit ||
                    opus_packet_parse(packet.packet, (opus_int32)packet.bytes,
                                      NULL, NULL, frame_sizes, NULL) < 0) {
                    goto done;
                }
            }
        }
        if (found < 0 || (first && packets != 1) || (packets > before && granule < 0)) {
            break;
        }
        if (before < packets && before < 2 &&
            (packets != before + 1 || page.header[page.header_len - 1] == 255)) {
            break; // OpusHead and the end of OpusTags each need their own page.
        }
        if (ogg_page_eos(&page)) {
            valid = packets > 2 && remaining == 0;
            break;
        }

        first = false;
        consumed = ogg_sync_pageseek(sync, &page);
    }

done:
    ogg_stream_clear(&stream);
    return valid;
}

bool atum_voice_note_can_decode(const uint8_t *bytes, size_t count, int maximum_frames) {
    if (!bytes || count == 0 || count > INT32_MAX || maximum_frames <= 0) {
        return false;
    }
    ogg_sync_state sync;
    if (ogg_sync_init(&sync) != 0) {
        return false;
    }
    char *buffer = ogg_sync_buffer(&sync, (long)count);
    bool valid = false;
    if (buffer) {
        memcpy(buffer, bytes, count);
        if (ogg_sync_wrote(&sync, (long)count) == 0) {
            valid = check_pages(&sync, count, maximum_frames);
        }
    }
    ogg_sync_clear(&sync);
    return valid;
}
