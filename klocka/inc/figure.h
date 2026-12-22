#ifndef STAMMA_FIGURE_H
#define STAMMA_FIGURE_H
#include <stdint.h>
#include <stdbool.h>

#define SIDE 360
#define BLACK  0xff000000u
#define CLAY   0xffd97757u
#define CREAM  0xfffaf9f5u
#define MUTED  0xffa8a49bu

typedef struct {
    float y, radius, listen, loop, knot, still;
} Figure;

typedef struct {
    Figure pose, velocity;
    float time, energy;
} Motion;

typedef struct { int x,y,w,h; } Rect;

bool figure_step(Motion *m, Figure goal, float dt, float energy);
/* Stride i bildpunkter. Rensa den tidigare rektangeln före nästa bild. */
Rect figure_draw(uint32_t *bgra, int stride, const Motion *m);
void figure_arc(uint32_t *bgra, int stride, int x, int y, float radius,
                float width, float from, float to, uint32_t color);
void figure_wave(uint32_t *bgra, int stride, int x, int y, float t);
#endif
