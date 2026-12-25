#import "AtumVoiceNoteOpus.h"

@import YbridOpus;
@import YbridOgg;
@import AudioToolbox;

#include <stdlib.h>
#include <string.h>

enum { sample_rate = 48000, bitrate = 48000, packet_frames = 960, max_packet_frames = sample_rate * 120 / 1000 };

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

struct atum_voice_note_stream {
    FILE *output;
    OpusEncoder *encoder;
    ogg_stream_state ogg;
    int max_frames;
    int input_frames;
    int encoded_frames;
    int buffered_frames;
    int pre_skip;
    bool failed;
    float pcm[packet_frames];
};

static int write_audio_packet(atum_voice_note_stream *stream, bool last) {
    unsigned char encoded[1275];
    const int size = opus_encode_float(stream->encoder, stream->pcm, packet_frames, encoded, sizeof(encoded));
    if (size < 0) {
        return -1;
    }
    const int next = stream->encoded_frames + packet_frames;
    ogg_packet packet = {
        .packet = encoded, .bytes = size, .e_o_s = last,
        .granulepos = last ? stream->input_frames + stream->pre_skip : next,
        .packetno = 2 + stream->encoded_frames / packet_frames
    };
    stream->encoded_frames = next;
    stream->buffered_frames = 0;
    if (ogg_stream_packetin(&stream->ogg, &packet) || write_pages(&stream->ogg, stream->output, last)) {
        return -1;
    }
    return 0;
}

atum_voice_note_stream *atum_voice_note_stream_open(FILE *output, int max_frames) {
    if (!output || max_frames <= 0 || max_frames > 1800 * sample_rate) {
        return NULL;
    }

    atum_voice_note_stream *stream = calloc(1, sizeof(*stream));
    if (!stream) {
        return NULL;
    }
    stream->output = output;
    stream->max_frames = max_frames;
    int status;
    stream->encoder = opus_encoder_create(sample_rate, 1, OPUS_APPLICATION_VOIP, &status);
    if (!stream->encoder ||
        opus_encoder_ctl(stream->encoder, OPUS_SET_BITRATE(bitrate)) != OPUS_OK ||
        opus_encoder_ctl(stream->encoder, OPUS_GET_LOOKAHEAD(&stream->pre_skip)) != OPUS_OK ||
        ogg_stream_init(&stream->ogg, (int)arc4random()) != 0 ||
        write_headers(&stream->ogg, output, stream->pre_skip) != 0) {
        atum_voice_note_stream_abort(stream);
        return NULL;
    }
    return stream;
}

int atum_voice_note_stream_append(atum_voice_note_stream *stream, const float *pcm, int frame_count) {
    if (!stream || stream->failed) {
        return -1;
    }
    if (!pcm || frame_count <= 0 || frame_count > stream->max_frames - stream->input_frames) {
        stream->failed = true;
        return -1;
    }

    stream->input_frames += frame_count;
    while (frame_count > 0) {
        // Retain the last packet until we know whether it carries EOS.
        if (stream->buffered_frames == packet_frames && write_audio_packet(stream, false) != 0) {
            stream->failed = true;
            return -1;
        }
        const int space = packet_frames - stream->buffered_frames;
        const int count = frame_count < space ? frame_count : space;
        memcpy(stream->pcm + stream->buffered_frames, pcm, (size_t)count * sizeof(float));
        stream->buffered_frames += count;
        pcm += count;
        frame_count -= count;
    }
    return 0;
}

int atum_voice_note_stream_finish(atum_voice_note_stream *stream) {
    int result = -1;
    if (stream && !stream->failed && stream->input_frames > 0) {
        const int end = stream->input_frames + stream->pre_skip;
        do {
            const int padding = packet_frames - stream->buffered_frames;
            memset(stream->pcm + stream->buffered_frames, 0, (size_t)padding * sizeof(float));
            const bool last = stream->encoded_frames + packet_frames >= end;
            result = write_audio_packet(stream, last);
        } while (result == 0 && stream->encoded_frames < end);
    }
    atum_voice_note_stream_abort(stream);
    return result;
}

void atum_voice_note_stream_abort(atum_voice_note_stream *stream) {
    if (!stream) {
        return;
    }
    ogg_stream_clear(&stream->ogg);
    if (stream->encoder) {
        opus_encoder_destroy(stream->encoder);
    }
    free(stream);
}

int atum_voice_note_encode(const float *pcm, int frame_count, FILE *output) {
    if (!pcm || frame_count <= 0 || frame_count > 120 * sample_rate || !output) {
        return -1;
    }
    atum_voice_note_stream *stream = atum_voice_note_stream_open(output, 120 * sample_rate);
    if (atum_voice_note_stream_append(stream, pcm, frame_count) != 0) {
        atum_voice_note_stream_abort(stream);
        return -1;
    }
    return atum_voice_note_stream_finish(stream);
}

static bool safe_opus_head(const ogg_packet *packet) {
    const unsigned char *head = packet->packet;
    return packet->bytes == 19 && memcmp(head, "OpusHead", 8) == 0 &&
        head[8] == 1 && (head[9] == 1 || head[9] == 2) && head[18] == 0 &&
        (head[15] & 0x80) == 0;
}

typedef struct {
    const char *path;
    OpusDecoder *decoder;
    AudioFileID file;
    int channels;
    int64_t frames_written;
} pcm_output;

static bool open_pcm_output(pcm_output *output, const unsigned char *head) {
    output->channels = head[9];
    int status;
    output->decoder = opus_decoder_create(sample_rate, output->channels, &status);
    const int16_t gain = head[16] | (head[17] << 8);
    if (!output->decoder || opus_decoder_ctl(output->decoder, OPUS_SET_GAIN(gain)) != OPUS_OK) {
        return false;
    }

    AudioStreamBasicDescription format = {
        .mSampleRate = sample_rate,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = output->channels * sizeof(int16_t),
        .mFramesPerPacket = 1,
        .mBytesPerFrame = output->channels * sizeof(int16_t),
        .mChannelsPerFrame = output->channels,
        .mBitsPerChannel = 16
    };
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(kCFAllocatorDefault,
        (const UInt8 *)output->path, (CFIndex)strlen(output->path), false);
    if (!url) {
        return false;
    }
    const OSStatus result = AudioFileCreateWithURL(url, kAudioFileCAFType, &format, kAudioFileFlags_EraseFile,
                                                  &output->file);
    CFRelease(url);
    return result == noErr;
}

static bool write_pcm_packet(pcm_output *output, const ogg_packet *packet, int samples,
                             int64_t packet_start, int pre_skip, int64_t end_granule) {
    int16_t pcm[max_packet_frames * 2];
    if (opus_decode(output->decoder, packet->packet, (opus_int32)packet->bytes, pcm, max_packet_frames, 0) != samples) {
        return false;
    }
    const int64_t first = packet_start < pre_skip ? pre_skip - packet_start : 0;
    const int64_t last = end_granule >= 0 && end_granule < packet_start + samples
        ? end_granule - packet_start : samples;
    if (first >= last) {
        return true;
    }
    const UInt32 frames = (UInt32)(last - first);
    UInt32 written = frames;
    if (AudioFileWritePackets(output->file, false, frames * output->channels * sizeof(int16_t),
                              NULL, output->frames_written, &written, pcm + first * output->channels) != noErr ||
        written != frames) {
        return false;
    }
    output->frames_written += written;
    return true;
}

static bool check_pages(ogg_sync_state *sync, size_t size, int maximum_frames, pcm_output *output) {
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
    int pre_skip = 0;
    int64_t frames = 0;
    // A final packet can add up to 120 ms of padding.
    const int64_t frame_limit = (int64_t)maximum_frames + max_packet_frames;
    bool valid = false;
    bool first = true;
    size_t remaining = size;
    while (consumed > 0 && (size_t)consumed <= remaining) {
        remaining -= (size_t)consumed;
        const int64_t granule = ogg_page_granulepos(&page);
        const bool eos = ogg_page_eos(&page) != 0;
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
                if (!first || !safe_opus_head(&packet) || (output && !open_pcm_output(output, packet.packet))) {
                    goto done;
                }
                pre_skip = packet.packet[10] | (packet.packet[11] << 8);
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
                // libopus decoding before handing the file to YbridOpus.
                opus_int16 frame_sizes[48];
                if (samples <= 0 || (frames += samples) > frame_limit + pre_skip ||
                    opus_packet_parse(packet.packet, (opus_int32)packet.bytes,
                                      NULL, NULL, frame_sizes, NULL) < 0 ||
                    (output && !write_pcm_packet(output, &packet, samples, frames - samples,
                                                 pre_skip, eos ? granule : -1))) {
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
        if (eos) {
            valid = packets > 2 && remaining == 0 && granule > pre_skip &&
                granule - pre_skip <= maximum_frames && granule <= frames &&
                (!output || output->frames_written == granule - pre_skip);
            break;
        }

        first = false;
        consumed = ogg_sync_pageseek(sync, &page);
    }

done:
    ogg_stream_clear(&stream);
    return valid;
}

static bool read_ogg(const uint8_t *bytes, size_t count, int maximum_frames, pcm_output *output) {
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
            valid = check_pages(&sync, count, maximum_frames, output);
        }
    }
    ogg_sync_clear(&sync);
    return valid;
}

bool atum_voice_note_can_decode(const uint8_t *bytes, size_t count, int maximum_frames) {
    return read_ogg(bytes, count, maximum_frames, NULL);
}

bool atum_voice_note_decode_to_caf(const uint8_t *bytes, size_t count, int maximum_frames, const char *output_path) {
    if (!output_path) {
        return false;
    }
    pcm_output output = { .path = output_path };
    bool success = read_ogg(bytes, count, maximum_frames, &output);
    if (output.decoder) {
        opus_decoder_destroy(output.decoder);
    }
    if (output.file && AudioFileClose(output.file) != noErr) {
        success = false;
    }
    return success;
}
