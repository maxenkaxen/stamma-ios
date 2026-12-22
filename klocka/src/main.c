#include <app.h>
#include <Elementary.h>
#include <Ecore_Input.h>
#include <efl_extension.h>
#include <audio_io.h>
#include <dlog.h>
#include <feedback.h>
#include <device/callback.h>
#include <device/display.h>
#include <device/haptic.h>
#include <power.h>
#include <privacy_privilege_manager.h>
#include <notification.h>
#include <tizen_error.h>
#include <sensor.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <math.h>
#include <string.h>
#include "voice.h"
#include "flock.h"
#include "link.h"
#include "reverse.h"
#include "vitals.h"
#include <stdlib.h>
#include <time.h>

#define LOG(...) dlog_print(DLOG_WARN, "ButlerCharm", __VA_ARGS__)
#define MIC "http://tizen.org/privilege/recorder"
#define HEALTH "http://tizen.org/privilege/healthinfo"
#define ROWS 5
#define LAST (ROWS+1)
#define HOLD_BACK 0.14
#define HOLD_TOUCH 0.18
/* Så ofta klockan väcker mobilen, så att mobilen hinner hämta notiser från servern. */
#define PING_EVERY 300
#define PING_AFTER_SLEEP 60
#define NOTICE_EXTRA "notis"

typedef enum { WAIT, SCAN, CODE, CONFIRM, IDLE, TALK, FLUSH, THINK, MEASURING, RESULT, PROBLEM, FETCH, VERIFY, CARD, MORE, DECIDE, INFO } Phase;
typedef enum { FREE, TOUCH, BACK } Button;
static struct {
    Evas_Object *win, *canvas, *label[ROWS+2];
    Ecore_Timer *timer, *pulses, *wake_timer;
    Ecore_Animator *animator;
    int remaining, choice;
    uint8_t action;
    double card_until, lively_until;
    char tag[17];
    Phase pressed_phase;
    int period;
    Motion motion;
    int finger_x, finger_y;
    bool steering;
    double ripple_at, live_audio, bloom_at, last_voice_pulse;
    int next_pulse;
    float prev_energy;
    size_t measured;
    Ecore_Event_Handler *press, *release;
    bool active, locked, linked, opened, asked, pressed, moved, allow_hold, back_grabbed;
    Phase phase;
    Button button;
    double down, start, deadline, next_frame, retry, last_frame, clock, hint_at;
    int x,y;
    unsigned mtu;
    size_t outstanding;
    float energy, spin, compact;
    bool recording;
    bool wake_watch, reopen_on_wake;
    double paused_at, screen_off_at, last_reopen;
    sensor_listener_h hrm_sensor, stress_sensor, ppg_sensor;
    Vitals vitals;
    VitalsMode pending_vitals;
    bool health_asked;
    int shown_bpm;
    double last_beat_pulse;
    haptic_device_h haptic;
    int buzz_ms, buzz_strength;
    Voice voice;
    char code[7];
    char message[513];
    unsigned short line[514];
    int lines, page;
    double pinged, last_seen, ping_at, open_until, action_at;
    uint8_t action_retry;
    char open_notice[24];
    /* Resultat av notiser som klockan ska berätta för telefonen, äldst först. */
    int reports[4];
    int report_count;
} app;
static pthread_mutex_t audio_lock = PTHREAD_MUTEX_INITIALIZER;

typedef enum { MIC_IDLE, MIC_WARM, MIC_RECORD, MIC_DESTROY } MicMode;
static struct {
    pthread_t thread;
    pthread_mutex_t lock;
    pthread_cond_t cond;
    bool running, quit;
    MicMode want;
    uintptr_t req_id, active_id;
} mic = {
    .lock = PTHREAD_MUTEX_INITIALIZER,
    .cond = PTHREAD_COND_INITIALIZER,
};

static void label(int index, const char *s, int px, int y, int brightness) {
    Evas_Object *o = app.label[index];
    evas_object_text_font_set(o,"Tizen:style=Regular",px);
    evas_object_text_text_set(o,s);
    int w,h;
    evas_object_geometry_get(o,NULL,NULL,&w,&h);
    evas_object_move(o,(SIDE-w)/2,y-h/2);
    /* Vit skrift mot svart. En mjuk svart skugga håller den läsbar ovanpå de vita stararna. */
    int ink=brightness<150 ? 150 : brightness>255 ? 255 : brightness;
    evas_object_text_style_set(o,EVAS_TEXT_STYLE_SOFT_SHADOW);
    evas_object_text_shadow_color_set(o,0,0,0,220);
    evas_object_color_set(o,ink,ink,ink,255);
    evas_object_show(o);
}

static void hide_labels(void) {
    for (int i=0;i<=LAST;++i) evas_object_hide(app.label[i]);
}

/* Mät med klockans egna typsnitt, utan att tolka texten som HTML.
   Dela långa ord vid hela UTF-8-tecken och behåll resten på nästa sida. */
static void wrap(void) {
    app.lines = app.page = 0;
    Evas_Object *test = app.label[1];
    evas_object_text_font_set(test,"Tizen:style=Regular",23);
    size_t start=0, n=strlen(app.message);
    while (start<n) {
        size_t end=start, word=start;
        app.line[app.lines++]=start;
        while (end<n) {
            if (app.message[end]==' ') word=end+1;
            size_t next=end+1;
            while (next<n && (app.message[next]&0xc0)==0x80) ++next;
            char keep=app.message[next];
            app.message[next]=0;
            evas_object_text_text_set(test,app.message+start);
            app.message[next]=keep;
            if (evas_object_text_horiz_advance_get(test)>246 && end!=start) {
                if (word>start) end=word;
                break;
            }
            end=next;
        }
        start=end;
        while (start<n && app.message[start]==' ') ++start;
    }
    app.line[app.lines]=n;
}

static void vibrate(int ms, int strength) {
    if (!app.active) return;
    if (app.haptic) {
        haptic_effect_h eff=NULL;
        if (device_haptic_vibrate(app.haptic,ms,strength,&eff)==0) return;
    }
    feedback_play_type(FEEDBACK_TYPE_VIBRATION,FEEDBACK_PATTERN_TAP);
}

static void tap_click(void) {
    vibrate(10,28);
}

/* Enstaka korta pulser vid start, två vid svar, tre när ett val krävs. */
static Eina_Bool pulse(void *data) {
    if (app.active && app.remaining>0) {
        vibrate(app.buzz_ms,app.buzz_strength);
        if (--app.remaining>0) return ECORE_CALLBACK_RENEW;
    }
    app.pulses=NULL;
    return ECORE_CALLBACK_CANCEL;
}

static void buzz(int count) {
    if (app.pulses) { ecore_timer_del(app.pulses); app.pulses=NULL; }
    if (!app.active || !count) return;
    app.buzz_ms=count==1 ? 18 : count==2 ? 16 : 18;
    app.buzz_strength=count==1 ? 52 : count==2 ? 56 : 66;
    app.remaining=count;
    if (pulse(NULL)) app.pulses=ecore_timer_add(.15,pulse,NULL);
}

static bool viewing(void) {
    return app.phase==CARD || app.phase==DECIDE || app.phase==MORE ||
           app.phase==INFO || app.phase==VERIFY || app.phase==FETCH;
}

static int choose(int x, int y) {
    if (y<162 || y>251) return 0;
    if (x>=61 && x<=151) return 0x12;
    if (x>=209 && x<=299) return 0x11;
    return 0;
}

static void option(int row, int x, const char *text, bool hot) {
    label(row,text,hot ? 32 : 27,207,hot ? 255 : 220);
    int w,h;
    evas_object_geometry_get(app.label[row],NULL,NULL,&w,&h);
    evas_object_move(app.label[row],x-w/2,207-h/2);
}

static void captions(void) {
    hide_labels();
    if (app.phase==WAIT) {
        label(0,"Öppna Charm i Butlern",20,237,230);
        label(1,"Sök iPhone",22,276,255);
    } else if (app.phase==SCAN) {
        label(0,"Söker iPhone",22,256,239);
    } else if (app.phase==CODE || app.phase==CONFIRM) {
        label(0,app.code,42,235,255);
        label(1,app.phase==CODE ? "Bekräfta på iPhone" : "Tryck om de stämmer",18,279,194);
    } else if (app.phase==VERIFY) {
        label(0,app.code,39,230,252);
        label(1,"Skriv i Charm på mobilen",16,274,200);
    } else if (app.phase==FETCH) {
        label(0,app.action==0x13 ? "Nytt samtal" :
                app.action==0x11 || app.action==0x12 ? "Skickar ditt val" : "Hämtar förslag",20,268,230);
    } else if (app.phase==DECIDE) {
        label(0,"Håll in ditt val",23,130,250);
        option(1,106,"Nej",app.choice==0x12);
        option(2,254,"Ja",app.choice==0x11);
        label(3,"Tillbaka",17,286,174);
    } else if (app.phase==IDLE) {
        label(0,"Håll in och prata",23,244,240);
        label(1,"↑  Förslag",17,286,178);
    } else if (app.phase==TALK) {
        label(0,"Lyssnar",23,256,245);
    } else if (app.phase==FLUSH) {
        label(0,"Skickar",21,274,206);
    } else if (app.phase==MEASURING) {
        const char *title=app.vitals.mode==VITALS_PULSE ? "Mäter puls" :
                          app.vitals.mode==VITALS_STRESS ? "Mäter stress" : "Mäter puls & stress";
        label(0,title,21,238,245);
        if (app.shown_bpm>0) {
            char live[32];
            snprintf(live,sizeof live,"%d slag/min",app.shown_bpm);
            label(1,live,22,272,220);
        } else {
            label(1,"Håll armen stilla",17,272,188);
        }
        label(2,"Tryck för att avbryta",15,302,158);
    } else if (app.phase==THINK && !app.lines) {
        label(0,"Tänker",21,264,224);
        if (!app.hint_at) label(1,"Tryck för att avbryta",16,291,164);
    } else {
        const char *head=app.phase==CARD || app.phase==MORE ? "Förslag" :
                         app.phase==INFO ? "Butlern" : app.phase==RESULT ? "Butlern" : app.phase==THINK ? "Du" : "Prova igen";
        label(0,head,17,100,170);
        int start=app.page*ROWS, rows=app.lines-start;
        if (rows>ROWS) rows=ROWS;
        int y=193-(rows-1)*15;
        for (int i=0;i<rows;++i) {
            int from=app.line[start+i], end=app.line[start+i+1];
            if (end>from && app.message[end-1]==' ') --end;
            char keep=app.message[end];
            app.message[end]=0;
            label(1+i,app.message+from,23,y+i*30,250);
            app.message[end]=keep;
        }
        char hint[48];
        if (app.phase==CARD && (app.page+1)*ROWS>=app.lines)
            snprintf(hint,sizeof hint,"Välj svar");
        else if (app.phase==MORE) snprintf(hint,sizeof hint,"Nästa förslag");
        else if (app.phase==INFO && app.lines<=ROWS) snprintf(hint,sizeof hint,"Klar");
        else if (app.lines>ROWS)
            snprintf(hint,sizeof hint,"‹    %d / %d    ›",app.page+1,(app.lines+ROWS-1)/ROWS);
        else snprintf(hint,sizeof hint,"%s",app.phase==THINK ? "Tänker" :
                      app.linked ? "Håll in och prata" : "Tryck för att söka");
        label(LAST,hint,17,298,174);
    }
}

static void ripple(int x,int y) {
    app.motion.origin_x=x;
    app.motion.origin_y=y;
    app.ripple_at=ecore_time_get();
    app.next_frame=0;
}

static void show(Phase phase, const char *text) {
    if (phase==TALK || phase==RESULT) ripple(180,phase==RESULT ? 65 : 147);
    if (phase==RESULT || ((phase==CARD || phase==INFO) && (app.phase==FETCH || app.phase==THINK)))
        app.bloom_at=ecore_time_get();
    if (phase==TALK) {
        app.motion.pulse_amp[0]=app.motion.pulse_amp[1]=0.f;
        app.prev_energy=0.f;
        app.last_voice_pulse=0.0;
    }
    app.phase=phase;
    app.choice=0;
    app.lively_until=ecore_time_get()+15;
    snprintf(app.message,sizeof app.message,"%s",text ? text : "");
    wrap();
    captions();
    app.next_frame=0;
}

static void frame(double now) {
    float dt=now-app.last_frame;
    if (dt<0 || dt>.15f) dt=.1f;
    app.last_frame=now;
    float target=0, progress=0;
    if (app.phase==TALK) {
        pthread_mutex_lock(&audio_lock);
        if (app.measured!=app.voice.produced) {
            app.measured=app.voice.produced;
            app.live_audio=now+.075;
        }
        if (now<app.live_audio) target=fmaxf(app.voice.crest,app.voice.level);
        app.voice.crest=0;
        pthread_mutex_unlock(&audio_lock);
        progress=(now-app.start)/VOICE_SECONDS;
        if (progress>1) progress=1;
    }
    if (app.phase==MEASURING) {
        double span=app.vitals.mode==VITALS_PULSE ? 8.0 : 13.0;
        progress=fminf(1.f,(float)((now-app.start)/span));
    }
    if (app.phase==DECIDE && app.choice && !app.moved && app.button==TOUCH)
        progress=fminf(1,(now-app.down)/.85f);
    float spin=app.phase==FLUSH ? 1.12f : (app.phase==THINK || app.phase==FETCH) ? 1.f : 0.f;
    float compact=app.lines>0;
    app.energy+=(target-app.energy)*fminf(1,dt*(target>app.energy ? 42 : 13));
    Motion *m=&app.motion;
    m->age=now-app.ripple_at;
    bool follow=app.button==TOUCH && app.steering &&
                (app.phase==IDLE || app.phase==WAIT || app.phase==TALK);
    float old_mx=m->x, old_my=m->y;
    float k=fminf(1,dt*19);
    m->x+=(app.finger_x-m->x)*k;
    m->y+=(app.finger_y-m->y)*k;
    float inv_dt=dt>.004f ? 1.f/dt : 60.f;
    float raw_vx=follow ? fmaxf(-420.f,fminf(420.f,(m->x-old_mx)*inv_dt)) : 0.f;
    float raw_vy=follow ? fmaxf(-420.f,fminf(420.f,(m->y-old_my)*inv_dt)) : 0.f;
    float vk=fminf(1,dt*(follow ? 12.f : 5.f));
    m->vx+=(raw_vx-m->vx)*vk;
    m->vy+=(raw_vy-m->vy)*vk;
    m->pull+=((follow ? 1.f : 0.f)-m->pull)*fminf(1,dt*(follow ? 17 : 4.2f));
    float want_listen=app.phase==TALK ? 1.f : 0.f;
    m->listen+=(want_listen-m->listen)*fminf(1,dt*(want_listen>m->listen ? 7.f : 5.f));
    float b_age=(float)(now-app.bloom_at);
    float b_val=(app.bloom_at>0 && b_age>=0.f && b_age<.95f) ? (1.f-b_age*(1.f/.95f)) : 0.f;
    m->bloom=b_val*b_val;
    if (app.phase==TALK && target>.18f && target>app.prev_energy+.12f && now-app.last_voice_pulse>.24) {
        int slot=app.next_pulse & 1;
        app.next_pulse++;
        m->pulse_age[slot]=0.f;
        m->pulse_amp[slot]=fminf(1.f,.45f+target*.65f);
        app.last_voice_pulse=now;
    }
    if (app.phase==MEASURING && !app.ppg_sensor) {
        double step=app.shown_bpm>0 ? 60.0/(double)app.shown_bpm : 1.0;
        if (now-app.last_beat_pulse>=step) {
            int slot=app.next_pulse & 1;
            app.next_pulse++;
            m->pulse_age[slot]=0.f;
            m->pulse_amp[slot]=.45f;
            app.last_beat_pulse=now;
        }
    }
    app.prev_energy=app.energy;
    for (int w=0; w<2; ++w) {
        if (m->pulse_amp[w]>.001f) {
            m->pulse_age[w]+=dt*1.45f;
            if (m->pulse_age[w]>=1.f) m->pulse_amp[w]=0.f;
        }
    }
    app.spin+=(spin-app.spin)*fminf(1,dt*(app.phase==FLUSH ? 9 : 7));
    app.compact+=(compact-app.compact)*fminf(1,dt*12);
    const float speed[]={.78f,1.0f,1.12f,.62f};
    app.clock+=dt*((app.phase==WAIT ? .83 : speed[app.period])+app.energy*2.35+m->pull*.52);
    uint32_t *pixels=evas_object_image_data_get(app.canvas,EINA_TRUE);
    if (!pixels) return;
    flock_draw(pixels,evas_object_image_stride_get(app.canvas)/4,app.clock,
               app.energy,app.spin,app.compact,progress,app.period,m);
    evas_object_image_data_set(app.canvas,pixels);
    evas_object_image_data_update_add(app.canvas,0,0,SIDE,SIDE);
    /* Animatören följer skärmen. Undvik en andra spärr som tappar
       varannan bild när tiden mellan bildrutorna varierar. */
    bool live=app.phase==TALK || app.phase==MEASURING || spin || app.button!=FREE || now<app.lively_until;
    app.next_frame=now+(live ? 0 : .028);
}

static Eina_Bool animate(void *data) {
    double now=ecore_time_get();
    if (app.active && now>=app.next_frame) frame(now);
    return ECORE_CALLBACK_RENEW;
}

static void reopen_self(void) {
    double now=ecore_time_get();
    if (now-app.last_reopen<1.0) return;
    app.last_reopen=now;
    app_control_h req=NULL;
    if (app_control_create(&req)==0 && req) {
        app_control_set_operation(req,APP_CONTROL_OPERATION_DEFAULT);
        app_control_set_app_id(req,"se.butlern.charm");
        int err=app_control_send_launch_request(req,NULL,NULL);
        LOG("reopen on wake %d",err);
        app_control_destroy(req);
    }
    if (app.win) elm_win_raise(app.win);
}

static Eina_Bool wake_reopen_cb(void *data) {
    (void)data;
    app.wake_timer=NULL;
    if (app.active || !app.reopen_on_wake) return ECORE_CALLBACK_CANCEL;
    display_state_e st=DISPLAY_STATE_NORMAL;
    if (device_display_get_state(&st)==0 && st!=DISPLAY_STATE_NORMAL)
        return ECORE_CALLBACK_CANCEL;
    app.reopen_on_wake=false;
    reopen_self();
    return ECORE_CALLBACK_CANCEL;
}

/* På SM-R500 skickas displayläget som heltalsvärde i pekaren value, inte via pekare. */
static void display_state_cb(device_callback_e type, void *value, void *user_data) {
    (void)user_data;
    if (type!=DEVICE_CALLBACK_DISPLAY_STATE) return;
    display_state_e st=(display_state_e)(intptr_t)value;
    double now=ecore_time_get();
    if (st==DISPLAY_STATE_SCREEN_OFF) {
        app.screen_off_at=now;
        if (app.wake_timer) { ecore_timer_del(app.wake_timer); app.wake_timer=NULL; }
        if (app.active || (app.paused_at>0 && now-app.paused_at<1.0))
            app.reopen_on_wake=true;
    } else if (st==DISPLAY_STATE_NORMAL) {
        if (!app.active && app.reopen_on_wake) {
            if (app.wake_timer) ecore_timer_del(app.wake_timer);
            app.wake_timer=ecore_timer_add(.18,wake_reopen_cb,NULL);
        }
    }
}

static void complete(Phase phase, const char *msg);

static bool notice_id(const char *msg, char *id, size_t size) {
    size_t n=strspn(msg,"0123456789");
    if (!n || n>=size || msg[n]!='|') return false;
    memcpy(id,msg,n);
    id[n]=0;
    return true;
}

/* Max tryckte på en notis på klockan: be mobilen visa den, så att den öppnas där. */
static void open_on_phone(void) {
    if (!*app.open_notice) return;
    if (ecore_time_get()>app.open_until) { app.open_notice[0]=0; return; }
    if (!app.linked || link_busy()) return;
    uint8_t packet[24]={0x16};
    size_t n=strlen(app.open_notice);
    memcpy(packet+1,app.open_notice,n);
    if (link_send(packet,n+1)) {
        LOG("open notice %s",app.open_notice);
        app.open_notice[0]=0;
    }
}

static void control_app(app_control_h req, void *data) {
    (void)data;
    char *extra=NULL;
    if (req && app_control_get_extra_data(req,NOTICE_EXTRA,&extra)==APP_CONTROL_ERROR_NONE && extra) {
        char id[sizeof app.open_notice];
        if (notice_id(extra,id,sizeof id)) {
            snprintf(app.open_notice,sizeof app.open_notice,"%s",id);
            app.open_until=ecore_time_get()+30;
            const char *title=strchr(extra,'|')+1;
            const char *body=strchr(title,'|');
            complete(INFO,body ? body+1 : title);
            open_on_phone();
        }
        free(extra);
    }
    if (app.win) elm_win_raise(app.win);
}

/* Ett besked från mobilen blir en vanlig notis på klockan: den vibrerar och syns i notislistan. */
/* Sant när inget annat använder länken: inget ljud, inga förslag, ingen mätning. */
static bool link_quiet(void) {
    return app.linked && app.button==FREE && !app.outstanding && !app.action_retry &&
           app.phase!=THINK && app.phase!=TALK && app.phase!=FLUSH && app.phase!=MEASURING &&
           app.phase!=FETCH && app.phase!=VERIFY && app.phase!=DECIDE;
}

/* Ett kvitto i taget. Nästa går när länken är ledig igen. */
static void send_reports(void) {
    if (!app.report_count || !link_quiet()) return;
    uint8_t report[16]={0x17};
    int n=snprintf((char*)report+1,sizeof report-1,"%d",app.reports[0]);
    bool valid=n>0 && (size_t)n<sizeof report-1;
    if (valid && !link_soft(report,(size_t)n+1)) return;
    --app.report_count;
    memmove(app.reports,app.reports+1,sizeof app.reports[0]*(size_t)app.report_count);
}

static void report_notice(int rc) {
    if (app.report_count==(int)(sizeof app.reports/sizeof app.reports[0])) {
        memmove(app.reports,app.reports+1,sizeof app.reports-sizeof app.reports[0]);
        --app.report_count;
    }
    app.reports[app.report_count++]=rc;
    send_reports();
}

static void post_notice(const char *msg) {
    char id[sizeof app.open_notice];
    /* Telefonen får veta även när notisen inte gick att läsa, så att felet syns i dess logg. */
    if (!msg || !notice_id(msg,id,sizeof id)) { report_notice(-1000); return; }
    const char *title=strchr(msg,'|')+1;
    const char *sep=strchr(title,'|');
    if (!sep) { report_notice(-1000); return; }
    char head[96];
    text_clean(head,sizeof head,(const uint8_t*)title,(size_t)(sep-title));
    notification_h n=notification_create(NOTIFICATION_TYPE_NOTI);
    if (!n) {
        int err=get_last_result();
        report_notice(err ? err : -1001);
        return;
    }
    /* Notisen tänder skärmen. Butlern ska inte lägga sig ovanpå den då. */
    app.reopen_on_wake=false;
    if (app.wake_timer) { ecore_timer_del(app.wake_timer); app.wake_timer=NULL; }
    app_control_h open=NULL;
    notification_set_text(n,NOTIFICATION_TEXT_TYPE_TITLE,*head ? head : "Butlern",NULL,NOTIFICATION_VARIABLE_TYPE_NONE);
    notification_set_text(n,NOTIFICATION_TEXT_TYPE_CONTENT,sep+1,NULL,NOTIFICATION_VARIABLE_TYPE_NONE);
    notification_set_vibration(n,NOTIFICATION_VIBRATION_TYPE_DEFAULT,NULL);
    notification_set_display_applist(n,NOTIFICATION_DISPLAY_APP_ALL|NOTIFICATION_DISPLAY_APP_ACTIVE);
    if (app_control_create(&open)==APP_CONTROL_ERROR_NONE) {
        app_control_set_app_id(open,"se.butlern.charm");
        app_control_add_extra_data(open,NOTICE_EXTRA,msg);
        notification_set_launch_option(n,NOTIFICATION_LAUNCH_OPTION_APP_CONTROL,open);
    }
    int rc=notification_post(n);
    if (rc) LOG("notice post %d",rc);
    report_notice(rc);
    if (open) app_control_destroy(open);
    notification_free(n);
}

/* Väggklockans tid räknar även när klockan sover, till skillnad från ecore_time_get. */
static double awake_time(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_BOOTTIME,&ts)) return ecore_time_get();
    return ts.tv_sec+ts.tv_nsec/1e9;
}

/* Varje paket väcker Butlern i mobilen en stund, och då hämtar den det som är nytt. */
static void ping_phone(void) {
    double now=awake_time();
    bool slept=app.last_seen>0 && now-app.last_seen>30;
    app.last_seen=now;
    /* Efter sömn väntar klockan två sekunder, så att Max hinner börja prata först om han vill. */
    if (slept && now-app.pinged>=PING_AFTER_SLEEP) app.ping_at=now+2;
    else if (!app.ping_at && now-app.pinged>=PING_EVERY) app.ping_at=now;
    if (!app.ping_at || now<app.ping_at) return;
    if (!link_quiet()) return;
    if (link_ping()) {
        app.pinged=now;
        app.ping_at=0;
    }
}

static void daytime(void) {
    time_t timestamp=time(NULL);
    struct tm local;
    if (!localtime_r(&timestamp,&local)) return;
    int h=local.tm_hour;
    app.period=h<6 ? 3 : h<11 ? 0 : h<17 ? 1 : h<21 ? 2 : 3;
}

static void display_lock(bool enabled) {
    if (app.locked) device_power_release_lock(POWER_LOCK_DISPLAY);
    app.locked=enabled && device_power_request_lock(POWER_LOCK_DISPLAY,(VOICE_SECONDS+50)*1000)==0;
}

static void complete(Phase phase, const char *msg);

static void samples(audio_in_h input, size_t nbytes, void *data) {
    const void *buf=NULL;
    unsigned len=0;
    if (audio_in_peek(input,&buf,&len)) return;
    if (buf && len) {
        pthread_mutex_lock(&audio_lock);
        if (app.recording) voice_push(&app.voice,buf,len/sizeof(int16_t));
        pthread_mutex_unlock(&audio_lock);
    }
    audio_in_drop(input);
}

static void mic_started(void *data) {
    if ((uintptr_t)data!=mic.active_id || app.phase!=TALK) return;
    app.start=ecore_time_get();
    app.deadline=app.start+VOICE_SECONDS;
    buzz(1);
}

static void mic_failed(void *data) {
    if ((uintptr_t)data!=mic.active_id || app.phase!=TALK) return;
    complete(PROBLEM,"Kunde inte starta mikrofonen.");
}

static void *mic_worker(void *arg) {
    (void)arg;
    audio_in_h handle=NULL;
    bool prepared=false;
    uintptr_t done_id=0;
    for (;;) {
        pthread_mutex_lock(&mic.lock);
        while (!mic.quit &&
               ((mic.want==MIC_DESTROY && !handle) ||
                (mic.want==MIC_WARM && handle && !prepared) ||
                (mic.want==MIC_RECORD && prepared && done_id==mic.req_id) ||
                (mic.want==MIC_IDLE && !prepared))) {
            pthread_cond_wait(&mic.cond,&mic.lock);
        }
        bool quit=mic.quit;
        MicMode want=quit ? MIC_DESTROY : mic.want;
        uintptr_t id=mic.req_id;
        pthread_mutex_unlock(&mic.lock);

        if (want==MIC_DESTROY) {
            if (prepared && handle) { audio_in_unprepare(handle); prepared=false; LOG("mic off"); }
            if (handle) {
                audio_in_unset_stream_cb(handle);
                audio_in_destroy(handle);
                handle=NULL;
            }
            if (quit) break;
        } else if (want==MIC_IDLE || want==MIC_WARM) {
            if (prepared && handle) {
                audio_in_unprepare(handle);
                prepared=false;
                LOG("mic off");
            }
            if (want==MIC_WARM && !handle) {
                int err=audio_in_create(VOICE_RATE,AUDIO_CHANNEL_MONO,AUDIO_SAMPLE_TYPE_S16_LE,&handle);
                if (!err) err=audio_in_set_stream_cb(handle,samples,NULL);
                if (err && handle) {
                    audio_in_unset_stream_cb(handle);
                    audio_in_destroy(handle);
                    handle=NULL;
                }
                if (err) {
                    /* Undvik spinnloop om skapandet misslyckades. */
                    pthread_mutex_lock(&mic.lock);
                    if (mic.want==MIC_WARM) mic.want=MIC_IDLE;
                    pthread_mutex_unlock(&mic.lock);
                }
            }
        } else if (want==MIC_RECORD) {
            if (prepared && done_id!=id && handle) {
                audio_in_unprepare(handle);
                prepared=false;
            }
            int err=0;
            if (handle) {
                err=audio_in_prepare(handle);
                if (err) {
                    audio_in_unset_stream_cb(handle);
                    audio_in_destroy(handle);
                    handle=NULL;
                }
            }
            if (!handle) {
                err=audio_in_create(VOICE_RATE,AUDIO_CHANNEL_MONO,AUDIO_SAMPLE_TYPE_S16_LE,&handle);
                if (!err) err=audio_in_set_stream_cb(handle,samples,NULL);
                if (!err) err=audio_in_prepare(handle);
                if (err && handle) {
                    audio_in_unset_stream_cb(handle);
                    audio_in_destroy(handle);
                    handle=NULL;
                }
            }
            done_id=id;
            if (!err) {
                prepared=true;
                LOG("mic on");
                ecore_main_loop_thread_safe_call_async(mic_started,(void*)id);
            } else {
                LOG("mic error %d",err);
                pthread_mutex_lock(&mic.lock);
                if (mic.want==MIC_RECORD && mic.req_id==id) mic.want=MIC_IDLE;
                pthread_mutex_unlock(&mic.lock);
                ecore_main_loop_thread_safe_call_async(mic_failed,(void*)id);
            }
        }
    }
    return NULL;
}

static bool mic_start(void) {
    if (mic.running) return true;
    mic.quit=false;
    if (pthread_create(&mic.thread,NULL,mic_worker,NULL)!=0) return false;
    mic.running=true;
    return true;
}

static void mic_set(MicMode mode) {
    if (!mic.running && mode!=MIC_WARM && mode!=MIC_RECORD) return;
    if (!mic_start()) return;
    pthread_mutex_lock(&mic.lock);
    mic.want=mode;
    pthread_cond_signal(&mic.cond);
    pthread_mutex_unlock(&mic.lock);
}

static void mic_warm(void) {
    if (!app.active || !app.linked) return;
    ppm_check_result_e state;
    if (!ppm_check_permission(MIC,&state) && state==PRIVACY_PRIVILEGE_MANAGER_CHECK_RESULT_ALLOW)
        mic_set(MIC_WARM);
}

static void stop_mic(bool destroy) {
    pthread_mutex_lock(&audio_lock);
    app.recording=false;
    pthread_mutex_unlock(&audio_lock);
    ++mic.active_id;
    mic_set(destroy ? MIC_DESTROY : (app.active && app.linked ? MIC_WARM : MIC_DESTROY));
}

static void mic_shutdown(void) {
    pthread_mutex_lock(&audio_lock);
    app.recording=false;
    pthread_mutex_unlock(&audio_lock);
    ++mic.active_id;
    if (!mic.running) return;
    pthread_mutex_lock(&mic.lock);
    mic.quit=true;
    mic.want=MIC_DESTROY;
    pthread_cond_signal(&mic.cond);
    pthread_mutex_unlock(&mic.lock);
    pthread_join(mic.thread,NULL);
    mic.running=false;
    mic.quit=false;
}

static void stop_one_sensor(sensor_listener_h *slot) {
    if (!*slot) return;
    sensor_listener_stop(*slot);
    sensor_destroy_listener(*slot);
    *slot=NULL;
}

static void vitals_stop(void) {
    stop_one_sensor(&app.hrm_sensor);
    stop_one_sensor(&app.stress_sensor);
    stop_one_sensor(&app.ppg_sensor);
}

static void emit_beat_pulse(double now, float amp) {
    if (now-app.last_beat_pulse<0.35) return;
    int slot=app.next_pulse & 1;
    app.next_pulse++;
    app.motion.pulse_age[slot]=0.f;
    app.motion.pulse_amp[slot]=amp;
    app.last_beat_pulse=now;
}

static void hrm_cb(sensor_h sensor, sensor_event_s *event, void *data) {
    (void)sensor; (void)data;
    if (app.phase!=MEASURING || !event || event->value_count<1) return;
    vitals_push_hrm(&app.vitals,event->values[0]);
    if (app.vitals.last_bpm>0 && app.vitals.last_bpm!=app.shown_bpm) {
        app.shown_bpm=app.vitals.last_bpm;
        captions();
    }
}

static void stress_cb(sensor_h sensor, sensor_event_s *event, void *data) {
    (void)sensor; (void)data;
    if (app.phase!=MEASURING || !event || event->value_count<1) return;
    vitals_push_stress(&app.vitals,event->values[0]);
}

static void ppg_cb(sensor_h sensor, sensor_event_s *event, void *data) {
    (void)sensor; (void)data;
    if (app.phase!=MEASURING || !event || event->value_count<1) return;
    double now=ecore_time_get();
    if (vitals_push_ppg(&app.vitals,event->values[0],now*1000.0))
        emit_beat_pulse(now,.58f);
}

static bool start_one_sensor(sensor_type_e kind, unsigned interval_ms,
                             sensor_event_cb cb, sensor_listener_h *slot) {
    bool supported=false;
    if (sensor_is_supported(kind,&supported) || !supported) return false;
    sensor_h s=NULL;
    if (sensor_get_default_sensor(kind,&s) || !s) return false;
    sensor_listener_h l=NULL;
    if (sensor_create_listener(s,&l) || !l) return false;
    sensor_listener_set_option(l,SENSOR_OPTION_DEFAULT);
    if (sensor_listener_set_event_cb(l,interval_ms,cb,NULL) ||
        sensor_listener_start(l)) {
        sensor_destroy_listener(l);
        return false;
    }
    *slot=l;
    return true;
}

static void send_vitals(VitalsStatus status, const VitalsResult *r) {
    if (!app.linked) return;
    uint8_t pkt[8];
    size_t len=vitals_encode(status,r,pkt);
    if (!link_send(pkt,len)) LOG("vitals send failed");
}

static void vitals_begin(VitalsMode mode) {
    vitals_stop();
    vitals_reset(&app.vitals,mode);
    app.shown_bpm=0;
    app.last_beat_pulse=0.0;
    bool got_hrm=start_one_sensor(SENSOR_HRM,200,hrm_cb,&app.hrm_sensor);
    bool got_stress=false, got_ppg=false;
    if (mode!=VITALS_PULSE) {
        got_stress=start_one_sensor(SENSOR_HUMAN_STRESS_MONITOR,1000,stress_cb,&app.stress_sensor);
        got_ppg=start_one_sensor(SENSOR_HRM_LED_GREEN,20,ppg_cb,&app.ppg_sensor);
    }
    LOG("vitals start mode=%d hrm=%d stress=%d ppg=%d",(int)mode,got_hrm,got_stress,got_ppg);
    if (!got_hrm && !got_stress && !got_ppg) {
        send_vitals(VITALS_UNSUPPORTED,NULL);
        app.deadline=ecore_time_get()+30;
        show(THINK,NULL);
        return;
    }
    app.start=ecore_time_get();
    app.deadline=app.start+vitals_timeout(mode);
    display_lock(true);
    show(MEASURING,NULL);
    tap_click();
}

static void finish_vitals(bool cancelled) {
    vitals_stop();
    if (cancelled) {
        send_vitals(VITALS_CANCELLED,NULL);
        display_lock(false);
        show(app.linked ? IDLE : WAIT,NULL);
        return;
    }
    VitalsResult r=vitals_finish(&app.vitals);
    VitalsStatus st=(r.has_bpm || r.has_stress) ? VITALS_OK : VITALS_NO_CONTACT;
    LOG("vitals done st=%d bpm=%d stress=%d hrv=%d rmssd=%d",
        (int)st,r.has_bpm ? r.bpm : -1,r.has_stress ? r.stress : -1,r.stress_from_hrv,r.rmssd_ms);
    send_vitals(st,&r);
    buzz(1);
    app.deadline=ecore_time_get()+45;
    app.hint_at=ecore_time_get()+5;
    show(THINK,NULL);
}

static void health_permitted(ppm_call_cause_e cause, ppm_request_result_e result,
                             const char *priv, void *data) {
    (void)cause; (void)priv; (void)data;
    app.health_asked=false;
    VitalsMode mode=app.pending_vitals;
    app.pending_vitals=0;
    if (result==PRIVACY_PRIVILEGE_MANAGER_REQUEST_RESULT_ALLOW_FOREVER && app.linked && mode) {
        LOG("health permission granted");
        vitals_begin(mode);
    } else if (app.linked) {
        send_vitals(VITALS_DENIED,NULL);
        app.deadline=ecore_time_get()+30;
        show(THINK,NULL);
    }
}

static void request_vitals(const char *msg) {
    if (!app.linked) return;
    VitalsMode mode=vitals_mode_from_text(msg);
    ppm_check_result_e state;
    if (!ppm_check_permission(HEALTH,&state)) {
        if (state==PRIVACY_PRIVILEGE_MANAGER_CHECK_RESULT_ALLOW) {
            vitals_begin(mode);
            return;
        }
        if (state==PRIVACY_PRIVILEGE_MANAGER_CHECK_RESULT_ASK && !app.health_asked) {
            app.health_asked=true;
            app.pending_vitals=mode;
            app.deadline=ecore_time_get()+45;
            if (!ppm_request_permission(HEALTH,health_permitted,NULL)) return;
            app.health_asked=false;
            app.pending_vitals=0;
        }
    }
    send_vitals(VITALS_DENIED,NULL);
    app.deadline=ecore_time_get()+30;
    show(THINK,NULL);
}

static void complete(Phase phase, const char *msg) {
    vitals_stop();
    stop_mic(false);
    app.outstanding=0;
    pthread_mutex_lock(&audio_lock);
    voice_reset(&app.voice);
    pthread_mutex_unlock(&audio_lock);
    display_lock(false);
    show(phase,msg);
}

static void permitted(ppm_call_cause_e cause, ppm_request_result_e result, const char *priv, void *data) {
    app.asked=false;
    if (result==PRIVACY_PRIVILEGE_MANAGER_REQUEST_RESULT_ALLOW_FOREVER) {
        LOG("microphone permission granted");
        mic_warm();
        show(app.linked ? IDLE : WAIT,NULL);
    } else show(PROBLEM,"Ge Butlern tillgång till mikrofonen i klockans inställningar.");
}

static bool microphone_allowed(void) {
    ppm_check_result_e state;
    if (!ppm_check_permission(MIC,&state)) {
        if (state==PRIVACY_PRIVILEGE_MANAGER_CHECK_RESULT_ALLOW) return true;
        if (state==PRIVACY_PRIVILEGE_MANAGER_CHECK_RESULT_ASK) {
            if (app.asked) return false;
            app.asked=true;
            if (!ppm_request_permission(MIC,permitted,NULL)) return false;
            app.asked=false;
        }
    }
    show(PROBLEM,"Tillåt mikrofonen för Butlern i klockans inställningar.");
    return false;
}

static void record(void) {
    if (!app.active || !app.linked || app.phase==TALK || !microphone_allowed()) return;
    if (!mic_start()) {
        complete(PROBLEM,"Kunde inte starta mikrofonen.");
        return;
    }
    pthread_mutex_lock(&audio_lock);
    voice_reset(&app.voice);
    app.recording=true;
    pthread_mutex_unlock(&audio_lock);
    app.measured=0;
    app.live_audio=0;
    app.mtu=link_mtu();
    app.start=ecore_time_get();
    app.deadline=app.start+VOICE_SECONDS;
    display_lock(true);
    show(TALK,NULL);
    pthread_mutex_lock(&mic.lock);
    mic.req_id=++mic.active_id;
    mic.want=MIC_RECORD;
    pthread_cond_signal(&mic.cond);
    pthread_mutex_unlock(&mic.lock);
}

static void release(void) {
    stop_mic(false);
    pthread_mutex_lock(&audio_lock);
    voice_finish(&app.voice);
    bool empty=!app.voice.produced && !app.voice.started && !app.outstanding;
    pthread_mutex_unlock(&audio_lock);
    if (empty) {
        complete(PROBLEM,"Jag hörde inget. Håll in lite längre.");
        return;
    }
    app.deadline=ecore_time_get()+40;
    show(FLUSH,NULL);
}

static void pump(void) {
    if (app.outstanding || !app.linked || link_busy()) return;
    uint8_t packet[VOICE_PACKET];
    pthread_mutex_lock(&audio_lock);
    size_t n=app.voice.produced ? voice_packet(&app.voice,app.mtu,packet) : 0;
    pthread_mutex_unlock(&audio_lock);
    if (n) {
        app.outstanding=n;
        if (!link_send(packet,n)) complete(PROBLEM,"Ljudet kom inte fram. Försök igen.");
    }
}

static void action(uint8_t kind) {
    if (!app.linked) return;
    uint8_t bytes[17]={kind};
    bool deciding=kind==0x11 || kind==0x12;
    if (deciding) {
        if (app.phase!=DECIDE || !app.tag[0] || ecore_time_get()>=app.card_until) {
            show(INFO,"Öppna förslaget igen.");
            return;
        }
        memcpy(bytes+1,app.tag,16);
    }
    if (link_busy()) {
        /* En väckning är på väg till mobilen. Försök igen strax. */
        app.action_retry=kind;
        app.action_at=ecore_time_get()+.3;
        return;
    }
    memset(app.tag,0,sizeof app.tag);
    app.action=kind;
    if (!link_send(bytes,deciding ? 17 : 1)) {
        show(PROBLEM,"Kunde inte nå mobilen. Försök igen.");
        return;
    }
    app.deadline=ecore_time_get()+15;
    tap_click();
    show(FETCH,NULL);
    display_lock(true);
}

static void from_phone(LinkEvent event, const char *msg) {
    if (!app.linked || !msg || (app.phase!=FETCH && app.phase!=VERIFY)) return;
    double now=ecore_time_get();
    if (event==ACCESS_CODE && strlen(msg)==6 && strspn(msg,"0123456789")==6) {
        snprintf(app.code,sizeof app.code,"%s",msg);
        show(VERIFY,NULL);
        app.deadline=now+90;
        display_lock(true);
        buzz(3);
    } else if (event==PROPOSAL && strlen(msg)>16 &&
               strspn(msg,"0123456789abcdefABCDEF")>=16) {
        memcpy(app.tag,msg,16);
        app.tag[16]=0;
        app.card_until=now+115;
        show(CARD,msg+16);
        display_lock(true);
        buzz(3);
    } else {
        display_lock(false);
        show(event==PHONE_ONLY ? MORE : INFO,event==PROPOSAL ? "Läs förslaget i mobilen." : msg);
        buzz(2);
    }
}

static void network(LinkEvent event, const char *msg) {
    switch (event) {
    case ACCESS_CODE:
    case NOTICE:
    case PROPOSAL:
    case PHONE_ONLY:
        from_phone(event,msg);
        break;
    case SCANNING_PHONE:
        app.linked=false;
        display_lock(true);
        show(SCAN,NULL);
        break;
    case COMPARE_CODE:
    case TAP_CODE:
        display_lock(true);
        snprintf(app.code,sizeof app.code,"%s",msg);
        show(event==COMPARE_CODE ? CODE : CONFIRM,NULL);
        break;
    case REVERSE_ERROR:
        app.linked=false;
        complete(PROBLEM,msg);
        break;
    case SEARCHING:
    case PAIR_PHONE:
    case LINK_FAILED:
        app.linked=false;
        if (event==PAIR_PHONE) complete(PROBLEM,"Parkoppla klockan med din iPhone via Bluetooth.");
        else if (event==LINK_FAILED) complete(PROBLEM,"Kontrollera Bluetooth på klockan och telefonen.");
        else if (app.phase!=RESULT) complete(WAIT,NULL);
        else captions();
        break;
    case READY:
        display_lock(false);
        app.linked=true;
        mic_warm();
        /* Mobilen hämtar notiser själv när klockan ansluter. Nästa väckning kommer om fem minuter. */
        app.pinged=awake_time();
        app.ping_at=0;
        if (*app.open_notice) {
            open_on_phone();
            show(INFO,"Öppnas i mobilen.");
        } else if (app.phase!=RESULT && app.phase!=INFO) show(IDLE,NULL);
        else captions();
        break;
    case SENT:
        if (!app.outstanding) break;
        pthread_mutex_lock(&audio_lock);
        voice_ack(&app.voice,app.outstanding);
        bool finished=app.voice.finished;
        pthread_mutex_unlock(&audio_lock);
        app.outstanding=0;
        if (finished) {
            LOG("audio sent");
            voice_reset(&app.voice);
            app.deadline=ecore_time_get()+17;
            app.hint_at=ecore_time_get()+5;
            show(THINK,NULL);
        } else pump();
        break;
    case HEARD:
        if (app.phase==THINK || app.phase==FLUSH) {
            app.outstanding=0;
            voice_reset(&app.voice);
            app.deadline=ecore_time_get()+60;
            show(THINK,msg);
        }
        break;
    case MEASURE:
        if (app.phase==THINK || app.phase==FLUSH || app.phase==IDLE || app.phase==RESULT) {
            app.outstanding=0;
            voice_reset(&app.voice);
            request_vitals(msg);
        }
        break;
    case PHONE_NOTICE:
        post_notice(msg);
        break;
    case ANSWER:
    case PHONE_ERROR:
        if (app.phase==THINK || app.phase==FLUSH || app.phase==MEASURING ||
            (event==PHONE_ERROR && app.phase==TALK)) {
            complete(event==ANSWER && *msg ? RESULT : PROBLEM,*msg ? msg : "Telefonen skickade ett tomt svar.");
            buzz(event==ANSWER ? 2 : 3);
        }
        break;
    }
}

static void open_link(void) {
    if (app.opened) link_close();
    show(WAIT,NULL);
    app.opened=link_open(network);
    if (!app.opened) {
        app.retry=ecore_time_get()+12;
        show(PROBLEM,"Kunde inte starta Bluetooth. Slå på det och tryck igen.");
    }
}

static Eina_Bool tick(void *data) {
    double now=ecore_time_get();
    if (app.active && !app.opened && now>=app.retry) open_link();
    /* Bluetooth sköts även när appen ligger i bakgrunden, så att telefonen kan hålla kopplingen. */
    if (app.opened) link_tick(now);
    ping_phone();
    if (*app.open_notice) open_on_phone();
    if (app.action_retry && now>=app.action_at) {
        uint8_t kind=app.action_retry;
        app.action_retry=0;
        action(kind);
    }
    double hold=app.button==BACK ? HOLD_BACK : HOLD_TOUCH;
    if (app.active && app.button!=FREE && !app.pressed && !app.moved && now-app.down>=hold) {
        app.pressed=true;
        if (app.allow_hold && (app.phase==IDLE || app.phase==RESULT || app.phase==PROBLEM)) record();
    }
    if ((app.phase==FETCH || app.phase==VERIFY) && now>=app.deadline) {
        display_lock(false);
        show(INFO,"Öppna Charm i mobilen och försök igen.");
    }
    if ((app.phase==CARD || app.phase==DECIDE) && now>=app.card_until) {
        display_lock(false);
        memset(app.tag,0,sizeof app.tag);
        show(INFO,"Tiden gick ut. Hämta förslaget igen.");
    }
    if (app.phase==TALK && now>=app.deadline) release();
    if (app.phase==MEASURING && (vitals_ready(&app.vitals,now-app.start) || now>=app.deadline))
        finish_vitals(false);
    if (app.phase==THINK && !app.lines && app.hint_at && now>app.hint_at) {
        app.hint_at=0;
        captions();
    }
    if ((app.phase==FLUSH || app.phase==THINK) && now>=app.deadline)
        complete(PROBLEM,"Inget svar från telefonen. Försök igen.");
    if (app.phase==TALK || app.phase==FLUSH) pump();
    if (app.report_count) send_reports();
    if (!app.animator && app.active && now>=app.next_frame) frame(now);
    bool bg_busy=app.phase==FLUSH || app.phase==THINK || app.phase==MEASURING || reverse_busy() ||
                 (app.report_count>0 && app.linked);
    double delay=(app.phase==TALK || app.phase==FLUSH || app.button!=FREE) ? .012 :
                 !app.active ? (bg_busy ? 1.0 : 5.0) : app.phase==THINK ? .025 : .05;
    ecore_timer_interval_set(app.timer,delay);
    return ECORE_CALLBACK_RENEW;
}

static void down(Button button, int x, int y) {
    if (!app.active || app.button!=FREE || app.asked || app.health_asked) return;
    app.allow_hold=app.linked && (app.phase==IDLE || app.phase==RESULT || app.phase==PROBLEM);
    app.button=button;
    app.pressed_phase=app.phase;
    app.down=ecore_time_get();
    app.lively_until=app.down+15;
    if (app.phase==DECIDE && button==TOUCH) {
        app.choice=choose(x,y);
        if (app.choice) tap_click();
        captions();
    }
    app.x=x; app.y=y;
    app.steering=false;
    if (button==TOUCH && (app.phase==WAIT || app.phase==IDLE)) {
        app.finger_x=x; app.finger_y=y;
        app.motion.x=x; app.motion.y=y;
        app.motion.vx=0; app.motion.vy=0;
        if (y<224) ripple(x,y);
    }
    app.moved=app.pressed=false;
    if (app.allow_hold && app.timer) ecore_timer_interval_set(app.timer,.012);
}

static void up(Button button, int x, int y) {
    if (app.button!=button) return;
    app.button=FREE;
    if (app.phase==TALK) { release(); return; }
    if (app.pressed_phase!=app.phase) return;
    if (app.phase==MEASURING) {
        if (button==BACK || !app.moved) { tap_click(); finish_vitals(true); }
        return;
    }
    if (button==TOUCH && app.steering) return;
    if (button==TOUCH && app.phase==WAIT && (app.moved || app.y<224 || y<224)) return;
    if (viewing()) {
        int dx=x-app.x,dy=y-app.y;
        if (button==BACK || (dy>55 && abs(dy)>abs(dx))) {
            if (app.phase==DECIDE) { app.phase=CARD; captions(); }
            else {
                memset(app.tag,0,sizeof app.tag);
                display_lock(false);
                show(app.linked ? IDLE : WAIT,NULL);
            }
            return;
        }
        if (app.phase==DECIDE) {
            int pick=app.choice;
            app.choice=0;
            if (pick && choose(x,y)==pick && !app.moved && ecore_time_get()-app.down>=.85)
                action((uint8_t)pick);
            else if (!app.moved && y>258) { app.phase=CARD; captions(); }
            else captions();
            return;
        }
        if (app.phase==FETCH || app.phase==VERIFY) return;
        if (app.phase==INFO && app.lines<=ROWS) { show(IDLE,NULL); return; }
        if (dx<-48 && abs(dx)>abs(dy) && (app.phase==CARD || app.phase==MORE)) {
            action(0x14);
            return;
        }
        bool last=(app.page+1)*ROWS>=app.lines;
        if (app.phase==CARD && last && !app.moved && y>=261) {
            app.phase=DECIDE;
            app.choice=0;
            tap_click();
            captions();
            return;
        }
        if (app.phase==MORE && !app.moved) { action(0x14); return; }
        int old_page=app.page;
        if (dx>45 || (!app.moved && x<120)) {
            if (app.page>0) --app.page;
        } else if (!last) ++app.page;
        else if (app.phase==INFO) show(IDLE,NULL);
        if (app.page!=old_page) tap_click();
        captions();
        return;
    }
    if (button==TOUCH && app.linked && (app.phase==IDLE || app.phase==RESULT || app.phase==PROBLEM)) {
        int dy=y-app.y;
        if (abs(dy)>60 && abs(dy)>abs(x-app.x)) {
            action(dy<0 ? 0x10 : 0x13);
            return;
        }
        if (app.phase==IDLE && !app.moved && y>=269) { action(0x10); return; }
    }
    if (app.pressed) return;
    if (button==BACK) {
        if (app.phase==RESULT && app.linked) show(IDLE,NULL);
        /* Lägg appen i bakgrunden i stället för att stänga den: då håller kopplingen till telefonen. */
        else elm_win_lower(app.win);
        return;
    }
    if (app.phase==THINK && !app.moved && (!app.lines || y>268)) {
        tap_click();
        complete(app.linked ? IDLE : WAIT,NULL);
        return;
    }
    if (app.phase==CONFIRM) { tap_click(); reverse_accept(); return; }
    if (app.phase==WAIT || (app.phase==PROBLEM && !app.linked && app.opened)) {
        link_find_phone();
        return;
    }
    if (app.lines>ROWS) {
        int dx=x-app.x,dy=y-app.y;
        int direction=abs(dx)>abs(dy) ? dx : dy;
        int old_page=app.page;
        if (direction>22 || (!app.moved && x<130)) {
            if (app.page>0) --app.page;
        } else app.page=(app.page+1)%((app.lines+ROWS-1)/ROWS);
        if (app.page!=old_page) tap_click();
        captions();
    } else if (app.phase==PROBLEM && !app.linked) open_link();
    else if (app.phase==RESULT || app.phase==PROBLEM) show(IDLE,NULL);
}

static void touch_down(void *data, Evas *e, Evas_Object *o, void *event) {
    Evas_Event_Mouse_Down *ev=event;
    down(TOUCH,ev->canvas.x,ev->canvas.y);
}
static void touch_move(void *data, Evas *e, Evas_Object *o, void *event) {
    Evas_Event_Mouse_Move *ev=event;
    if (app.button!=TOUCH) return;
    app.finger_x=ev->cur.canvas.x;
    app.finger_y=ev->cur.canvas.y;
    int dx=abs(app.finger_x-app.x),dy=abs(app.finger_y-app.y);
    if (!app.moved && (dx>18 || dy>18)) {
        app.moved=true;
        /* Lås rörelsens riktning innan den kan starta en inspelning.
           Lodräta svep i startvyn är fortfarande förslag och nytt samtal. */
        if (app.phase==TALK || app.phase==WAIT || (app.phase==IDLE && dx>=dy))
            app.steering=true;
    }
}
static void touch_up(void *data, Evas *e, Evas_Object *o, void *event) {
    Evas_Event_Mouse_Up *ev=event;
    up(TOUCH,ev->canvas.x,ev->canvas.y);
}
static bool is_back(const char *key) {
    return key && (!strcmp(key,"XF86Back") || !strcmp(key,"Back"));
}
/* På klockan kan fokus ligga på fönstret även när bilden är synlig.
   Läs bara bakåtknappen när just den här appen är i förgrunden. */
static Eina_Bool hardware(void *data, int type, void *event) {
    Ecore_Event_Key *ev=event;
    if (!app.active || !ev || (!is_back(ev->keyname) && !is_back(ev->key)))
        return ECORE_CALLBACK_PASS_ON;
    if (type==ECORE_EVENT_KEY_DOWN) {
        if (app.button!=BACK) LOG("back down");
        down(BACK,0,0);
    } else {
        LOG("back up");
        up(BACK,0,0);
    }
    return ECORE_CALLBACK_DONE;
}

static bool create(void *data) {
    app.win=elm_win_util_standard_add("butlercharm","Butlern");
    if (!app.win) return false;
    elm_win_autodel_set(app.win,EINA_TRUE);
    elm_win_indicator_mode_set(app.win,ELM_WIN_INDICATOR_HIDE);
    Evas *screen=evas_object_evas_get(app.win);
    app.canvas=evas_object_image_filled_add(screen);
    evas_object_image_size_set(app.canvas,SIDE,SIDE);
    evas_object_image_alpha_set(app.canvas,EINA_FALSE);
    evas_object_size_hint_weight_set(app.canvas,EVAS_HINT_EXPAND,EVAS_HINT_EXPAND);
    elm_win_resize_object_add(app.win,app.canvas);
    evas_object_event_callback_add(app.canvas,EVAS_CALLBACK_MOUSE_DOWN,touch_down,NULL);
    evas_object_event_callback_add(app.canvas,EVAS_CALLBACK_MOUSE_MOVE,touch_move,NULL);
    evas_object_event_callback_add(app.canvas,EVAS_CALLBACK_MOUSE_UP,touch_up,NULL);
    app.press=ecore_event_handler_add(ECORE_EVENT_KEY_DOWN,hardware,NULL);
    app.release=ecore_event_handler_add(ECORE_EVENT_KEY_UP,hardware,NULL);
    evas_object_show(app.canvas);
    for (int i=0;i<=LAST;++i) {
        app.label[i]=evas_object_text_add(screen);
        evas_object_pass_events_set(app.label[i],EINA_TRUE);
    }
    evas_object_resize(app.win,SIDE,SIDE);
    evas_object_show(app.win);
    feedback_initialize();
    device_haptic_open(0,&app.haptic);
    int derr=device_add_callback(DEVICE_CALLBACK_DISPLAY_STATE,display_state_cb,NULL);
    app.wake_watch=(derr==0);
    LOG("wake guard %d",derr);
    daytime();
    ecore_animator_frametime_set(1.0/60.0);
    show(WAIT,NULL);
    frame(ecore_time_get());
    app.timer=ecore_timer_add(.05,tick,NULL);
    LOG("started");
    return true;
}

static void pause_app(void *data) {
    double now=ecore_time_get();
    app.active=false;
    app.paused_at=now;
    display_state_e st=DISPLAY_STATE_NORMAL;
    bool off=(device_display_get_state(&st)==0 && st==DISPLAY_STATE_SCREEN_OFF) ||
             (app.screen_off_at>0 && now-app.screen_off_at<1.2);
    app.reopen_on_wake=off;
    app.steering=false;
    app.motion.pull=0;
    app.motion.vx=app.motion.vy=app.motion.listen=app.motion.bloom=0;
    app.motion.pulse_amp[0]=app.motion.pulse_amp[1]=0;
    buzz(0);
    if (app.animator) { ecore_animator_del(app.animator); app.animator=NULL; }
    if (app.phase==DECIDE) { app.phase=CARD; app.choice=0; captions(); }
    if (app.back_grabbed) eext_win_keygrab_unset(app.win,"XF86Back");
    app.back_grabbed=false;
    app.button=FREE;
    if (app.phase==TALK) release();
    if (app.phase==MEASURING) finish_vitals(true);
    vitals_stop();
    stop_mic(true);
    display_lock(false);
}

static void resume_app(void *data) {
    app.active=true;
    app.reopen_on_wake=false;
    if (app.wake_timer) { ecore_timer_del(app.wake_timer); app.wake_timer=NULL; }
    if (app.phase==IDLE || app.phase==WAIT) ripple(180,146);
    daytime();
    app.lively_until=ecore_time_get()+15;
    if (!app.animator) app.animator=ecore_animator_add(animate,NULL);
    if (!app.back_grabbed) app.back_grabbed=eext_win_keygrab_set(app.win,"XF86Back");
    LOG("back enabled %d",app.back_grabbed);
    evas_object_focus_set(app.canvas,EINA_TRUE);
    mic_warm();
    if (app.timer) { ecore_timer_interval_set(app.timer,.05); ecore_timer_reset(app.timer); }
    app.next_frame=0;
}

static void terminate(void *data) {
    buzz(0);
    if (app.wake_timer) { ecore_timer_del(app.wake_timer); app.wake_timer=NULL; }
    if (app.wake_watch) { device_remove_callback(DEVICE_CALLBACK_DISPLAY_STATE,display_state_cb); app.wake_watch=false; }
    if (app.animator) ecore_animator_del(app.animator);
    if (app.press) ecore_event_handler_del(app.press);
    if (app.release) ecore_event_handler_del(app.release);
    if (app.timer) ecore_timer_del(app.timer);
    vitals_stop();
    mic_shutdown();
    display_lock(false);
    if (app.opened) link_close();
    if (app.haptic) { device_haptic_close(app.haptic); app.haptic=NULL; }
    feedback_deinitialize();
}

int main(int argc, char **argv) {
    ui_app_lifecycle_callback_s callbacks={0};
    callbacks.create=create;
    callbacks.pause=pause_app;
    callbacks.resume=resume_app;
    callbacks.terminate=terminate;
    callbacks.app_control=control_app;
    return ui_app_main(argc,argv,&callbacks,NULL);
}
