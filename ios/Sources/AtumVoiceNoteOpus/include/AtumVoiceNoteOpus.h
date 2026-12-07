#ifndef ATUM_VOICE_NOTE_OPUS_H
#define ATUM_VOICE_NOTE_OPUS_H

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

typedef struct atum_voice_note_stream atum_voice_note_stream;

/// The caller owns the output FILE. Finish or abort consumes the returned stream.
atum_voice_note_stream *atum_voice_note_stream_open(FILE *output, int max_frames);
int atum_voice_note_stream_append(atum_voice_note_stream *stream, const float *pcm, int frame_count);
int atum_voice_note_stream_finish(atum_voice_note_stream *stream);
void atum_voice_note_stream_abort(atum_voice_note_stream *stream);

/// Writes a mono, 48 kHz Ogg Opus stream to an open binary file. Returns 0 on success.
int atum_voice_note_encode(const float *pcm, int frame_count, FILE *output);

/// Checks the bounded single-stream mono/stereo Ogg Opus subset.
bool atum_voice_note_can_decode(const uint8_t *bytes, size_t count, int maximum_frames);

/// Decodes a validated Ogg Opus stream into a seekable PCM CAF in bounded packets.
bool atum_voice_note_decode_to_caf(const uint8_t *bytes, size_t count, int maximum_frames, const char *output_path);

#endif
