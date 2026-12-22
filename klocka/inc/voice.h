#ifndef STAMMA_VOICE_H
#define STAMMA_VOICE_H
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

#define VOICE_RATE 16000
#define VOICE_SECONDS 60
#define VOICE_CAPACITY (VOICE_RATE * VOICE_SECONDS / 2)
#define VOICE_PACKET 512

typedef struct {
    int predictor, index;
    uint8_t low, seq, bytes[VOICE_CAPACITY];
    bool odd, started, released, finished;
    size_t produced, sent;
    float level, peak, crest;
} Voice;

void voice_reset(Voice *v);
void voice_push(Voice *v, const int16_t *pcm, size_t count);
void voice_finish(Voice *v);
size_t voice_packet(const Voice *v, unsigned mtu, uint8_t *packet);
void voice_ack(Voice *v, size_t length);
bool text_valid(const uint8_t *input, size_t length);
size_t text_clean(char *out, size_t capacity, const uint8_t *input, size_t length);
#endif
