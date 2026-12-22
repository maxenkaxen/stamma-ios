#ifndef CHARM_FLOCK_H
#define CHARM_FLOCK_H
#include <stdint.h>
#define SIDE 360

/* All beröring och liv i skärmpixlar. Vågor avtar på en sekund. */
typedef struct {
    float x, y, pull;
    float vx, vy;
    float origin_x, origin_y, age;
    float listen;
    float bloom;
    float pulse_age[2];
    float pulse_amp[2];
} Motion;

void flock_draw(uint32_t *pixels,int stride,float time,float energy,
                float gathering,float compact,float progress,int period,const Motion *motion);
#endif
