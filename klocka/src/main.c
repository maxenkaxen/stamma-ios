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
#include <app_preference.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <math.h>
#include <string.h>
#include "voice.h"
#include "view.h"
#include "link.h"
#include "reverse.h"
#include <stdlib.h>
#include <time.h>

#define LOG(...) dlog_print(DLOG_WARN, "StammaKlocka", __VA_ARGS__)
#define MIC "http://tizen.org/privilege/recorder"
#define HOLD_BACK 0.14
#define HOLD_TOUCH 0.18
/* Så ofta klockan väcker mobilen, så att mobilen hinner hämta notiser från servern. */
#define PING_EVERY 60
#define PING_AFTER_SLEEP 45
#define NOTICE_EXTRA "notis"

static View view;
typedef enum { FREE, TOUCH, BACK } Button;
static struct {
    Evas_Object *win, *canvas, *measure, *label[2][LABELS];
    Label labels[2][LABELS];
    int layer, direction, recordings, selected;
    float shift;
    double transition, hint_at;
    Rect old;
    float progress;
    bool redraw, moving, working;
    Ecore_Timer *timer, *pulses, *wake_timer;
    Ecore_Animator *animator;
    int remaining;
    double card_until;
    char tag[17];
    Phase pressed_phase;
    Motion motion;
    double live_audio;
    size_t measured;
    Ecore_Event_Handler *press, *release;
    bool active, locked, opened, asked, pressed, moved, allow_hold, back_grabbed;
    Button button;
    double down, start, deadline, next_frame, retry, last_frame;
    int x,y;
    unsigned mtu;
    size_t outstanding;
    bool recording;
    bool wake_watch, reopen_on_wake;
    double paused_at, screen_off_at, last_reopen;
    haptic_device_h haptic;
    int buzz_ms, buzz_strength;
    Voice voice;
    double pinged, last_seen, ping_at, open_until, action_at, knock_until;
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
    return view.phase==CARD || view.phase==DECIDE || view.phase==MORE ||
           view.phase==INFO || view.phase==VERIFY || view.phase==FETCH;
}

static Eina_Bool animate(void *data);

static void redraw(void) {
    app.moving=true;
    if (app.active && !app.animator) {
        app.last_frame=ecore_time_get();
        app.next_frame=0;
        app.animator=ecore_animator_add(animate,NULL);
    }
}

static int measure(const char *text, int px) {
    evas_object_text_font_set(app.measure,"Tizen:style=Regular",px);
    evas_object_text_text_set(app.measure,text);
    return evas_object_text_horiz_advance_get(app.measure);
}

static void fade(int layer, float opacity, int offset) {
    for (int i=0;i<LABELS;i++) {
        Label *l=&app.labels[layer][i];
        Evas_Object *o=app.label[layer][i];
        if (!*l->text || opacity<=0) { evas_object_hide(o); continue; }
        uint32_t c=l->color;
        int w,h;
        evas_object_geometry_get(o,NULL,NULL,&w,&h);
        int shift=layer==app.layer && i<ROWS ? (int)app.shift : 0;
        evas_object_move(o,l->x-w/2,l->y+offset+shift-h/2);
        evas_object_color_set(o,((c>>16)&255)*opacity,((c>>8)&255)*opacity,
                             (c&255)*opacity,255*opacity);
        evas_object_show(o);
    }
}

static void captions(int direction, bool transition) {
    if (transition) {
        app.layer^=1;
        app.direction=direction;
        app.transition=ecore_time_get();
    }
    int layer=app.layer;
    Label *labels=app.labels[layer];
    view_labels(&view,measure,labels);
    for (int i=0;i<LABELS;i++) {
        Evas_Object *o=app.label[layer][i];
        Label *l=labels+i;
        evas_object_hide(o);
        if (!*l->text) continue;
        evas_object_text_font_set(o,"Tizen:style=Regular",l->px);
        evas_object_text_text_set(o,l->text);
    }
    if (!app.transition) fade(layer,1,0);
    redraw();
}

static bool marks(Phase phase) { return phase==LIST || phase==DECIDE || phase==TALK; }

static void show(Phase phase, const char *text) {
    Phase before=view.phase;
    bool stream=before==STREAM && (phase==STREAM || phase==RESULT);
    int page=stream ? view.page : 0;
    int rows=view.lines-page*ROWS;
    if (!stream) app.shift=0;
    app.redraw|=marks(before) || marks(phase);
    if (stream && phase==RESULT && app.pressed_phase==STREAM) app.pressed_phase=RESULT;
    view.phase=phase;
    view.choice=0;
    app.action_retry=0;
    if (phase!=CARD && phase!=DECIDE) memset(app.tag,0,sizeof app.tag);
    if (phase==IDLE) {
        view.hint=app.recordings<3;
        app.hint_at=ecore_time_get()+5;
    }
    if (!stream || text) view_message(&view,text,measure);
    if (page<view_pages(&view)) view.page=page;
    else if (view.lines) view.page=view_pages(&view)-1;
    if (stream && rows>0 && rows<ROWS && page==view.page && view.lines-page*ROWS>rows)
        app.shift=fminf(24,app.shift+16);
    captions(0,before!=phase && !stream);
}

static void dirty(Rect r) {
    if (r.x<0) { r.w+=r.x; r.x=0; }
    if (r.y<0) { r.h+=r.y; r.y=0; }
    if (r.x+r.w>SIDE) r.w=SIDE-r.x;
    if (r.y+r.h>SIDE) r.h=SIDE-r.y;
    if (r.w>0 && r.h>0) evas_object_image_data_update_add(app.canvas,r.x,r.y,r.w,r.h);
}

static bool frame(double now) {
    float dt=now-app.last_frame;
    app.last_frame=now;
    if (app.shift>0) {
        app.shift*=expf(-19*dt);
        if (app.shift<.75f) app.shift=0;
        if (!app.transition) fade(app.layer,1,0);
    }
    if (app.transition) {
        float t=fminf(1,(now-app.transition)/.24f);
        t=t*t*(3-2*t);
        int d=app.direction ? 30*app.direction : 9;
        fade(1-app.layer,fmaxf(0,1-t*1.7f),(int)(-d*t));
        fade(app.layer,fmaxf(0,(t-.32f)/.68f),(int)(d*(1-t)));
        if (t>=1) app.transition=0;
    }
    float target=0, progress=0;
    if (view.phase==TALK) {
        pthread_mutex_lock(&audio_lock);
        if (app.measured!=app.voice.produced) {
            app.measured=app.voice.produced;
            app.live_audio=now+.075;
        }
        if (now<app.live_audio) target=fmaxf(app.voice.crest,app.voice.level);
        app.voice.crest=0;
        pthread_mutex_unlock(&audio_lock);
        progress=fminf(1,(now-app.start)/VOICE_SECONDS);
    }
    if (view.phase==DECIDE && view.choice && !app.moved && app.button==TOUCH)
        progress=fminf(1,(now-app.down)/HOLD_CHOICE);
    bool draw=app.moving || app.redraw;
    app.moving=figure_step(&app.motion,view_figure(&view),dt,target);
    if (!draw && view.phase!=LIST) return app.transition!=0 || app.shift>0;
    uint32_t *p=evas_object_image_data_get(app.canvas,EINA_TRUE);
    if (!p) { app.redraw=true; return true; }
    int stride=evas_object_image_stride_get(app.canvas)/4;
    Rect old=app.old;
    bool all=app.redraw || progress<app.progress;
    Rect clear=all ? (Rect){0,0,SIDE,SIDE} : old;
    for (int y=clear.y;y<clear.y+clear.h;y++)
        for (int x=clear.x;x<clear.x+clear.w;x++) p[y*stride+x]=BLACK;
    app.old=figure_draw(p,stride,&app.motion);
    bool moving=view_marks(p,stride,&view,app.motion.time,all ? 0 : app.progress,progress,all || (old.w>0 && view.phase==LIST));
    evas_object_image_data_set(app.canvas,p);
    if (all) dirty(clear);
    else {
        dirty(old);
        dirty(app.old);
        if (progress>app.progress) {
            if (view.phase==TALK) {
                float a=6.2831853f*progress;
                int pad=6+(int)(1100*(progress-app.progress));
                int x=(int)(180+175*sinf(a)), y=(int)(180-175*cosf(a));
                dirty((Rect){x-pad,y-pad,2*pad,2*pad});
            } else dirty((Rect){view.choice==0x11 ? 201 : 53,154,106,106});
        }
        if (moving) {
            for (int i=0;i<view.count;i++)
                if (view.thread[i].state=='*') dirty(thread_mark(&view,i));
        }
    }
    app.redraw=false;
    app.progress=progress;
    return app.moving || app.transition || app.shift>0 || moving;
}

static Eina_Bool animate(void *data) {
    double now=ecore_time_get();
    if (app.active && now+.004>=app.next_frame) {
        app.next_frame=(now-app.next_frame>.025 ? now : app.next_frame)+1.0/30;
        if (frame(now)) return ECORE_CALLBACK_RENEW;
    } else if (app.active) return ECORE_CALLBACK_RENEW;
    app.animator=NULL;
    return ECORE_CALLBACK_CANCEL;
}

static void reopen_self(void) {
    double now=ecore_time_get();
    if (now-app.last_reopen<1.0) return;
    app.last_reopen=now;
    app_control_h req=NULL;
    if (app_control_create(&req)==0 && req) {
        app_control_set_operation(req,APP_CONTROL_OPERATION_DEFAULT);
        app_control_set_app_id(req,"se.stamma.klocka");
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

/* Be mobilen öppna den valda notisen. */
static void open_on_phone(void) {
    if (!*app.open_notice) return;
    if (ecore_time_get()>app.open_until) { app.open_notice[0]=0; return; }
    if (!view.linked || link_busy()) return;
    uint8_t packet[24]={0x16};
    size_t n=strlen(app.open_notice);
    memcpy(packet+1,app.open_notice,n);
    if (link_send(packet,n+1)) {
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

static bool link_quiet(void) {
    return view.linked && app.button==FREE && !app.outstanding && !app.action_retry &&
           view.phase!=THINK && view.phase!=TALK && view.phase!=FLUSH && view.phase!=STREAM &&
           view.phase!=FETCH && view.phase!=VERIFY && view.phase!=DECIDE;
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
    /* Notisen tänder skärmen. Duet ska inte lägga sig ovanpå den då. */
    app.reopen_on_wake=false;
    if (app.wake_timer) { ecore_timer_del(app.wake_timer); app.wake_timer=NULL; }
    app_control_h open=NULL;
    notification_set_text(n,NOTIFICATION_TEXT_TYPE_TITLE,*head ? head : "Duet",NULL,NOTIFICATION_VARIABLE_TYPE_NONE);
    notification_set_text(n,NOTIFICATION_TEXT_TYPE_CONTENT,sep+1,NULL,NOTIFICATION_VARIABLE_TYPE_NONE);
    notification_set_vibration(n,NOTIFICATION_VIBRATION_TYPE_DEFAULT,NULL);
    notification_set_display_applist(n,NOTIFICATION_DISPLAY_APP_ALL|NOTIFICATION_DISPLAY_APP_ACTIVE);
    if (app_control_create(&open)==APP_CONTROL_ERROR_NONE) {
        app_control_set_app_id(open,"se.stamma.klocka");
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

/* Väck mobilen för att hämta notiser. */
static void ping_phone(void) {
    double now=awake_time();
    bool slept=app.last_seen>0 && now-app.last_seen>30;
    app.last_seen=now;
    /* Ge tal företräde direkt efter sömn. */
    if (slept && !app.ping_at && now-app.pinged>=PING_AFTER_SLEEP) app.ping_at=now+2;
    else if (!app.ping_at && now-app.pinged>=PING_EVERY) app.ping_at=now;
    if (!app.ping_at || now<app.ping_at) return;
    if (!link_quiet()) return;
    if (link_ping()) {
        app.pinged=now;
        app.ping_at=0;
    }
}

/* Klockans egna timrar står still när den sover, och alarm utan skärm får gå högst var tionde minut.
   Därför knackar mobilen på över Bluetooth. Det väcker klockan, som svarar och väcker mobilen igen. */
static void knocked(void) {
    /* Mobilen måste hinna somna först. Svarar klockan direkt räknar iOS det inte som en ny väckning. */
    device_power_request_lock(POWER_LOCK_CPU,10000);
    app.ping_at=awake_time()+8;
    app.knock_until=app.ping_at+2;
    if (app.timer) { ecore_timer_interval_set(app.timer,.05); ecore_timer_reset(app.timer); }
}

static void display_lock(bool enabled) {
    if (app.locked) device_power_release_lock(POWER_LOCK_DISPLAY);
    app.locked=enabled && device_power_request_lock(POWER_LOCK_DISPLAY,(VOICE_SECONDS+50)*1000)==0;
}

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
    if ((uintptr_t)data!=mic.active_id || view.phase!=TALK) return;
    app.start=ecore_time_get();
    app.deadline=app.start+VOICE_SECONDS;
    if (app.recordings<3) preference_set_int("samtal",++app.recordings);
    view.hint=app.recordings<3;
    buzz(1);
}

static void mic_failed(void *data) {
    if ((uintptr_t)data!=mic.active_id || view.phase!=TALK) return;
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
    if (!app.active || !view.linked) return;
    ppm_check_result_e state;
    if (!ppm_check_permission(MIC,&state) && state==PRIVACY_PRIVILEGE_MANAGER_CHECK_RESULT_ALLOW)
        mic_set(MIC_WARM);
}

static void stop_mic(bool destroy) {
    pthread_mutex_lock(&audio_lock);
    app.recording=false;
    pthread_mutex_unlock(&audio_lock);
    ++mic.active_id;
    mic_set(destroy ? MIC_DESTROY : (app.active && view.linked ? MIC_WARM : MIC_DESTROY));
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

static void complete(Phase phase, const char *msg) {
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
        show(view.linked ? IDLE : WAIT,NULL);
    } else show(PROBLEM,"Ge Duet tillgång till mikrofonen i klockans inställningar.");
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
    show(PROBLEM,"Tillåt mikrofonen för Duet i klockans inställningar.");
    return false;
}

static void record(void) {
    if (!app.active || !view.linked || view.phase==TALK || !microphone_allowed()) return;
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
    if (app.outstanding || !view.linked || link_busy()) return;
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
    if (!view.linked) return;
    bool deciding=kind==0x11 || kind==0x12;
    if (deciding && (view.phase!=DECIDE || !app.tag[0] || awake_time()>=app.card_until)) {
        display_lock(false);
        show(INFO,"Öppna förslaget igen.");
        return;
    }
    if (link_busy()) {
        if (kind==0x1a) complete(IDLE,NULL);
        app.action_retry=kind;
        app.action_at=ecore_time_get()+.08;
        return;
    }
    uint8_t bytes[17];
    size_t n=command_packet(bytes,kind,app.tag,view.thread[app.selected].id);
    if (!n || !link_send(bytes,n)) {
        complete(PROBLEM,"Kunde inte nå mobilen. Försök igen.");
        return;
    }
    tap_click();
    /* Telefonen går tillbaka till Allt, så klockan får inte visa den gamla tråden. */
    if (kind==0x13) memset(&view.current,0,sizeof(view.current));
    if (kind==0x19 || kind==0x1a) {
        if (kind==0x19) view.current=view.thread[app.selected];
        complete(IDLE,NULL);
        return;
    }
    view.action=kind;
    app.deadline=ecore_time_get()+15;
    show(FETCH,NULL);
    display_lock(true);
}

static void from_phone(LinkEvent event, const char *msg) {
    if (!view.linked || !msg || (view.phase!=FETCH && view.phase!=VERIFY)) return;
    if (view.action==0x18 && event==THREAD_LIST) {
        view.count=read_threads(view.thread,msg);
        display_lock(false);
        if (!view.count) show(INFO,"Inga trådar kunde visas.");
        else show(LIST,NULL);
    } else if (event==ACCESS_CODE && strlen(msg)==6 && strspn(msg,"0123456789")==6) {
        memcpy(view.code,msg,7);
        show(VERIFY,NULL);
        app.deadline=ecore_time_get()+90;
        display_lock(true);
        buzz(3);
    } else if (event==PROPOSAL && view.action!=0x18 && proposal_valid(msg)) {
        memcpy(app.tag,msg,16);
        app.tag[16]=0;
        /* Marginal för överföringen inom mobilens två minuter, även efter sömn. */
        app.card_until=awake_time()+115;
        show(CARD,msg+16);
        display_lock(true);
        buzz(3);
    } else if (event!=THREAD_LIST) {
        display_lock(false);
        show(event==PHONE_ONLY ? MORE : INFO,event==PROPOSAL ? "Läs förslaget i mobilen." : msg);
        buzz(2);
    }
}

static bool answering(void) {
    return view.phase==FLUSH || view.phase==THINK || view.phase==STREAM;
}

static void network(LinkEvent event, const char *msg) {
    switch (event) {
    case KNOCK:
        /* K med fyra siffror är en sen parkopplingskod, ingen knackning. */
        if (msg && !strcmp(msg,"1")) knocked();
        break;
    case THREAD_LIST:
    case ACCESS_CODE:
    case NOTICE:
    case PROPOSAL:
    case PHONE_ONLY:
        from_phone(event,msg);
        break;
    case SCANNING_PHONE:
        view.linked=false;
        display_lock(true);
        show(SCAN,NULL);
        break;
    case COMPARE_CODE:
    case TAP_CODE:
        display_lock(true);
        snprintf(view.code,sizeof view.code,"%s",msg);
        show(event==COMPARE_CODE ? CODE : CONFIRM,NULL);
        break;
    case REVERSE_ERROR:
        view.linked=false;
        complete(PROBLEM,msg);
        break;
    case SEARCHING:
    case PAIR_PHONE:
    case LINK_FAILED:
        if (event==SEARCHING && !view.linked && (view.phase==WAIT || view.phase==INFO)) break;
        view.linked=false;
        if (event==PAIR_PHONE) complete(PROBLEM,"Parkoppla klockan med din iPhone via Bluetooth.");
        else if (event==LINK_FAILED) complete(PROBLEM,"Kontrollera Bluetooth på klockan och telefonen.");
        else if (view.phase!=RESULT && view.phase!=INFO) complete(WAIT,NULL);
        else captions(0,false);
        break;
    case READY:
        display_lock(false);
        view.linked=true;
        mic_warm();
        /* Mobilen hämtar notiser själv när klockan ansluter. Nästa väckning kommer om en minut. */
        app.pinged=awake_time();
        app.ping_at=0;
        if (*app.open_notice) {
            open_on_phone();
            show(INFO,"Öppnas i mobilen.");
        } else if (view.phase!=RESULT && view.phase!=INFO) show(IDLE,NULL);
        else captions(0,false);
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
            app.working=false;
            show(THINK,NULL);
        } else pump();
        break;
    case HEARD:
    case WORKING:
    case PARTIAL:
        if (!answering() || !msg) break;
        if (view.phase==FLUSH) {
            app.outstanding=0;
            voice_reset(&app.voice);
            app.working=false;
        }
        app.deadline=ecore_time_get()+60;
        if (event==PARTIAL && *msg) {
            show(STREAM,msg);
        } else if (view.phase!=STREAM && (event==WORKING || !app.working)) {
            app.working=event==WORKING;
            show(THINK,msg);
        }
        break;
    case PHONE_NOTICE:
        post_notice(msg);
        break;
    case ANSWER:
        if (answering()) {
            if (*msg || view.phase==STREAM) complete(RESULT,*msg ? msg : NULL);
            else complete(PROBLEM,"Telefonen skickade ett tomt svar.");
            buzz(2);
        }
        break;
    case PHONE_ERROR:
        if (answering() || view.phase==TALK || view.phase==FETCH || view.phase==VERIFY) {
            complete(PROBLEM,*msg ? msg : "Ett fel uppstod i mobilen.");
            buzz(3);
        }
        break;
    default: break;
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
        if (app.allow_hold && view.phase==app.pressed_phase) {
            if (view.phase==STREAM) action(0x1a);
            if (!app.action_retry && (view.phase==IDLE || view.phase==RESULT || view.phase==PROBLEM)) record();
        }
    }
    if (view.phase==IDLE && view.hint && now>=app.hint_at) {
        view.hint=false;
        captions(0,true);
    }
    if ((view.phase==FETCH || view.phase==VERIFY) && now>=app.deadline) {
        display_lock(false);
        show(INFO,"Öppna Duet i mobilen och försök igen.");
    }
    if ((view.phase==CARD || view.phase==DECIDE) && awake_time()>=app.card_until) {
        display_lock(false);
        show(INFO,"Tiden gick ut. Hämta förslaget igen.");
    }
    if (view.phase==TALK && now>=app.deadline) release();
    if (answering() && now>=app.deadline)
        complete(PROBLEM,"Inget svar från telefonen. Försök igen.");
    if (view.phase==TALK || view.phase==FLUSH) pump();
    if (app.report_count) send_reports();
    bool bg_busy=answering() || reverse_busy() || (app.report_count>0 && view.linked);
    double to_ping=app.ping_at-awake_time();
    double knock=to_ping>.1 ? to_ping : .1;
    if (knock>1) knock=1;
    double delay=(view.phase==TALK || view.phase==FLUSH || app.button!=FREE) ? .012 :
                 !app.active ? (app.ping_at>0 && awake_time()<app.knock_until ? knock : bg_busy ? 1.0 : 5.0) :
                 app.action_retry || !view.linked ? .05 : .25;
    ecore_timer_interval_set(app.timer,delay);
    return ECORE_CALLBACK_RENEW;
}

static void down(Button button, int x, int y) {
    if (!app.active || app.button!=FREE || app.asked || app.action_retry) return;
    app.allow_hold=view.linked && (view.phase==IDLE || view.phase==RESULT ||
                                   view.phase==STREAM || view.phase==PROBLEM);
    app.button=button;
    app.pressed_phase=view.phase;
    app.down=ecore_time_get();
    if (view.phase==DECIDE && button==TOUCH && !app.transition) {
        view.choice=choice_at(x,y);
        if (view.choice) tap_click();
        redraw();
    }
    app.x=x; app.y=y;
    app.moved=app.pressed=false;
    if (app.allow_hold && app.timer) {
        ecore_timer_interval_set(app.timer,.012);
        ecore_timer_reset(app.timer);
    }
}

static void leave_choice(void) {
    app.action_retry=0;
    view.choice=0;
    view.phase=CARD;
    app.redraw=true;
    captions(0,true);
}

static void home(void) {
    display_lock(false);
    show(view.linked ? IDLE : WAIT,NULL);
}

static void up(Button button, int x, int y) {
    if (app.button!=button) return;
    app.button=FREE;
    if (view.phase==TALK) { release(); return; }
    if (app.pressed_phase!=view.phase) return;
    int dx=x-app.x,dy=y-app.y;
    bool vertical=abs(dy)>abs(dx), back=button==BACK;
    bool tap=!back && !app.moved && abs(dx)<=18 && abs(dy)<=18;
    bool last=view.page+1>=view_pages(&view);
    if (view.phase==THINK || view.phase==FLUSH || (view.phase==STREAM && back)) {
        if (back || (tap && view.phase==THINK)) action(0x1a);
        return;
    }
    if (view.phase==LIST) {
        if (back || (vertical && dy>55)) home();
        else if (tap) {
            int i=thread_at(&view,x,y);
            if (i>=0 && thread_at(&view,app.x,app.y)==i) {
                app.selected=i;
                action(0x19);
            }
        }
        return;
    }
    if (viewing()) {
        if (back || (vertical && dy>55)) {
            if (view.phase==DECIDE) leave_choice();
            else home();
            return;
        }
        if (view.phase==DECIDE) {
            int pick=view.choice;
            view.choice=0;
            app.redraw=true;
            redraw();
            if (choice_ready(pick,x,y,!tap,ecore_time_get()-app.down,awake_time(),app.card_until))
                action((uint8_t)pick);
            else if (tap && y>265) leave_choice();
            return;
        }
        if (view.phase==FETCH || view.phase==VERIFY || (view.phase==CARD && app.transition)) return;
        if (dx<-48 && !vertical && (view.phase==CARD || view.phase==MORE)) {
            action(0x14);
            return;
        }
        if (view.phase==CARD && last && tap && y>=280) {
            view.phase=DECIDE;
            app.redraw=true;
            tap_click();
            captions(0,true);
            return;
        }
        if (view.phase==MORE && last && tap && y>=270) { action(0x14); return; }
    } else {
        if (back) {
            if (view.phase==RESULT || view.phase==PROBLEM) home();
            else elm_win_lower(app.win);
            return;
        }
        if (view.phase==CONFIRM && tap) { tap_click(); reverse_accept(); return; }
        if ((view.phase==WAIT && tap && y>=224) || (view.phase==PROBLEM && tap && !view.linked)) {
            if (app.opened) link_find_phone();
            else open_link();
            return;
        }
        if (view.linked && (view.phase==IDLE || view.phase==RESULT || view.phase==PROBLEM)) {
            if (vertical && dy>60) { action(0x13); return; }
            if (vertical && dy<-60) { action(0x18); return; }
            if (view.phase==IDLE && !vertical && dx<-48) { action(0x10); return; }
        }
        if (view.phase!=RESULT && view.phase!=STREAM && view.phase!=PROBLEM) return;
    }
    int direction=vertical ? dy : dx;
    if (!tap && abs(direction)<25) return;
    int old=view.page;
    if ((tap && x<120 && view_pages(&view)>1) || direction>24) {
        if (view.page>0) --view.page;
    } else if (!last) ++view.page;
    else if (tap && (view.phase==INFO || view.phase==PROBLEM || view.phase==RESULT)) {
        home();
        return;
    }
    if (old!=view.page) {
        tap_click();
        app.shift=0;
        captions(view.page-old,true);
    }
}

static void touch_down(void *data, Evas *e, Evas_Object *o, void *event) {
    Evas_Event_Mouse_Down *ev=event;
    down(TOUCH,ev->canvas.x,ev->canvas.y);
}
static void touch_move(void *data, Evas *e, Evas_Object *o, void *event) {
    Evas_Event_Mouse_Move *ev=event;
    if (app.button!=TOUCH) return;
    int x=ev->cur.canvas.x,y=ev->cur.canvas.y;
    if (!app.moved && (abs(x-app.x)>18 || abs(y-app.y)>18 ||
                       (view.choice && choice_at(x,y)!=view.choice))) {
        app.moved=true;
        if (view.choice) {
            view.choice=0;
            app.redraw=true;
            redraw();
        }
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
    app.win=elm_win_util_standard_add("stammaklocka","Duet");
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
    app.measure=evas_object_text_add(screen);
    for (int j=0;j<2;j++) for (int i=0;i<LABELS;i++) {
        app.label[j][i]=evas_object_text_add(screen);
        evas_object_pass_events_set(app.label[j][i],EINA_TRUE);
    }
    evas_object_resize(app.win,SIDE,SIDE);
    evas_object_show(app.win);
    feedback_initialize();
    device_haptic_open(0,&app.haptic);
    int derr=device_add_callback(DEVICE_CALLBACK_DISPLAY_STATE,display_state_cb,NULL);
    app.wake_watch=(derr==0);
    LOG("wake guard %d",derr);
    preference_get_int("samtal",&app.recordings);
    view.current=(Thread){'0','.',"Allt"};
    app.motion.pose=view_figure(&view);
    app.redraw=true;
    ecore_animator_frametime_set(1.0/30.0);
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
    if (app.opened) link_foreground(off);
    buzz(0);
    if (app.animator) { ecore_animator_del(app.animator); app.animator=NULL; }
    if (view.phase==DECIDE) leave_choice();
    if (app.back_grabbed) eext_win_keygrab_unset(app.win,"XF86Back");
    app.back_grabbed=false;
    app.button=FREE;
    if (view.phase==TALK) release();
    stop_mic(true);
    display_lock(false);
}

static void resume_app(void *data) {
    app.active=true;
    app.reopen_on_wake=false;
    if (app.wake_timer) { ecore_timer_del(app.wake_timer); app.wake_timer=NULL; }
    if (app.opened) link_foreground(true);
    app.redraw=true;
    redraw();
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
