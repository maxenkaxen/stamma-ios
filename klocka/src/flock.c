#include "flock.h"
#include <math.h>
#include <stdbool.h>
#include <string.h>

#define TAU 6.28318530718f
#define BIRDS 928
typedef struct { float u, height, depth, pace, sparkle, band; } Bird;
static Bird birds[BIRDS];
static uint8_t ink[SIDE * SIDE];
static uint32_t seed = 3759;
static float unit(void) {
    seed = seed * 1664525u + 1013904223u;
    return (seed >> 8) * (1.0f/16777216.0f);
}

/* Samma fas används både för riktningen och för vingarnas rörelse. */
#define CYCLE 1024
static float table[CYCLE+1];
static float ring_cd, ring_sd;
static const float inv_step[16] = {
    0.f, 1.f, 1.f/2.f, 1.f/3.f, 1.f/4.f, 1.f/5.f, 1.f/6.f, 1.f/7.f,
    1.f/8.f, 1.f/9.f, 1.f/10.f, 1.f/11.f, 1.f/12.f, 1.f/13.f, 1.f/14.f, 1.f/15.f
};
static float wave(float angle) {
    float x=angle*(CYCLE/TAU);
    int base=(int)x;
    base-=x<base;
    float f=x-base;
    int i=(unsigned)base & (CYCLE-1);
    return table[i]+f*(table[i+1]-table[i]);
}

static void init(void) {
    for (int i=0;i<=CYCLE;++i) table[i]=sinf(i*(TAU/CYCLE));
    ring_cd=cosf(TAU/1300.f);
    ring_sd=sinf(TAU/1300.f);
    for (int i=0; i<BIRDS; ++i) {
        Bird *p = birds+i;
        p->u = unit();
        p->height = (unit()+unit()+unit()-1.5f)*0.84f;
        p->depth = unit()*2-1;
        p->pace = 0.036f+0.026f*unit();
        p->sparkle = unit();
        float side = p->height >= 0.f ? 1.f : -1.f;
        float bridge = unit();
        p->band = bridge < .14f ? (unit()*2.f-1.f)*.35f : side*(.65f+.35f*unit());
    }
}

static inline uint32_t white(int n) { return 0xff000000u | ((uint32_t)(n>255 ? 255 : n)*0x10101u); }

/* Lägg ett litet ljus mellan fyra bildpunkter för den yttre framstegsringen. */
static inline void add(uint32_t *p,int n) {
    *p=white((int)(*p&255)+n);
}
static inline void point(uint32_t *pixels,int stride,float x,float y,int light) {
    if (x<0 || y<0 || x>=SIDE-1 || y>=SIDE-1) return;
    int left=(int)x, top=(int)y;
    uint32_t *p=pixels+top*stride+left;
    int rx=(int)((x-left)*256), ry=(int)((y-top)*light);
    int a=(light-ry)*rx>>8, b=ry*rx>>8;
    add(p,light-ry-a); add(p+1,a);
    add(p+stride,ry-b); add(p+stride+1,b);
}

/* 8-bitars täckning för stararna ger knivskarpa svarta silhuetter mot den
   stora vita pricken och lysande vita starar mot den svarta bakgrunden. */
static inline void add_ink(uint8_t *p,int n) {
    int v=*p+n;
    *p=(uint8_t)(v>255 ? 255 : v);
}
static inline void point_ink(float x,float y,int light) {
    if (x<0 || y<0 || x>=SIDE-1 || y>=SIDE-1) return;
    int left=(int)x, top=(int)y;
    uint8_t *p=ink+top*SIDE+left;
    int rx=(int)((x-left)*256), ry=(int)((y-top)*light);
    int a=(light-ry)*rx>>8, b=ry*rx>>8;
    add_ink(p,light-ry-a); add_ink(p+1,a);
    add_ink(p+SIDE,ry-b); add_ink(p+SIDE+1,b);
}

static void streak_ink(float x,float y,float vx,float vy,float depth,float light) {
    if (x<-6 || x>SIDE+6 || y<-6 || y>SIDE+6 || light<1) return;
    float ax=fabsf(vx),ay=fabsf(vy);
    float len=ax>ay ? ax+.35f*ay : ay+.35f*ax;
    int count=(int)(len+1.55f);
    float step=count<16 ? inv_step[count] : 1.f/count;
    float dx=vx*step,dy=vy*step;
    x-=(vx-dx)*.5f;
    y-=(vy-dy)*.5f;
    int a=(int)(light*(.78f+.52f*depth));
    for (int i=0;i<count;i++) {
        point_ink(x,y,a);
        if(depth>.61f) point_ink(x-dy*.73f,y+dx*.73f,(int)(a*(depth-.61f)*2.1f));
        x+=dx; y+=dy;
    }
}

static float smooth(float x) {
    return x<=0 ? 0 : x>=1 ? 1 : x*x*(3-2*x);
}

/* Vita starar direkt mot svart, utan den grå cirkeln bakom. Cirkelns läge och
   storlek räknas fortfarande ut, så att flocken rör sig som förut. */
static void compose(uint32_t *pixels,int stride,float x,float y,float r,int gray) {
    (void)x; (void)y; (void)r; (void)gray;
    for(int j=0;j<SIDE;++j) {
        uint32_t *row=pixels+j*stride;
        const uint8_t *ir=ink+j*SIDE;
        for(int i=0;i<SIDE;++i)
            row[i]=0xff000000u | ((uint32_t)ir[i]*0x10101u);
    }
}

/* Ett lätt tryck fortplantar sig från kontaktpunkten. När fingret rör sig
   dras fåglarna in i en båge och följer fingrets rörelseriktning. Under tal
   skickar varje ny stavelse ut en mjuk våg från den vita pricken. */
static void interact(const Motion *m,float mx,float my,float depth,
                     float *x,float *y,float *vx,float *vy,float *light) {
    if (m->pull>.001f) {
        float dx=m->x-*x,dy=m->y-*y;
        float w=1.f-(dx*dx+dy*dy)*(1.f/31500.f);
        if (w>0.f) {
            float pull=w*m->pull*(.62f+.34f*depth);
            *x+=pull*(.72f*dx+.64f*dy+m->vx*.14f);
            *y+=pull*(.72f*dy-.64f*dx+m->vy*.14f);
            *vx+=pull*(dy*.046f+m->vx*.022f);
            *vy+=pull*(-dx*.046f+m->vy*.022f);
            float spd=fabsf(m->vx)+fabsf(m->vy);
            *light+=(60.f+(spd>290.f ? 35.f : spd*.12f))*pull;
        }
    }
    if (m->age>=0 && m->age<1) {
        float dx=*x-m->origin_x,dy=*y-m->origin_y;
        float d2=dx*dx+dy*dy;
        float rad=335.f*m->age;
        float rmin=rad>58.f ? rad-58.f : 0.f;
        float rmax=rad+58.f;
        if (d2>=rmin*rmin && d2<rmax*rmax) {
            float d=sqrtf(d2);
            float q=fabsf(d-rad)*(1.f/58.f);
            if (q<1) {
                float pulse=smooth(1-q)*(1-m->age);
                float force=(25+38*depth)*pulse/(d+12);
                *x+=force*(dx-.28f*dy);
                *y+=force*(dy+.28f*dx);
                *vx+=dx*force*.06f;
                *vy+=dy*force*.06f;
                *light+=92*pulse;
            }
        }
    }
    for (int w=0; w<2; ++w) {
        float amp=m->pulse_amp[w];
        float pa=m->pulse_age[w];
        if (amp>.001f && pa>=0.f && pa<1.f) {
            float dx=*x-mx,dy=*y-my;
            float d2=dx*dx+dy*dy;
            float rad=18.f+265.f*pa;
            float bw=42.f+18.f*pa;
            float rmin=rad>bw ? rad-bw : 0.f;
            float rmax=rad+bw;
            if (d2>=rmin*rmin && d2<rmax*rmax) {
                float d=sqrtf(d2);
                float q=fabsf(d-rad)/bw;
                if (q<1.f) {
                    float env=smooth(1.f-q)*(1.f-pa)*amp;
                    float push=(14.f+24.f*depth)*env/(d+16.f);
                    *x+=push*(dx-.18f*dy);
                    *y+=push*(dy+.18f*dx);
                    *vx+=dx*push*.07f;
                    *vy+=dy*push*.07f;
                    *light+=78.f*env;
                }
            }
        }
    }
}

void flock_draw(uint32_t *pixels,int stride,float t,float energy,float gathering,
                float compact,float progress,int period,const Motion *motion) {
    if (!birds[0].pace) init();
    float scale=1.f-.65f*compact;
    float center=152.f-90.f*compact;
    float mood=period==0 ? .8f : period==2 ? -1.f : period==3 ? .45f : 0;
    float wing=period==3 ? .69f : period==0 ? 1.17f : 1;
    float listen=motion ? motion->listen : 0.f;
    float bloom=motion ? motion->bloom : 0.f;
    float orb_e=(energy+.14f*listen+.18f*bloom)*(1.f-.85f*compact);
    if (orb_e>1.15f) orb_e=1.15f;
    /* Täcker ca 70 % av hela den runda skärmen, andas mjukt och växer lätt vid tal. */
    float r=150.f+12.f*orb_e+1.8f*wave(1.7f*t)+.7f*wave(.68f*t);
    if (r>165.f) r=165.f;
    float mx=180.f+(1.f-compact)*(3.5f*wave(.58f*t)+2.5f*mood);
    float my=180.f+(1.f-compact)*(3.0f*wave(.82f*t+TAU/4)-2.f*listen);
    if (motion && compact<.5f) {
        if (motion->pull>.001f) {
            mx+=fmaxf(-7.f,fminf(7.f,(motion->x-mx)*motion->pull*.08f));
            my+=fmaxf(-7.f,fminf(7.f,(motion->y-my)*motion->pull*.08f));
        } else if (motion->age>=0.f && motion->age<1.f) {
            float glance=(1.f-motion->age)*smooth(motion->age*5.f)*.04f;
            mx+=fmaxf(-5.f,fminf(5.f,(motion->origin_x-mx)*glance));
            my+=fmaxf(-5.f,fminf(5.f,(motion->origin_y-my)*glance));
        }
    }
    int gray=(int)(144.f+22.f*orb_e+4.f*wave(1.3f*t)-6.f*compact);
    if (gray<128) gray=128;
    if (gray>176) gray=176;

    memset(ink,0,sizeof ink);

    float pressure=energy*(1-compact);
    float arc=4.05f+.46f*mood;
    float tilt=-.23f+.18f*wave(.94f*t);
    float breath=wave(t*1.7f);
    bool active=motion && (motion->age<1.f || motion->pull>.001f ||
                           motion->pulse_amp[0]>.001f || motion->pulse_amp[1]>.001f);
    float g_clamp=gathering>1.f ? 1.f : gathering;
    float split_wave=.5f+.5f*wave(.24f*t+.55f*wave(.09f*t));
    float split=smooth((split_wave-.52f)*(1.f/.40f))*
                (1.f-g_clamp)*(1.f-.85f*compact)*(1.f-.55f*pressure);
    float amp_y=21*wing+26*pressure;
    float amp_slope=amp_y*arc;
    float base_x_tilt=14+9*mood;
    float width_base=15+pressure*42+listen*8;
    float width_taper=25+pressure*35;
    float size_scale=.34f+.66f*scale;
    float size_base=(1.1f+1.5f*energy)*size_scale;
    float size_depth=2.55f*size_scale;
    float flutter_amp=3+pressure*18;
    float compact_dim=1-.48f*compact;
    float compact_fade=compact>.55f ? smooth((compact-.55f)/.4f) : 0.f;
    float t_phase=-t*1.05f+.45f+mood;
    float t_phase2=t*.61f;
    float t_press=-t*4.8f;
    float inv201=1.f/201.f;
    float inv_taper=1.f/.072f;
    for(int i=0;i<BIRDS;i++) {
        Bird p=birds[i];
        float f=p.u+p.pace*t;
        float u=f-(int)f;
        float x=2*u-1;
        float taper=1-x*x;
        float phase=arc*x+t_phase;
        float flutter=wave(t*(2+p.sparkle)+TAU*p.u);
        float depth=.5f+.5f*p.depth;
        float size=size_base+size_depth*depth;
        float a=(65+165*depth+29*p.sparkle)*(taper>.072f ? 1.f : taper*inv_taper);
        float s_phase=phase+(split>.001f ? split*1.05f*p.band : 0.f);
        float c=wave(s_phase+TAU/4),phase2=x*2.7f+t_phase2;
        float width=width_base+width_taper*taper+10*c;
        float y=amp_y*wave(s_phase)+13*wave(phase2)-base_x_tilt*x+10;
        y+=width*p.height+flutter*flutter_amp+p.depth*7;
        float slope=(amp_slope*c+35*wave(phase2+TAU/4)-base_x_tilt)*inv201;
        float ax=x*201,ay=y;
        if(split>.001f) {
            float sb=split*p.band;
            ay+=sb*(24.f+22.f*taper);
            ax+=sb*12.f*wave(s_phase*.8f);
            slope-=sb*44.f*x*inv201;
            a*=1.f+.10f*fabsf(sb);
        }
        if(listen>.001f) {
            ay-=listen*10.f*taper;
        }
        float vx=size,vy=size*(slope+.23f*flutter);
        if(pressure>.001f) {
            float outward=pressure*depth*depth;
            ay+=pressure*(22*wave(7*fabsf(x)+t_press+p.depth*.7f)-10)+outward*32*p.height;
            vy+=outward*flutter*3;
        }
        if(gathering>.001f) {
            float g=gathering>1.f ? 1.f : gathering;
            float tighten=gathering>1.f ? (1.f-(gathering-1.f)*1.4f) : 1.f;
            float layer_speed=1.28f+.48f*depth;
            float angle=u*TAU+t*layer_speed+p.depth*.38f;
            float pulse_orb=1.f+.08f*wave(angle*2.f-t*2.4f);
            float radius=(66.f+46.f*p.height+10.f*flutter+8.f*breath)*pulse_orb*tighten;
            float layer_tilt=tilt+(depth-.5f)*.22f;
            float ca=wave(angle+TAU/4),sa=wave(angle);
            ax+=g*(ca*radius*1.32f-ax);
            ay+=g*(sa*radius*.72f+ca*radius*layer_tilt-ay);
            vx-=g*size*(1.f+sa*(.85f+.3f*depth));
            vy+=g*size*(.76f*ca-layer_tilt*sa-slope);
            a*=1.f+g*.14f*sa;
        }
        if(bloom>.001f) {
            ax*=1.f+bloom*.26f;
            ay+=bloom*18.f*p.height;
            a*=1.f+bloom*.22f;
        }
        float px=180+scale*ax,py=center+scale*ay;
        if(active) interact(motion,mx,my,depth,&px,&py,&vx,&vy,&a);
        a*=compact_dim*(.94f+.13f*flutter);
        /* Ge texten luft utan att klippa av bandet vid skärmkanten. */
        if(py>212 && compact<.9f) {
            float dx=fabsf(px-180)-50;
            float dy=(py-266)*.02f;
            dx=dx>0 ? dx*(1.f/67.f) : 0;
            a*=.05f+.95f*smooth(dx*dx+dy*dy);
        }
        if(py>79 && compact_fade>0.f) a*=1-smooth((py-79)*(1.f/16.f))*compact_fade;
        if(a>=1.f) streak_ink(px,py,vx,vy,depth,a);
    }

    compose(pixels,stride,mx,my,r,gray);

    if(progress>0) {
        int limit=(int)(1300*progress);
        if(limit>1300) limit=1300;
        float s=0.f, c=1.f;
        for(int i=0;i<limit;i++) {
            point(pixels,stride,179.5f+174*s,179.5f-174*c,195);
            point(pixels,stride,179.5f+175*s,179.5f-175*c,175);
            float ns=s*ring_cd+c*ring_sd;
            c=c*ring_cd-s*ring_sd;
            s=ns;
        }
    }
}
