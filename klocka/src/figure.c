#include "figure.h"
#include <math.h>

#define PI 3.14159265f
#define TAU (2*PI)

static float clamp(float x) { return x<0 ? 0 : x>1 ? 1 : x; }

static bool spring(float *x, float *v, float target, float dt) {
    int steps=(int)(dt*120)+1;
    float h=dt/steps;
    for (int i=0;i<steps;i++) {
        *v+=h*(375*(target-*x)-31*(*v));
        *x+=h*(*v);
    }
    if (fabsf(target-*x)>.0005f || fabsf(*v)>.01f) return true;
    *x=target;
    *v=0;
    return false;
}

bool figure_step(Motion *m, Figure goal, float dt, float energy) {
    dt=fminf(.08f,fmaxf(0,dt));
    m->time+=dt;
    m->energy+=(energy-m->energy)*(1-expf(-dt*(energy>m->energy ? 45 : 13)));
    bool moving=spring(&m->pose.y,&m->velocity.y,goal.y,dt);
    moving|=spring(&m->pose.radius,&m->velocity.radius,goal.radius,dt);
    moving|=spring(&m->pose.listen,&m->velocity.listen,goal.listen,dt);
    moving|=spring(&m->pose.loop,&m->velocity.loop,goal.loop,dt);
    moving|=spring(&m->pose.knot,&m->velocity.knot,goal.knot,dt);
    moving|=spring(&m->pose.still,&m->velocity.still,goal.still,dt);
    return moving || (goal.radius>0 && !goal.still);
}

static uint32_t mix(uint32_t a, uint32_t b, float weight) {
    unsigned k=(unsigned)(clamp(weight)*256), j=256-k;
    unsigned rb=((a&0xff00ff)*j+(b&0xff00ff)*k)>>8;
    unsigned g=((a&0xff00)*j+(b&0xff00)*k)>>8;
    return BLACK | (rb&0xff00ff) | (g&0xff00);
}

/* Rundade segment. Maximal täckning i skarvarna ger jämn linjetjocklek. */
static void stroke(uint32_t *p, int stride, float x, float y, float u, float v,
                   float r, uint32_t base, uint32_t ink) {
    float dx=u-x, dy=v-y, inv=1.f/(dx*dx+dy*dy+.000001f);
    int left=(int)fmaxf(0,fminf(x,u)-r-1), top=(int)fmaxf(0,fminf(y,v)-r-1);
    int right=(int)fminf(SIDE,fmaxf(x,u)+r+1), bottom=(int)fminf(SIDE,fmaxf(y,v)+r+1);
    float outer=(r+.5f)*(r+.5f), inner=(r-.5f)*(r-.5f);
    for (int j=top;j<bottom;j++) {
        uint32_t *row=p+j*stride;
        for (int i=left;i<right;i++) {
            if (row[i]==ink) continue;
            float a=i+.5f-x, b=j+.5f-y;
            float t=clamp((a*dx+b*dy)*inv);
            a-=t*dx; b-=t*dy;
            float d=a*a+b*b;
            if (d>=outer) continue;
            uint32_t c=d<=inner ? ink : mix(base,ink,r+.5f-sqrtf(d));
            if (c>row[i]) row[i]=c;
        }
    }
}

void figure_arc(uint32_t *p, int stride, int x, int y, float radius,
                float width, float from, float to, uint32_t color) {
    from=clamp(from); to=clamp(to);
    if (to<=from) return;
    int n=(int)((to-from)*TAU*fmaxf(4,radius/4))+1;
    float step=(to-from)*TAU/n, c=cosf(step), s=sinf(step);
    float a=radius*sinf(TAU*from), b=-radius*cosf(TAU*from);
    for (int i=0;i<n;++i) {
        float u=a*c-b*s, v=b*c+a*s;
        stroke(p,stride,x+a,y+b,x+u,y+v,width*.5f,BLACK,color);
        a=u; b=v;
    }
}

void figure_wave(uint32_t *p, int stride, int x, int y, float t) {
    float prev=0;
    for (int i=-11;i<=11;i++) {
        float h=y+4*sinf(i*.32f-4*t);
        if (i>-11) stroke(p,stride,x+i-1,prev,x+i,h,1.6f,BLACK,CLAY);
        prev=h;
    }
}

/* Fyra snitt per rad. Bara konturen behöver blandas med bakgrunden. */
static void body(uint32_t *pixels, int stride, Rect box, float cy, float r) {
    float ry=.91f*r;
    for (int j=box.y;j<box.y+box.h;++j) {
        float a[4],b[4];
        int n=0, left=SIDE, right=0;
        for (int k=0;k<4;k++) {
            float z=(j+.125f+.25f*k-cy)/ry;
            if (z<=-1 || z>=1) continue;
            float zz=z*z;
            float cx=180+r*(.036f-.097f*zz-.059f*z);
            float w=r*sqrtf(1-zz)*(1+.345f*zz+.036f*z);
            a[n]=cx-w; b[n]=cx+w;
            if ((int)a[n]<left) left=(int)a[n];
            if ((int)b[n]+1>right) right=(int)b[n]+1;
            n++;
        }
        if (!n) continue;
        uint32_t *row=pixels+j*stride;
        int l=(int)fmaxf(0,ceilf(a[0])), h=(int)fminf(SIDE,floorf(b[0]));
        for (int k=1;k<n;k++) {
            if (a[k]>l) l=(int)ceilf(a[k]);
            if (b[k]<h) h=(int)b[k];
        }
        if (left<0) left=0;
        if (right>SIDE) right=SIDE;
        for (int i=left;i<right;) {
            if (n==4 && i>=l && i<h) {
                while (i<h) row[i++]=CLAY;
            } else {
                float sum=0;
                for (int k=0;k<n;k++) sum+=clamp(i+1-a[k])+clamp(b[k]-i)-1;
                row[i++]=mix(BLACK,CLAY,sum*.25f);
            }
        }
    }
}

Rect figure_draw(uint32_t *p, int stride, const Motion *m) {
    const Figure *f=&m->pose;
    float t=m->time, breath=sinf(1.47f*t), still=clamp(f->still);
    float listen=clamp(f->listen), loop=clamp(f->loop), knot=clamp(f->knot);
    float e=clamp(m->energy)*listen;
    float r=f->radius*(1+.013f*breath*(1-still)+.035f*knot*sinf(3.1f*t)+.042f*e);
    if (r<3) return (Rect){0};
    float cy=f->y;
    int pad=(int)(1.08f*r)+2;
    int top=(int)fmaxf(0,cy-.92f*r-1), end=(int)fminf(SIDE,cy+.92f*r+2);
    Rect box={180-pad,top,2*pad,end-top};
    body(p,stride,box,cy,r);

    float prev_x=0,prev_y=0;
    float phase=.48f*sinf(.96f*t)*(1-still);
    float drift=.085f*sinf(2.1f*t), tilt=.18f*cosf(1.64f*t);
    float line=.069f*r+.45f;
    int n=r<45 ? 48 : 100;
    for (int i=0;i<=n;++i) {
        float u=2.f*i/n-1, taper=1-u*u;
        float x=.704f*u;
        float y=(.165f+.043f*breath*(1-still))*sinf(PI*u+phase)*(.7f+.3f*taper)-.035f*u;
        if (listen>0) {
            float sound=(.055f+.43f*m->energy)*sinf(7.7f*u-6.3f*t)*(.12f+.88f*taper*taper);
            y+=listen*(sound-y);
        }
        if (loop>0) {
            float a=PI*u;
            float lx=.69f*sinf(a)+drift*cosf(a*2);
            float ly=(.32f+.05f*cosf(2.8f*t))*sinf(2*a+.26f*sinf(2.3f*t))+tilt*lx;
            x+=loop*(lx-x);
            y+=loop*(ly-y);
        }
        if (knot>0) {
            float v=clamp(.5f+u*.70f);
            float a=TAU*(v*v*(3-2*v)-.5f);
            x-=knot*.39f*sinf(a);
            y+=knot*(.13f-.255f*(1+cosf(a))-.12f*u-y);
        }
        float px=180+r*x, py=cy+r*y;
        if (i) stroke(p,stride,prev_x,prev_y,px,py,line,CLAY,CREAM);
        prev_x=px; prev_y=py;
    }
    return box;
}
