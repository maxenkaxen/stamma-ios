#include "voice.h"
#include <math.h>
#include <string.h>

/* Samma startvärden och ordning på halvbyten som i mobilen. */
static const int steps[] = {
    7,8,9,10,11,12,13,14,16,17,19,21,23,25,28,31,34,37,41,45,50,55,60,66,73,80,
    88,97,107,118,130,143,157,173,190,209,230,253,279,307,337,371,408,449,494,544,
    598,658,724,796,876,963,1060,1166,1282,1411,1552,1707,1878,2066,2272,2499,
    2749,3024,3327,3660,4026,4428,4871,5358,5894,6484,7132,7845,8630,9493,10442,
    11487,12635,13899,15289,16818,18500,20350,22385,24623,27086,29794,32767
};
static const int moves[] = {-1,-1,-1,-1,2,4,6,8};

void voice_reset(Voice *v) { memset(v,0,sizeof *v); }

static int encode(Voice *v, int sample) {
    int step = steps[v->index], delta = sample - v->predictor;
    int sign = delta < 0 ? 8 : 0, nibble = 0, diff = step >> 3;
    if (sign) delta = -delta;
    for (int bit = 4; bit; bit >>= 1, step >>= 1) {
        if (delta >= step) {
            nibble |= bit;
            diff += step;
            delta -= step;
        }
    }
    v->predictor += sign ? -diff : diff;
    if (v->predictor > 32767) v->predictor = 32767;
    if (v->predictor < -32768) v->predictor = -32768;
    v->index += moves[nibble];
    if (v->index < 0) v->index = 0;
    if (v->index > 88) v->index = 88;
    return sign | nibble;
}

void voice_push(Voice *v, const int16_t *pcm, size_t count) {
    if (!count || v->released) return;
    double sum = 0, total = 0;
    size_t n = 0;
    for (; n<count && v->produced < VOICE_CAPACITY; ++n) {
        int sample = pcm[n], nibble = encode(v,sample);
        sum += (double)sample * sample;
        total += sample;
        if (v->odd) v->bytes[v->produced++] = v->low | (nibble << 4);
        else v->low = nibble;
        v->odd = !v->odd;
    }
    if (n) {
        /* Ta bort likspänning och normalisera mot nyligen uppmätt tal.
           Mätaren påverkar aldrig ljudproven som skickas till telefonen. */
        double mean = total / n;
        float rms=sqrtf(fmaxf(0,(float)(sum/n - mean*mean)));
        float duration=(float)n/VOICE_RATE;
        float amplitude=fmaxf(0,rms-28.f);
        v->peak=fmaxf(amplitude,v->peak*expf(-duration*.94f));
        float relative=amplitude/fmaxf(250,v->peak);
        float absolute=amplitude/(amplitude+650.f);
        float target=.62f*sqrtf(relative)+.38f*absolute;
        float blend=target>v->level ? .94f : 1-expf(-duration*18);
        v->level+=(target-v->level)*blend;
        v->crest=fmaxf(v->crest,v->level);
    }
}

void voice_finish(Voice *v) {
    if (v->odd && v->produced < VOICE_CAPACITY) v->bytes[v->produced++] = v->low;
    v->odd = false;
    v->released = true;
}

/* ATT använder tre byte. Skriv inte över något som ännu väntar på kvittens. */
size_t voice_packet(const Voice *v, unsigned mtu, uint8_t *packet) {
    if (v->finished) return 0;
    if (!v->started) { packet[0] = 1; return 1; }
    size_t count = v->produced - v->sent;
    if (!count) {
        if (!v->released) return 0;
        packet[0] = 3;
        return 1;
    }
    size_t room = mtu < 23 ? 18 : mtu - 5;
    if (room > VOICE_PACKET-2) room = VOICE_PACKET-2;
    if (count < room && !v->released) return 0;
    if (count > room) count = room;
    packet[0] = 2;
    packet[1] = v->seq;
    memcpy(packet+2,v->bytes+v->sent,count);
    return count+2;
}

void voice_ack(Voice *v, size_t length) {
    if (!v->started && length == 1) v->started = true;
    else if (length > 2 && length-2 <= v->produced-v->sent) {
        v->sent += length-2;
        ++v->seq;
    } else if (length == 1 && v->released && v->sent == v->produced) v->finished = true;
}

static size_t character(const uint8_t *s, size_t left) {
    uint8_t b=s[0];
    size_t k=b<128 ? 1 : b<194 ? 0 : b<224 ? 2 : b<240 ? 3 : b<245 ? 4 : 0;
    if (!k || k>left) return 0;
    for (size_t j=1; j<k; ++j) if ((s[j]&192)!=128) return 0;
    if ((b==224 && s[1]<160) || (b==237 && s[1]>=160) ||
        (b==240 && s[1]<144) || (b==244 && s[1]>=144)) return 0;
    return k;
}

bool text_valid(const uint8_t *input, size_t length) {
    for (size_t i=0; i<length;) {
        size_t k=character(input+i,length-i);
        uint8_t c=input[i];
        if (!k || c==127 || (c<32 && c!='\n' && c!='\r' && c!='\t')) return false;
        i+=k;
    }
    return true;
}

/* Telefonen kan klippa mitt i ett svenskt tecken eller en emoji. Behåll hela tecken. */
size_t text_clean(char *out, size_t capacity, const uint8_t *input, size_t length) {
    if (!capacity) return 0;
    size_t i=0, n=0;
    bool gap=false;
    while (i<length) {
        uint8_t b=input[i];
        if (b<=32 || b==127) { gap=n>0; ++i; continue; }
        size_t k=character(input+i,length-i);
        if (!k || k+gap>=capacity-n) break;
        if (gap) out[n++]=' ';
        gap=false;
        memcpy(out+n,input+i,k);
        n+=k;
        i+=k;
    }
    out[n]=0;
    return n;
}
