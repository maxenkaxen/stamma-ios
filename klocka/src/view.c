#include "view.h"
#include "voice.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int width_at(int y) {
    int d=abs(y-180)+17;
    return (int)(2*sqrtf(169*169-d*d));
}

int view_pages(const View *v) { return (v->lines+ROWS-1)/ROWS; }

/* Bryt vid ord eller hela UTF-8-tecken. Sista sidan flyttas in mot mitten. */
void view_message(View *v, const char *text, Measure measure) {
    v->lines=v->page=0;
    if (v->phase==THINK && text) {
        text_clean(v->message,sizeof v->message,(const uint8_t*)text,strlen(text));
        return;
    }
    snprintf(v->message,sizeof v->message,"%s",text ? text : "");
    char *s=v->message;
    size_t n=strlen(s);
    for (size_t i=0;i<n;++i) {
        if (s[i]=='\t' || s[i]=='\r') s[i]=' ';
    }
    for (size_t start=0;start<n;) {
        int row=v->lines%ROWS;
        int y=100+32*row;
        int last=180+16*row;
        int max=width_at(abs(y-180)>last-180 ? y : last);
        size_t end=start, word=start;
        v->line[v->lines++]=(unsigned short)start;
        while (end<n) {
            if (s[end]=='\n') { ++end; break; }
            if (s[end]==' ') word=end+1;
            size_t next=end+1;
            while (next<n && (s[next]&0xc0)==0x80) ++next;
            char keep=s[next];
            s[next]=0;
            int width=measure(s+start,BODY_SIZE);
            s[next]=keep;
            if (width>max && end!=start) {
                if (word>start) end=word;
                break;
            }
            end=next;
        }
        start=end;
        while (start<n && s[start]==' ') ++start;
    }
    v->line[v->lines]=(unsigned short)n;
}

static int row_y(const View *v, int i) { return 193+(2*i+1-v->count)*22; }
static int dot_x(int y) { return 180-width_at(y)/2+17; }

Rect thread_mark(const View *v,int i) {
    int y=row_y(v,i);
    return (Rect){dot_x(y)-14,y-7,29,15};
}

int thread_at(const View *v, int x, int y) {
    for (int i=0;i<v->count;i++) {
        int cy=row_y(v,i);
        if (abs(y-cy)<22 && abs(x-180)<=width_at(cy)/2+5) return i;
    }
    return -1;
}

int choice_at(int x, int y) {
    int dx=x-(x<180 ? 106 : 254), dy=y-207;
    return dx*dx+dy*dy<=50*50 ? (x<180 ? 0x12 : 0x11) : 0;
}

bool choice_ready(int choice, int x, int y, bool moved, double held, double now, double until) {
    return choice && !moved && choice_at(x,y)==choice && held>=HOLD_CHOICE && now<until;
}

static void label(Label *l, const char *text, int size, int y, uint32_t color) {
    snprintf(l->text,sizeof l->text,"%s",text);
    l->x=180;
    l->y=y;
    l->px=size;
    l->color=color;
}

/* Bara rubriker och korta lägestexter får kortas. */
static void fit(Label *l, Measure measure, int limit) {
    size_t n=strlen(l->text);
    while (n && measure(l->text,l->px)>limit) {
        do { --n; } while (n && (l->text[n]&0xc0)==0x80);
        if (n+4<=sizeof l->text) memcpy(l->text+n,"…",4);
    }
}

void view_labels(const View *v, Measure measure, Label *l) {
    memset(l,0,LABELS*sizeof *l);
    switch (v->phase) {
    case WAIT:
        label(l,"Öppna Stämma i mobilen",21,239,CREAM);
        label(l+1,"Sök iPhone",22,286,CLAY);
        break;
    case SCAN: label(l,"Söker iPhone",23,265,CREAM); break;
    case CODE: case CONFIRM: case VERIFY:
        label(l,v->code,44,225,CREAM);
        label(l+1,v->phase==VERIFY ? "Skriv i Stämma i mobilen" :
                  v->phase==CODE ? "Bekräfta på iPhone" : "Tryck om de stämmer",19,278,MUTED);
        break;
    case FETCH:
        label(l,v->action==0x13 ? "Nytt samtal" : v->action==0x18 ? "Hämtar trådar" :
                v->action==0x11 || v->action==0x12 ? "Skickar ditt val" : "Hämtar förslag",22,266,CREAM);
        break;
    case DECIDE:
        label(l,"Håll in ditt val",23,118,CREAM);
        label(l+1,"Nej",28,207,CREAM);
        l[1].x=106;
        label(l+2,"Ja",28,207,CREAM);
        l[2].x=254;
        label(l+3,"Tillbaka",19,290,MUTED);
        break;
    case IDLE:
        if (v->hint) label(l,"Håll in och prata",24,269,CREAM);
        if (*v->current.title && strcmp(v->current.title,"Allt")) {
            int y=v->hint ? 304 : 278;
            label(l+1,v->current.title,20,y,MUTED);
            fit(l+1,measure,width_at(y));
        }
        break;
    case TALK: label(l,"Lyssnar",23,275,CREAM); break;
    case FLUSH: label(l,"Skickar",22,267,MUTED); break;
    case THINK:
        label(l,*v->message ? v->message : "Tänker",22,265,CREAM);
        fit(l,measure,width_at(265));
        break;
    case LIST:
        label(l,"Trådar",20,42,MUTED);
        for (int i=0;i<v->count;i++) {
            Label *title=l+i+1;
            int y=row_y(v,i), left=dot_x(y)+25;
            label(title,v->thread[i].title,23,y,CREAM);
            fit(title,measure,180+width_at(y)/2-left);
            title->x=left+measure(title->text,title->px)/2;
        }
        break;
    default: {
        int start=v->page*ROWS, rows=v->lines-start;
        if (rows>ROWS) rows=ROWS;
        for (int i=0;i<rows;++i) {
            int first=v->line[start+i], end=v->line[start+i+1];
            while (end>first && (v->message[end-1]==' ' || v->message[end-1]=='\n')) --end;
            label(l+i,"",BODY_SIZE,180+(2*i+1-rows)*16,CREAM);
            memcpy(l[i].text,v->message+first,(size_t)(end-first));
        }
        char hint[64];
        int pages=view_pages(v);
        bool last=v->page+1>=pages;
        uint32_t ink=MUTED;
        if (v->phase==CARD && last) { strcpy(hint,"Välj svar"); ink=CLAY; }
        else if (v->phase==MORE && last) { strcpy(hint,"Nästa förslag"); ink=CLAY; }
        else if (pages>1) snprintf(hint,sizeof hint,"%s%d / %d",v->phase==CARD ? "Förslag   " : "",v->page+1,pages);
        else if (v->phase==INFO) strcpy(hint,"Klar");
        else if (v->phase==STREAM) strcpy(hint,"Skriver…");
        else if (!v->linked) strcpy(hint,"Tryck för att söka");
        else if (v->phase==PROBLEM) strcpy(hint,"Prova igen");
        else strcpy(hint,v->hint ? "Håll in och prata" : "");
        label(l+ROWS,hint,18,305,ink);
        break;
    }
    }
}

Figure view_figure(const View *v) {
    switch (v->phase) {
    case LIST: return (Figure){.y=43,.still=1};
    case IDLE:
        return (Figure){.y=v->hint ? 146 : *v->current.title && strcmp(v->current.title,"Allt") ? 154 : 180,.radius=96};
    case WAIT: return (Figure){.y=130,.radius=82};
    case TALK: return (Figure){.y=145,.radius=103,.listen=1};
    case SCAN: case FLUSH: case FETCH: case THINK:
        return (Figure){.y=143,.radius=94,.loop=1};
    case CODE: case CONFIRM: case VERIFY:
        return (Figure){.y=116,.radius=65,.knot=1};
    case CARD: case MORE: case INFO: case PROBLEM: case DECIDE:
        return (Figure){.y=50,.radius=32,.knot=1};
    default: return (Figure){.y=49,.radius=30,.still=1};
    }
}

bool view_marks(uint32_t *p, int stride, const View *v, float t, float from, float to, bool redraw) {
    bool moving=false;
    if (v->phase==TALK) figure_arc(p,stride,180,180,175,2.5f,from,to,CLAY);
    if (v->phase==DECIDE) {
        if (redraw) {
            figure_arc(p,stride,106,207,49,2,0,1,0xff615b56);
            figure_arc(p,stride,254,207,49,2,0,1,0xff615b56);
        }
        if (v->choice) figure_arc(p,stride,v->choice==0x11 ? 254 : 106,207,49,4,from,to,CLAY);
    }
    if (v->phase==LIST) {
        for (int i=0;i<v->count;i++) {
            int y=row_y(v,i), x=dot_x(y);
            char state=v->thread[i].state;
            if (state=='*') {
                Rect mark=thread_mark(v,i);
                for (int j=mark.y;j<mark.y+mark.h;j++)
                    for (int k=mark.x;k<mark.x+mark.w;k++) p[j*stride+k]=BLACK;
                figure_wave(p,stride,x,y,t);
                moving=true;
            } else if (redraw) {
                bool dim=state=='.';
                figure_arc(p,stride,x,y,dim ? 4 : 3,dim ? 2 : 6,0,1,
                           state=='?' ? CLAY : dim ? MUTED : CREAM);
            }
        }
    }
    return moving;
}
