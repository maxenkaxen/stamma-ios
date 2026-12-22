#ifndef STAMMA_VIEW_H
#define STAMMA_VIEW_H
#include "figure.h"
#include "protocol.h"

#define ROWS 6
#define LABELS (ROWS+1)
#define BODY_SIZE 25
#define HOLD_CHOICE .85

typedef enum {
    WAIT, SCAN, CODE, CONFIRM, IDLE, TALK, FLUSH, THINK, STREAM, RESULT, PROBLEM,
    FETCH, VERIFY, CARD, MORE, DECIDE, INFO, LIST
} Phase;

typedef int (*Measure)(const char *text, int px);
typedef struct {
    char text[TEXT_SIZE];
    int x,y,px;
    uint32_t color;
} Label;
typedef struct {
    Phase phase;
    bool linked, hint;
    int choice;
    uint8_t action;
    char code[7], message[TEXT_SIZE];
    unsigned short line[TEXT_SIZE+1];
    int lines, page;
    Thread thread[THREADS], current;
    int count;
} View;

void view_message(View *v, const char *text, Measure measure);
void view_labels(const View *v, Measure measure, Label *labels);
int view_pages(const View *v);
int thread_at(const View *v, int x, int y);
Rect thread_mark(const View *v,int i);
bool choice_ready(int choice, int x, int y, bool moved, double held, double now, double until);
int choice_at(int x, int y);
Figure view_figure(const View *v);
bool view_marks(uint32_t *p, int stride, const View *v, float t, float from, float to, bool redraw);
#endif
