#ifdef NDEBUG
#undef NDEBUG
#endif
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include "voice.h"
#include "flock.h"
#include "vitals.h"

static Voice voice;
static uint8_t packet[VOICE_PACKET], second[VOICE_PACKET];

static void reference(void) {
    /* Känd sekvens kodad med syskonprojektets charm-pc.py. */
    const int16_t pcm[]={0,1,-1,50,-100,2000,-32768,32767,0,2345,-987,10000,-1,123,123,123};
    const uint8_t expected[]={0x10,0x79,0x7f,0x7f,0x7a,0x7f,0x0a,0x08};
    for (int i=0;i<2;++i) {
        voice_reset(&voice);
        voice_push(&voice,pcm,3);
        voice_push(&voice,pcm+3,13);
        voice_finish(&voice);
        assert(voice.produced==sizeof expected);
        assert(!memcmp(voice.bytes,expected,sizeof expected));
        assert(voice.level>0 && voice.level<=1);
    }
    voice_reset(&voice);
    voice_push(&voice,pcm,15);
    voice_finish(&voice);
    assert(voice.produced==8 && voice.bytes[7]==8);
}

static void stream(unsigned mtu) {
    int16_t data[513];
    for (int i=0;i<513;++i) data[i]=(int16_t)(i*127-32768);
    voice_reset(&voice);
    assert(voice_packet(&voice,mtu,packet)==1 && packet[0]==1);
    voice_ack(&voice,1);
    assert(!voice_packet(&voice,mtu,packet));
    size_t position=0, seq=0;
    const int rounds=(int)(VOICE_CAPACITY*2/513+20);
    for (int j=0;j<=rounds;++j) {
        if (j==rounds) voice_finish(&voice);
        else voice_push(&voice,data,513);
        size_t len;
        while ((len=voice_packet(&voice,mtu,packet))) {
            assert(len<=VOICE_PACKET && len<=mtu-3);
            assert(voice_packet(&voice,mtu,second)==len && !memcmp(second,packet,len));
            if (packet[0]==3) assert(len==1 && j==rounds && position==VOICE_CAPACITY);
            else {
                assert(len>2 && packet[0]==2 && packet[1]==(uint8_t)seq);
                assert(!memcmp(voice.bytes+position,packet+2,len-2));
                position+=len-2;
                ++seq;
            }
            voice_ack(&voice,len);
        }
    }
    assert(position==VOICE_CAPACITY && voice.finished && seq>256);
}

static void utf8(void) {
    char out[32];
    const uint8_t sample[]="  Åä\n  ö  \xf0\x9f\x98\x80 \xc3";
    text_clean(out,sizeof out,sample,sizeof sample-1);
    assert(!strcmp(out,"Åä ö \xf0\x9f\x98\x80"));
    assert(text_clean(out,5,sample,sizeof sample-1)==4 && !strcmp(out,"Åä"));
    const uint8_t broken[]={'a',0xed,0xa0,0x80};
    assert(text_clean(out,sizeof out,broken,sizeof broken)==1 && !strcmp(out,"a"));
    assert(!text_clean(out,0,NULL,0));
}

static void animation(void) {
    static uint32_t pixels[SIDE*(SIDE+2)];
    for (int i=0;i<30;++i) {
        flock_draw(pixels,SIDE+2,1.37f*i,i%2,i%3*.5f,i%5*.25f,i/29.f,i%4,NULL);
        int white=0;
        for (int j=0;j<SIDE;++j) {
            assert(!pixels[j*(SIDE+2)+SIDE] && !pixels[j*(SIDE+2)+SIDE+1]);
            for (int k=0;k<SIDE;++k) if ((pixels[j*(SIDE+2)+k]&255)>128) ++white;
        }
        assert((pixels[0]&255)==0 && white>55000 && white<92000);
    }
}

static void meter(void) {
    int16_t block[320];
    voice_reset(&voice);
    for (int i=0;i<320;++i) block[i]=510;
    voice_push(&voice,block,320);
    assert(voice.level==0 && voice.crest==0);
    for (int i=0;i<320;++i) block[i]=(i&1) ? 370 : 650;
    voice_push(&voice,block,320);
    float quiet=voice.level;
    assert(quiet>.32f && quiet<.72f);
    for (int i=0;i<320;++i) block[i]=(i&1) ? -5200 : 5200;
    voice_push(&voice,block,320);
    float loud=voice.level;
    assert(loud>quiet+.18f && loud<=1);
    memset(block,0,sizeof block);
    for (int i=0;i<12;++i) voice_push(&voice,block,320);
    assert(voice.level<.03f && voice.crest==loud);
    voice_reset(&voice);
    assert(voice.level==0 && voice.peak==0 && voice.crest==0);
}

static void interaction(void) {
    static uint32_t pixels[SIDE][SIDE+2],again[SIDE][SIDE+2];
    Motion m={.x=126,.y=125,.pull=1,.origin_x=180,.origin_y=130,.age=.24f};
    flock_draw(pixels[0],SIDE+2,1,0,0,0,0,1,&m);
    flock_draw(again[0],SIDE+2,1,0,0,0,0,1,NULL);
    assert(memcmp(again,pixels,sizeof pixels));
    m.pull=0;
    flock_draw(pixels[0],SIDE+2,1,0,0,0,0,1,&m);
    assert(memcmp(again,pixels,sizeof pixels));
    m.age=1;
    flock_draw(pixels[0],SIDE+2,1,0,0,0,0,1,&m);
    assert(!memcmp(again,pixels,sizeof pixels));
    for(int i=0;i<80;i++) {
        m.x=(i%2) ? 359 : 0;
        m.y=(i%4<2) ? 359 : 0;
        m.pull=1;
        m.age=(i%20)/20.f;
        flock_draw(pixels[0],SIDE+2,i*.5f,1,i%3*.5f,i%5*.25f,1,i%4,&m);
        for(int y=0;y<SIDE;y++) assert(!pixels[y][SIDE] && !pixels[y][SIDE+1]);
    }
    int left=0,right=0,far=0,calm=0,orb_gray=0,orb_dark=0;
    for(int i=0;i<10;i++) {
        flock_draw(pixels[0],SIDE+2,i*.3f,1,0,0,0,1,NULL);
        flock_draw(again[0],SIDE+2,i*.3f,0,0,0,0,1,NULL);
        for(int y=0;y<SIDE;y++) for(int x=0;x<SIDE;x++) {
            int dx=x-180,dy=y-180;
            int d2=dx*dx+dy*dy;
            if (d2>=180*180) continue;
            int lum=pixels[y][x]&255;
            if (lum>65 && x<6) ++left;
            if (lum>65 && x>=SIDE-6) ++right;
            if(d2<145*145 && (y<95 || y>225)) {
                if(lum<95) ++far;
                if((again[y][x]&255)<95) ++calm;
            }
            if(i==0 && d2<120*120) {
                int clum=again[y][x]&255;
                if(clum>=125 && clum<=175) ++orb_gray;
                if(clum<95) ++orb_dark;
            }
        }
    }
    assert(left && right && far>2*calm && orb_gray>25000 && orb_dark>100);
}

static void personality(void) {
    static uint32_t pixels[SIDE][SIDE+2],again[SIDE][SIDE+2],still[SIDE][SIDE+2];
    flock_draw(again[0],SIDE+2,2.0f,0.4f,0,0,0,1,NULL);
    Motion m={.origin_x=180,.origin_y=126,.age=0.3f,.pulse_amp={0.9f,0},.pulse_age={0.3f,0}};
    flock_draw(pixels[0],SIDE+2,2.0f,0.4f,0,0,0,1,&m);
    assert(memcmp(again,pixels,sizeof pixels));
    m.age=1.0f;
    m.pulse_amp[0]=0.f;
    flock_draw(pixels[0],SIDE+2,2.0f,0.4f,0,0,0,1,&m);
    assert(!memcmp(again,pixels,sizeof pixels));

    Motion p0={.x=180,.y=140,.pull=1,.age=1};
    Motion pv={.x=180,.y=140,.pull=1,.vx=260,.vy=-80,.age=1};
    flock_draw(still[0],SIDE+2,1.5f,0,0,0,0,1,&p0);
    flock_draw(pixels[0],SIDE+2,1.5f,0,0,0,0,1,&pv);
    assert(memcmp(still,pixels,sizeof pixels));
    for(int y=0;y<SIDE;y++) assert(!pixels[y][SIDE] && !pixels[y][SIDE+1]);

    for(int i=0;i<=24;i++) {
        Motion state={.age=1,.listen=(i%3==0) ? 1.f : 0.f,.bloom=(i%4==0) ? 0.8f : 0.f};
        float g=(i%5==0) ? 1.12f : (i%5==1) ? 1.f : 0.f;
        flock_draw(pixels[0],SIDE+2,(float)i,g>0 ? 0.f : 0.3f,g,0,0,1,&state);
        for(int y=0;y<SIDE;y++) assert(!pixels[y][SIDE] && !pixels[y][SIDE+1]);
    }
}

static void feed_ppg(Vitals *v, const double *ibis, int count) {
    double t = 20.0;
    double next_peak = 600.0;
    int idx = 0;
    int beats = 0;
    while (idx < count) {
        double dt_peak = t - next_peak;
        float pulse = (float)(120.0 * exp(-(dt_peak * dt_peak) / (2.0 * 55.0 * 55.0)));
        if (vitals_push_ppg(v, 50000.f + pulse, t)) ++beats;
        if (t > next_peak + 220.0) {
            next_peak += ibis[idx++];
        }
        t += 20.0;
    }
    assert(beats >= count - 2);
}

static void vitals_check(void) {
    assert(vitals_mode_from_text("P") == VITALS_PULSE);
    assert(vitals_mode_from_text("S") == VITALS_STRESS);
    assert(vitals_mode_from_text("B") == VITALS_BOTH);
    assert(vitals_mode_from_text("") == VITALS_BOTH);

    /* Ren pulsmätning + medianfiltrering av brus/avbrott. */
    Vitals v;
    vitals_reset(&v, VITALS_PULSE);
    vitals_push_hrm(&v, -10.f);
    vitals_push_hrm(&v, -3.f);
    vitals_push_hrm(&v, 0.f);
    vitals_push_hrm(&v, 280.f);
    assert(!vitals_ready(&v, 5.0));
    vitals_push_hrm(&v, 68.f);
    vitals_push_hrm(&v, 74.f);
    vitals_push_hrm(&v, 71.f);
    assert(vitals_ready(&v, 4.5));
    VitalsResult r = vitals_finish(&v);
    assert(r.has_bpm && r.bpm == 71 && !r.has_stress);

    /* Inbyggd stressensor ska prioriteras om den ger värde. */
    vitals_reset(&v, VITALS_BOTH);
    vitals_push_hrm(&v, 72.f);
    vitals_push_hrm(&v, 72.f);
    vitals_push_hrm(&v, 72.f);
    vitals_push_stress(&v, 33.f);
    assert(vitals_ready(&v, 5.5));
    r = vitals_finish(&v);
    assert(r.has_bpm && r.bpm == 72 && r.has_stress && r.stress == 33 && !r.stress_from_hrv);

    /* Optisk PPG: lugn hög HRV vs stressad låg HRV. */
    const double calm_ibis[] = {840, 920, 860, 940, 850, 930, 840, 920, 860, 940, 850, 930};
    vitals_reset(&v, VITALS_STRESS);
    feed_ppg(&v, calm_ibis, 12);
    assert(vitals_ready(&v, 11.0));
    VitalsResult calm = vitals_finish(&v);
    assert(calm.has_bpm && calm.bpm >= 64 && calm.bpm <= 72);
    assert(calm.has_stress && calm.stress_from_hrv && calm.has_rmssd);
    assert(calm.rmssd_ms >= 50 && calm.stress <= 35);

    const double tense_ibis[] = {620, 628, 620, 628, 620, 628, 620, 628, 620, 628, 620, 628};
    vitals_reset(&v, VITALS_STRESS);
    feed_ppg(&v, tense_ibis, 12);
    VitalsResult tense = vitals_finish(&v);
    assert(tense.has_bpm && tense.bpm >= 92 && tense.bpm <= 100);
    assert(tense.has_stress && tense.stress_from_hrv && tense.stress >= 65);
    assert(tense.stress > calm.stress + 30);

    /* Binärt 0x20-paket till iPhone. */
    uint8_t out[8];
    assert(vitals_encode(VITALS_OK, &calm, out) == 8);
    assert(out[0] == 0x20 && out[1] == VITALS_OK);
    assert((out[2] & (VITALS_FLAG_BPM | VITALS_FLAG_STRESS | VITALS_FLAG_HRV | VITALS_FLAG_RMSSD)) ==
           (VITALS_FLAG_BPM | VITALS_FLAG_STRESS | VITALS_FLAG_HRV | VITALS_FLAG_RMSSD));
    assert(out[3] == (uint8_t)calm.bpm);
    assert(out[4] == (uint8_t)calm.stress);
    assert((int)(out[5] | ((uint16_t)out[6] << 8)) == calm.rmssd_ms);

    assert(vitals_encode(VITALS_NO_CONTACT, NULL, out) == 8);
    assert(out[0] == 0x20 && out[1] == VITALS_NO_CONTACT && out[2] == 0);
}

int main(void) {
    meter();
    interaction();
    personality();
    vitals_check();
    reference();
    stream(23); stream(185); stream(247); stream(517);
    utf8();
    animation();
    puts("OK: IMA ADPCM, 60 s, fyra paketstorlekar, sekvensbyte, UTF-8, puls/HRV-stress samt talstyrning, skärmkanter och gester");
    return 0;
}
