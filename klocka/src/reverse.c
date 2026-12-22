#include "reverse.h"
#include "voice.h"
#include <bluetooth.h>
#include <dlog.h>
#include <Ecore.h>
#include <app_preference.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#define PHONE "8f743f55-8695-4698-b618-ba8d8e96f153"
#define LOG(...) dlog_print(DLOG_WARN, "ButlerCharm", __VA_ARGS__)

/* Reservvägen aktiveras av användaren på båda skärmarna.
   Inga mikrofondata före bekräftelse på båda enheterna. */
static struct {
    LinkCallback event;
    bool scanning, listening, sent_code, approved, ready, writing, quiet, soft;
    unsigned tries;
    char address[32], digits[5];
    double expires, check;
    bt_gatt_client_h client;
    bt_gatt_h audio, reply;
    uint8_t bytes[512], kind;
    size_t used;
} r;
static uintptr_t transaction;

bool reverse_active(void) { return r.event!=NULL; }
/* En tyst koppling i bakgrunden räcker med den vanliga, glesa takten. */
bool reverse_quiet(void) { return r.event!=NULL && r.quiet && !r.ready; }
bool reverse_busy(void) { return r.event!=NULL && !r.ready && !r.quiet; }

/* Telefonen som Max godkänt på klockan. Då behövs inga siffror nästa gång. */
#define KNOWN_PHONE "telefon"
static bool bonded(const char *addr) {
    bt_device_info_s *info=NULL;
    bool ok=addr && *addr && !bt_adapter_get_bonded_device_info(addr,&info) && info && info->is_bonded;
    if (info) bt_adapter_free_device_info(info);
    return ok;
}

static bool known_phone(const char *addr) {
    char *saved=NULL;
    bool same=addr && *addr && !preference_get_string(KNOWN_PHONE,&saved) && saved && !strcasecmp(saved,addr);
    free(saved);
    return same;
}

void reverse_stop(void) {
    ++transaction;
    r.event=NULL;
    if (r.scanning) bt_adapter_le_stop_scan();
    if (r.listening) bt_gatt_client_unset_characteristic_value_changed_cb(r.reply);
    if (r.client) bt_gatt_client_destroy(r.client);
    memset(&r,0,sizeof r);
}

static void failure(const char *msg) {
    LinkCallback cb=r.event;
    bool quiet=r.quiet && !r.writing;
    reverse_stop();
    /* En automatisk koppling som inte gick visar inget fel: klockan väntar och försöker igen. */
    if (cb) cb(quiet ? SEARCHING : REVERSE_ERROR,quiet ? NULL : msg);
}

static bool match(bt_adapter_le_device_scan_result_info_s *info, bt_adapter_le_packet_type_e packet) {
    char **uuids=NULL;
    int count=0;
    bool found=false;
    if (!bt_adapter_le_get_scan_result_service_uuids(info,packet,&uuids,&count)) {
        for (int i=0;i<count;++i) {
            if (uuids[i] && !strcasecmp(uuids[i],PHONE)) found=true;
            free(uuids[i]);
        }
        free(uuids);
    }
    return found;
}

static void scan(int result, bt_adapter_le_device_scan_result_info_s *info, void *data) {
    if (result || !r.event || !r.scanning || !info || !info->remote_address ||
        strlen(info->remote_address)>=sizeof r.address) return;
    if (!match(info,BT_ADAPTER_LE_PACKET_ADVERTISING) && !match(info,BT_ADAPTER_LE_PACKET_SCAN_RESPONSE)) return;
    r.scanning=false;
    strcpy(r.address,info->remote_address);
    bt_adapter_le_stop_scan();
    int rc=bt_gatt_connect(r.address,false);
    LOG("phone found connect %d",rc);
    r.expires=ecore_time_get()+20;
    r.check=ecore_time_get()+.7;
}

void reverse_begin(LinkCallback cb) {
    r.event=cb;
    r.expires=ecore_time_get()+22;
    r.scanning=true;
    int rc=bt_adapter_le_start_scan(scan,NULL);
    LOG("scan %d",rc);
    if (rc) {
        r.scanning=false;
        failure("Sökningen startade inte. Öppna Bluetooth och försök igen.");
    } else cb(SCANNING_PHONE,NULL);
}

void reverse_connection(int result, bool connected, const char *addr) {
    if (!r.event || !addr || !r.address[0] || strcasecmp(r.address,addr)) return;
    if (!result && !connected) failure("Kontakten bröts. Välj Anslut från klockan igen.");
    else if (!result) r.check=ecore_time_get()+.25;
}

/* En telefon som redan är ansluten till klockan behöver inte synas i
   sökningen. Använd befintlig anslutning bara om Butlerns tjänst finns. */
bool reverse_scanning(void) { return r.scanning; }

void reverse_try_connected(const char *addr) {
    if (!r.scanning || !addr || strlen(addr)>=sizeof r.address) return;
    bt_gatt_client_h client=NULL;
    if (bt_gatt_client_create(addr,&client) || !client) return;
    bt_gatt_h service=NULL;
    if (bt_gatt_client_get_service(client,PHONE,&service) || !service) {
        bt_gatt_client_destroy(client);
        return;
    }
    strcpy(r.address,addr);
    r.client=client;
    r.scanning=false;
    bt_adapter_le_stop_scan();
    r.expires=ecore_time_get()+20;
    r.check=ecore_time_get();
}

void reverse_attach(LinkCallback cb, const char *addr) {
    if (r.event || !cb || !addr || !*addr || strlen(addr)>=sizeof r.address) return;
    r.event=cb;
    r.quiet=true;
    strcpy(r.address,addr);
    r.expires=ecore_time_get()+12;
    r.check=ecore_time_get();
    LOG("attach");
}

static void received(bt_gatt_h characteristic, char *value, int len, void *data) {
    if (!r.event || !value || len<1 || len>512 || characteristic!=r.reply) return;
    uint8_t kind=value[0];
    if ((kind=='P' || kind=='K') && len==5 && !r.ready) {
        for (int i=1;i<5;++i) if (value[i]<'0' || value[i]>'9') return;
        /* K: telefonen känner igen klockan. Känner klockan också igen telefonen är de redan godkända. */
        if (kind=='K' && r.quiet && bonded(r.address) && known_phone(r.address)) {
            r.approved=true;
            LOG("known phone");
            reverse_accept();
            return;
        }
        if (r.sent_code && !memcmp(r.digits,value+1,4)) return;
        memcpy(r.digits,value+1,4);
        r.sent_code=true;
        r.approved=false;
        r.expires=ecore_time_get()+45;
        LOG("compare");
        r.event(COMPARE_CODE,r.digits);
        return;
    }
    if (kind=='R' && len==1 && r.sent_code && !r.ready) {
        r.approved=true;
        LOG("phone approved");
        r.event(TAP_CODE,r.digits);
        return;
    }
    if (!r.ready) return;
    bool more=(kind>='a' && kind<='z');
    if (more) kind-=32;
    if (!watch_message(kind)) return;
    if (r.kind!=kind) r.used=0;
    r.kind=kind;
    if ((size_t)(len-1)>sizeof r.bytes-r.used) { r.used=0; return; }
    memcpy(r.bytes+r.used,value+1,len-1);
    r.used+=len-1;
    if (!more) {
        char msg[513];
        text_clean(msg,sizeof msg,r.bytes,r.used);
        r.used=0;
        LOG("reply %c",kind);
        r.event(watch_event(kind),msg);
    }
}

void reverse_accept(void) {
    if (!r.event || !r.approved || r.ready) return;
    r.ready=true;
    r.expires=0;
    if (bonded(r.address) && !known_phone(r.address) && preference_set_string(KNOWN_PHONE,r.address))
        LOG("remember failed");
    LOG("incoming ready");
    r.event(READY,NULL);
}

static void resolve(void) {
    int rc;
    if (!r.client) {
        rc=bt_gatt_client_create(r.address,&r.client);
        LOG("client %d",rc);
        if (rc || !r.client) return;
    }
    bt_gatt_h service=NULL;
    rc=bt_gatt_client_get_service(r.client,PHONE,&service);
    if (rc || !service) {
        LOG("service %d",rc);
        /* Den gamla klienten kan ha läst telefonens tjänster innan Butlern hann starta dem:
           skapa en ny var fjärde gång, så att en pågående sökning hinner bli klar. */
        if (r.quiet && ++r.tries%4==0) { bt_gatt_client_destroy(r.client); r.client=NULL; }
        return;
    }
    if (bt_gatt_service_get_characteristic(service,SPEECH,&r.audio) ||
        bt_gatt_service_get_characteristic(service,REPLY,&r.reply)) return;
    rc=bt_gatt_characteristic_set_write_type(r.audio,BT_GATT_WRITE_TYPE_WRITE_NO_RESPONSE);
    if (rc) { LOG("write mode %d",rc); return; }
    rc=bt_gatt_client_set_characteristic_value_changed_cb(r.reply,received,NULL);
    LOG("listen %d",rc);
    if (!rc) {
        r.listening=true;
        /* Ge telefonen tid att skicka godkännandet när tjänsten hittas sent. */
        if (!r.sent_code && r.expires) r.expires=ecore_time_get()+10;
        if (reverse_mtu()<185) bt_gatt_client_request_att_mtu_change(r.client,185);
    }
}

void reverse_tick(double now) {
    if (!r.event) return;
    if (r.expires && now>r.expires && r.writing && r.soft) {
        /* En väckning eller ett kvitto som inte kom fram stänger inte länken. */
        LOG("soft timeout");
        r.writing=false;
        r.soft=false;
        r.expires=0;
    } else if (r.expires && now>r.expires) {
        failure(r.writing ? "Ljudet kom inte fram." : r.sent_code ? "Tiden gick ut. Sök igen." :
                "Välj Anslut från klockan i Butlern på telefonen. Tryck sedan här.");
    } else if (!r.scanning && !r.listening && now>=r.check) {
        r.check=now+1;
        resolve();
    }
}

static void written(int result, bt_gatt_h handle, void *data) {
    if ((uintptr_t)data!=transaction || !r.writing || !r.event) return;
    r.writing=false;
    r.expires=0;
    bool soft=r.soft;
    r.soft=false;
    if (result && soft) {
        /* En väckning som inte kom fram: nästa försök kommer om en stund. */
        LOG("soft %d",result);
        return;
    }
    if (result) {
        LOG("write %d",result);
        r.quiet=false;
        failure("Kunde inte skicka ljudet. Prova att ansluta igen.");
    } else r.event(SENT,NULL);
}

bool reverse_writing(void) { return r.writing; }

static bool write_packet(const uint8_t *packet, size_t length, bool soft) {
    if (!r.ready || r.writing || !length || length>VOICE_PACKET) return false;
    r.soft=soft;
    int rc=bt_gatt_set_value(r.audio,(const char*)packet,(int)length);
    if (!rc) {
        r.writing=true;
        r.expires=ecore_time_get()+4;
        rc=bt_gatt_client_write_value(r.audio,written,(void*)++transaction);
    }
    if (rc) {
        LOG("send %d",rc);
        r.writing=false;
        r.expires=0;
        r.soft=false;
    }
    return !rc;
}

bool reverse_soft(const uint8_t *packet, size_t length) { return write_packet(packet,length,true); }

bool reverse_send(const uint8_t *packet, size_t length) { return write_packet(packet,length,false);
}

unsigned reverse_mtu(void) {
    unsigned mtu=23;
    if (r.client) bt_gatt_client_get_att_mtu(r.client,&mtu);
    return mtu;
}
