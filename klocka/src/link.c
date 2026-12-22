#include "link.h"
#include "reverse.h"
#include "voice.h"
#include <bluetooth.h>
#include <dlog.h>
#include <Ecore.h>
#include <pthread.h>
#include <string.h>
#include <strings.h>

#define LOG(...) dlog_print(DLOG_WARN, "StammaKlocka", __VA_ARGS__)

static struct {
    LinkCallback event;
    Inbox inbox;
    bool foreground;
    double server_at;
    bt_gatt_server_h server;
    bt_gatt_h service, speech, reply;
    bt_advertiser_h adv;
    char peer[32];
    unsigned mtu;
    bool initialized, gatt, advertising, starting, subscribed, pending, probing;
    /* Paketet som väntar är en väckning eller ett kvitto. Går det fel ska länken inte rivas. */
    bool soft;
    double deadline, probe_at, advertise_at, connected_at, attach_at, attach_gap;
} b;
static uintptr_t generation;

/* Sändningskön ligger skild från b så att memset i link_close aldrig nollar mutex. */
static struct {
    pthread_t thread;
    pthread_mutex_t lock;
    pthread_cond_t cond, done;
    bool running, quit, has_job, in_flight;
    bt_gatt_h speech;
    uint8_t packet[VOICE_PACKET];
    size_t length;
    char peer[32];
    uintptr_t session;
} tx = {
    .lock = PTHREAD_MUTEX_INITIALIZER,
    .cond = PTHREAD_COND_INITIALIZER,
    .done = PTHREAD_COND_INITIALIZER,
};

static void reset_peer(LinkEvent event);
static void stop_server(void);
static bool start_server(void);
static void delivered(int result, const char *addr, bt_gatt_server_h server,
                      bt_gatt_h characteristic, bool completed, void *data);

static void tx_failed(void *data) {
    if (!b.event || !b.pending || (uintptr_t)data != generation) return;
    LOG("notify failed");
    b.pending = false;
    if (b.soft) { b.soft = false; return; }
    reset_peer(LINK_FAILED);
}

static void *tx_worker(void *arg) {
    (void)arg;
    for (;;) {
        pthread_mutex_lock(&tx.lock);
        while (!tx.has_job && !tx.quit) pthread_cond_wait(&tx.cond, &tx.lock);
        if (tx.quit) {
            pthread_mutex_unlock(&tx.lock);
            break;
        }
        uint8_t packet[VOICE_PACKET];
        size_t length = tx.length;
        memcpy(packet, tx.packet, length);
        char peer[32];
        memcpy(peer, tx.peer, sizeof peer);
        bt_gatt_h speech = tx.speech;
        uintptr_t sess = tx.session;
        tx.has_job = false;
        tx.in_flight = true;
        pthread_mutex_unlock(&tx.lock);

        int result = bt_gatt_set_value(speech, (const char*)packet, (int)length);
        if (!result)
            result = bt_gatt_server_notify_characteristic_changed_value(
                speech, delivered, peer, (void*)sess);

        pthread_mutex_lock(&tx.lock);
        tx.in_flight = false;
        pthread_cond_broadcast(&tx.done);
        bool quit = tx.quit;
        pthread_mutex_unlock(&tx.lock);

        if (result && !quit) {
            LOG("notify %d", result);
            ecore_main_loop_thread_safe_call_async(tx_failed, (void*)sess);
        }
    }
    return NULL;
}

static bool tx_start(void) {
    if (tx.running) return true;
    tx.quit = tx.has_job = tx.in_flight = false;
    if (pthread_create(&tx.thread, NULL, tx_worker, NULL) != 0) return false;
    tx.running = true;
    return true;
}

static void tx_clear(void) {
    pthread_mutex_lock(&tx.lock);
    tx.has_job = false;
    pthread_mutex_unlock(&tx.lock);
}

static void tx_drain(void) {
    if (!tx.running) return;
    pthread_mutex_lock(&tx.lock);
    tx.has_job = false;
    while (tx.in_flight) pthread_cond_wait(&tx.done, &tx.lock);
    pthread_mutex_unlock(&tx.lock);
}

static void tx_stop(void) {
    if (!tx.running) return;
    pthread_mutex_lock(&tx.lock);
    tx.quit = true;
    tx.has_job = false;
    pthread_cond_signal(&tx.cond);
    pthread_mutex_unlock(&tx.lock);
    pthread_join(tx.thread, NULL);
    tx.running = tx.quit = tx.has_job = tx.in_flight = false;
}

static void reset_peer(LinkEvent event) {
    ++generation;
    tx_clear();
    memset(&b.inbox,0,sizeof b.inbox);
    b.pending = b.probing = b.subscribed = false;
    b.peer[0] = 0;
    b.mtu = 0;
    b.probe_at = 0;
    b.advertise_at = ecore_time_get() + 0.6;
    if (b.event) b.event(event, NULL);
}

/* Händelser från en automatisk koppling: när den är klar behövs ingen annonsering och nästa
   försök efter ett avbrott ska gå fort. */
static void attached(LinkEvent event, const char *msg) {
    if (event==READY) {
        b.attach_gap=3;
        if (b.advertising) bt_adapter_le_stop_advertising(b.adv);
    }
    if (event==SEARCHING) b.advertise_at=ecore_time_get()+0.6;
    if (b.event) b.event(event,msg);
}

static void connection(int result, bool connected, const char *addr, void *data) {
    LOG("connection %d result %d",connected,result);
    if (!result && connected) {
        b.attach_gap=3;
        b.attach_at=ecore_time_get()+20;
    }
    if (reverse_active()) { reverse_connection(result,connected,addr); return; }
    if (!result && !connected && addr && b.peer[0] && !strcasecmp(b.peer,addr)) {
        LOG("disconnected");
        reset_peer(SEARCHING);
    }
}

static void subscription(bool enabled, bt_gatt_server_h server, bt_gatt_h characteristic, void *data) {
    if (!b.event || server!=b.server) return;
    if (enabled && reverse_quiet()) reverse_stop();
    if (reverse_active()) return;
    LOG("subscription %d", enabled);
    reset_peer(SEARCHING);
    b.subscribed = enabled;
    if (enabled) b.probe_at = ecore_time_get() + 0.25;
}

static void advertising(int result, bt_advertiser_h advertiser, bt_adapter_le_advertising_state_e state, void *data) {
    if (!b.event || advertiser != b.adv) return;
    b.starting = false;
    b.advertising = !result && state == BT_ADAPTER_LE_ADVERTISING_STARTED;
    LOG("advertising %d result %d", b.advertising, result);
    b.advertise_at = ecore_time_get()+2;
    if (reverse_active() || !b.foreground) {
        if (b.advertising) bt_adapter_le_stop_advertising(b.adv);
        return;
    }
    if (result && !b.subscribed) b.event(LINK_FAILED,NULL);
    if (b.advertising && !b.subscribed) b.event(SEARCHING,NULL);
}

static bool paired(const char *addr) {
    bt_device_info_s *info = NULL;
    int result = bt_adapter_get_bonded_device_info(addr,&info);
    bool ok = !result && info && info->is_bonded;
    if (info) bt_adapter_free_device_info(info);
    return ok;
}

/* På Watch Active saknar kvittensen för en allmän provsignal ibland adress.
   Acceptera då bara en enda parkopplad enhet med aktiv GATT-kanal och gör
   ett nytt, adresserat prov innan mikrofonen får användas. */
typedef struct { char addr[32]; unsigned count; } Candidate;

static bool connected_bond(bt_device_info_s *device, void *ctx) {
    Candidate *c=ctx;
    unsigned mtu=0;
    if (!device || !device->is_bonded || !device->remote_address ||
        !*device->remote_address || strlen(device->remote_address)>=sizeof c->addr) return true;
    if (b.gatt) {
        if (bt_gatt_server_get_device_mtu(device->remote_address,&mtu) || mtu<23) return true;
    } else if (!device->is_connected) return true;
    strcpy(c->addr,device->remote_address);
    ++c->count;
    return c->count<2;
}

static bool one_phone(void) {
    Candidate c={0};
    int rc=bt_adapter_foreach_bonded_device(connected_bond,&c);
    LOG("connected bonds %u result %d",c.count,rc);
    if (rc || c.count!=1) return false;
    strcpy(b.peer,c.addr);
    return true;
}

static void delivered(int result, const char *addr, bt_gatt_server_h server,
                      bt_gatt_h characteristic, bool completed, void *data) {
    if (!b.event || !b.pending || (uintptr_t)data != generation) return;
    b.pending=false;
    bool soft=b.soft;
    b.soft=false;
    bool addressed=b.peer[0]!=0;
    bool named=addr && *addr;
    if (result || !completed || (named && (strlen(addr)>=sizeof b.peer ||
                                (addressed && strcasecmp(addr,b.peer))))) {
        LOG("delivery %d single %d",result,completed);
        if (!soft) reset_peer(LINK_FAILED);
        return;
    }
    if (!b.probing) {
        if (addressed) b.event(SENT,NULL);
        else reset_peer(LINK_FAILED);
        return;
    }
    b.probing=false;
    if (!addressed) {
        if (named && paired(addr)) strcpy(b.peer,addr);
        else if (named || !one_phone()) {
            LOG("pairing required");
            b.event(PAIR_PHONE,NULL);
            b.probe_at=ecore_time_get()+3;
            return;
        }
        b.probe_at=ecore_time_get()+.08;
        return;
    }
    b.mtu=23;
    bt_gatt_server_get_device_mtu(b.peer,&b.mtu);
    if (b.advertising) bt_adapter_le_stop_advertising(b.adv);
    LOG("ready mtu %u",b.mtu);
    b.event(READY,NULL);
}

static bool transmit(const uint8_t *packet, size_t length, bool probe) {
    if (b.pending || !b.subscribed || (!probe && !b.peer[0])) return false;
    b.soft = false;
    if (!probe) {
        if (!tx.running) return false;
        pthread_mutex_lock(&tx.lock);
        if (tx.has_job) {
            pthread_mutex_unlock(&tx.lock);
            return false;
        }
        memcpy(tx.packet, packet, length);
        tx.length = length;
        memcpy(tx.peer, b.peer, sizeof tx.peer);
        tx.speech = b.speech;
        tx.session = generation;
        tx.has_job = true;
        pthread_cond_signal(&tx.cond);
        pthread_mutex_unlock(&tx.lock);
        b.probing = false;
        b.pending = true;
        b.deadline = ecore_time_get()+3;
        return true;
    }
    int result = bt_gatt_set_value(b.speech,(const char*)packet,(int)length);
    if (!result) {
        b.probing = true;
        b.pending = true;
        b.deadline = ecore_time_get()+3;
        result = bt_gatt_server_notify_characteristic_changed_value(b.speech,delivered,
                        b.peer[0] ? b.peer : NULL,(void*)generation);
    }
    if (result) {
        LOG("notify %d",result);
        b.pending = false;
    }
    return result == 0;
}

bool link_send(const uint8_t *packet, size_t length) {
    if (reverse_active()) return reverse_send(packet,length);
    if (!length || length>VOICE_PACKET || !transmit(packet,length,false)) return false;
    begin_request(&b.inbox,packet[0]);
    return true;
}

bool link_busy(void) {
    if (reverse_active()) return reverse_writing();
    return b.pending;
}

bool link_soft(const uint8_t *packet, size_t length) {
    if (link_busy() || !length || length>VOICE_PACKET) return false;
    if (reverse_active()) return reverse_soft(packet,length);
    if (!transmit(packet,length,false)) return false;
    b.soft = true;
    return true;
}

bool link_ping(void) {
    static const uint8_t ping=0x15;
    return link_soft(&ping,1);
}

unsigned link_mtu(void) {
    if (reverse_active()) return reverse_mtu();
    if (b.mtu < 23 && *b.peer) bt_gatt_server_get_device_mtu(b.peer,&b.mtu);
    return b.mtu;
}

void link_find_phone(void) {
    if (!b.event || b.peer[0]) return;
    if (reverse_active()) reverse_stop();
    reset_peer(SEARCHING);
    tx_drain();
    if (b.advertising) bt_adapter_le_stop_advertising(b.adv);
    b.connected_at=ecore_time_get()+4;
    reverse_begin(b.event);
}

void link_foreground(bool enabled) {
    b.foreground=enabled;
    if (enabled) {
        b.server_at=b.advertise_at=b.attach_at=0;
    } else if (b.advertising || b.starting) {
        bt_adapter_le_stop_advertising(b.adv);
    }
}

void link_tick(double now) {
    if (!b.event) return;
    if (!b.foreground && !b.subscribed && b.server) stop_server();
    if (reverse_active()) {
        if (reverse_scanning() && now>=b.connected_at) {
            b.connected_at=now+6;
            Candidate c={0};
            if (!bt_adapter_foreach_bonded_device(connected_bond,&c) && c.count==1)
                reverse_try_connected(c.addr);
        }
        reverse_tick(now);
        return;
    }
    if (!b.foreground && !b.subscribed) return;
    if (!b.server && now>=b.server_at) {
        b.server_at=now+12;
        if (!start_server()) b.event(LINK_FAILED,NULL);
        else b.event(SEARCHING,NULL);
    }
    /* iPhone ser inte klockans tjänst, men telefonen håller ändå länken öppen.
       Använd då Stämmas tjänst i telefonen över samma länk, med glesare försök när den saknas. */
    if (!b.subscribed && !b.pending && !b.probing && now>=b.attach_at) {
        if (b.attach_gap<3) b.attach_gap=3;
        /* Nästa försök räknas från när det här har gett upp (högst 12 s). */
        b.attach_at=now+12+b.attach_gap;
        b.attach_gap=b.attach_gap*2>30 ? 30 : b.attach_gap*2;
        Candidate c={0};
        if (!bt_adapter_foreach_bonded_device(connected_bond,&c) && c.count==1)
            reverse_attach(attached,c.addr);
    }
    if (reverse_active()) return;
    if (b.pending && now>b.deadline) {
        LOG("notify timeout");
        b.pending = false;
        if (b.soft) {
            /* Ett sent svar på det mjuka paketet får inte gälla för nästa paket. */
            b.soft = false;
            ++generation;
            tx_clear();
        } else reset_peer(LINK_FAILED);
    }
    if (b.subscribed) {
        if (b.probe_at && now>=b.probe_at && !b.pending) {
            uint8_t zero = 0;
            b.probe_at = 0;
            if (!transmit(&zero,1,true)) reset_peer(LINK_FAILED);
        }
    } else if (b.adv && b.foreground && !b.advertising && !b.starting && now>=b.advertise_at) {
        b.starting = true;
        int result = bt_adapter_le_start_advertising_new(b.adv,advertising,NULL);
        if (result) {
            LOG("advertise %d",result);
            b.starting = false;
            b.advertise_at = now+5;
            b.event(LINK_FAILED,NULL);
        }
    }
}

static bool current_phone(const char *addr) {
    if (!b.event || !b.subscribed || !b.peer[0] || reverse_active()) return false;
    if (addr && *addr) return !strcasecmp(addr,b.peer);
    /* Vissa versioner av Tizen utelämnar adressen även för ett skrivsvar. */
    Candidate c={0};
    return !bt_adapter_foreach_bonded_device(connected_bond,&c) && c.count==1 &&
           !strcasecmp(c.addr,b.peer);
}

static void receive(const char *addr, int id, bt_gatt_server_h server, bt_gatt_h handle,
                    bool response, int offset, const char *value, int length, void *data) {
    LinkEvent event;
    char message[TEXT_SIZE];
    Delivery status=INVALID;
    if (current_phone(addr) && (server==b.server || handle==b.reply) && !offset && length>0)
        status=receive_part(&b.inbox,value,(size_t)length,&event,message);
    bool valid=status!=INVALID;
    if (response) {
        int rc=bt_gatt_server_send_response(id,BT_GATT_REQUEST_TYPE_WRITE,offset,
                        valid ? BT_ERROR_NONE : BT_ERROR_INVALID_PARAMETER,
                        valid ? (char*)value : NULL,valid ? length : 0);
        if (rc) LOG("response error %d",rc);
    }
    if (!valid) { LOG("invalid reply"); return; }
    if (status==COMPLETE) b.event(event,message);
}

static void stop_server(void) {
    ++generation;
    tx_stop();
    if (b.adv) {
        if (b.advertising || b.starting) bt_adapter_le_stop_advertising(b.adv);
        bt_adapter_le_destroy_advertiser(b.adv);
    }
    if (b.server) bt_gatt_server_destroy(b.server);
    if (b.gatt) bt_gatt_server_deinitialize();
    b.adv=NULL;
    b.server=NULL;
    b.service=b.speech=b.reply=NULL;
    b.gatt=b.starting=b.advertising=false;
}

void link_close(void) {
    b.event=NULL;
    reverse_stop();
    stop_server();
    if (b.initialized) {
        bt_gatt_unset_connection_state_changed_cb();
        bt_deinitialize();
    }
    memset(&b,0,sizeof b);
}

#define CHECK(call) do { int rc = (call); if (rc) { LOG("BLE line %d result %d",__LINE__,rc); goto fail; } } while (0)
/* Om en annan app upptar servern kan telefonen fortfarande vara server. */
static bool start_server(void) {
    char zeros[2] = {0,0};
    bt_gatt_h cccd;
    CHECK(bt_gatt_server_initialize());
    b.gatt = true;
    CHECK(bt_gatt_server_create(&b.server));
    CHECK(bt_gatt_service_create(SERVICE,BT_GATT_SERVICE_TYPE_PRIMARY,&b.service));
    CHECK(bt_gatt_characteristic_create(SPEECH,BT_GATT_PERMISSION_ENCRYPT_READ,
                                       BT_GATT_PROPERTY_NOTIFY,zeros,1,&b.speech));
    CHECK(bt_gatt_descriptor_create("00002902-0000-1000-8000-00805f9b34fb",
                BT_GATT_PERMISSION_ENCRYPT_READ|BT_GATT_PERMISSION_ENCRYPT_WRITE,zeros,2,&cccd));
    CHECK(bt_gatt_characteristic_add_descriptor(b.speech,cccd));
    CHECK(bt_gatt_service_add_characteristic(b.service,b.speech));
    CHECK(bt_gatt_characteristic_create(REPLY,BT_GATT_PERMISSION_WRITE|BT_GATT_PERMISSION_ENCRYPT_WRITE,
                                       BT_GATT_PROPERTY_WRITE,zeros,1,&b.reply));
    CHECK(bt_gatt_service_add_characteristic(b.service,b.reply));
    CHECK(bt_gatt_server_set_characteristic_notification_state_change_cb(b.speech,subscription,NULL));
    CHECK(bt_gatt_server_set_write_value_requested_cb(b.reply,receive,NULL));
    CHECK(bt_gatt_server_register_service(b.server,b.service));
    CHECK(bt_gatt_server_start());
    if (!tx_start()) { LOG("BLE tx thread failed"); goto fail; }
    CHECK(bt_adapter_le_create_advertiser(&b.adv));
    CHECK(bt_adapter_le_set_advertising_connectable(b.adv,true));
    CHECK(bt_adapter_le_set_advertising_mode(b.adv,BT_ADAPTER_LE_ADVERTISING_MODE_BALANCED));
    CHECK(bt_adapter_le_add_advertising_service_uuid(b.adv,BT_ADAPTER_LE_PACKET_ADVERTISING,SERVICE));
    return true;
fail:
    stop_server();
    return false;
}

bool link_open(LinkCallback callback) {
    ++generation;
    b.event = callback;
    CHECK(bt_initialize());
    b.initialized = true;
    CHECK(bt_gatt_set_connection_state_changed_cb(connection,NULL));
    link_foreground(true);
    link_tick(ecore_time_get());
    return true;
fail:
    link_close();
    return false;
}
