#ifndef ATUM_VOICE_NOTE_OPUS_H
#define ATUM_VOICE_NOTE_OPUS_H

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

/// Writes a mono, 48 kHz Ogg Opus stream to an open binary file. Returns 0 on success.
int atum_voice_note_encode(const float *pcm, int frame_count, FILE *output);

/// Checks the single-stream mono/stereo Ogg Opus subset SwiftOGG can decode safely.
bool atum_voice_note_can_decode(const uint8_t *bytes, size_t count, int maximum_frames);

#endif
