#ifndef ATUM_VOICE_NOTE_OPUS_H
#define ATUM_VOICE_NOTE_OPUS_H

#include <stdio.h>

/// Writes a mono, 48 kHz Ogg Opus stream to an open binary file. Returns 0 on success.
int atum_voice_note_encode(const float *pcm, int frame_count, FILE *output);

#endif
