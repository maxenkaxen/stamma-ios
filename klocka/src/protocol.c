#include "protocol.h"
#include "voice.h"
#include <string.h>

static const char hex[]="0123456789abcdefABCDEF";

/* En ny fråga får inte ärva ett avbrutet delsvar. Notiser är fristående. */
void begin_request(Inbox *box, uint8_t command) {
    if (command!=1 && command!=0x10 && command!=0x14 && command!=0x18 && command!=0x13) return;
    for (int i=0;i<MESSAGE_COUNT;i++) {
        if (i==PHONE_NOTICE) continue;
        box->part[i].used=0;
        box->part[i].broken=false;
    }
}

Delivery receive_part(Inbox *box, const char *packet, size_t size, LinkEvent *event, char *out) {
    static const char types[]="TSFNVABCWPLK";
    if (!size || !packet || !packet[0]) return INVALID;
    char c=packet[0];
    bool more=c>='a' && c<='z';
    const char *type=strchr(types,more ? c-'a'+'A' : c);
    if (!type) return INVALID;
    *event=(LinkEvent)(type-types);
    Parts *p=&box->part[*event];
    size_t n=size-1;
    /* En trasig serie kasseras ända till slutdelen, även om den slutar med en giltig nonce. */
    if (n>=sizeof p->text-p->used) p->broken=true;
    if (!p->broken) {
        memcpy(p->text+p->used,packet+1,n);
        p->used+=n;
    }
    if (more) return p->broken ? INVALID : WAITING;
    bool ok=!p->broken && text_valid((const uint8_t*)p->text,p->used);
    if (ok) {
        memcpy(out,p->text,p->used);
        out[p->used]=0;
    }
    p->used=0;
    p->broken=false;
    return ok ? COMPLETE : INVALID;
}

int read_threads(Thread *rows, const char *text) {
    int count=0;
    unsigned seen=0;
    while (*text) {
        size_t len=strcspn(text,"\n");
        if (len<3 || len>=TEXT_SIZE || count==THREADS || text[0]<'0' || text[0]>'5' ||
            !strchr(".*?+",text[1])) return 0;
        unsigned bit=1u<<(text[0]-'0');
        if (seen&bit) return 0;
        seen|=bit;
        Thread *row=&rows[count++];
        row->id=text[0];
        row->state=text[1];
        text_clean(row->title,sizeof row->title,(const uint8_t*)text+2,len-2);
        if (!row->title[0]) return 0;
        text+=len;
        if (*text) ++text;
    }
    return count;
}

bool proposal_valid(const char *text) {
    return strlen(text)<TEXT_SIZE && strspn(text,hex)>=16 &&
           text[16+strspn(text+16," \t\r\n")];
}

size_t command_packet(uint8_t *packet, uint8_t kind, const char *tag, char thread) {
    packet[0]=kind;
    switch (kind) {
    case 0x11: case 0x12:
        if (!tag || strlen(tag)!=16 || strspn(tag,hex)!=16) return 0;
        memcpy(packet+1,tag,16);
        return 17;
    case 0x19:
        if (thread<'0' || thread>'5') return 0;
        packet[1]=(uint8_t)thread;
        return 2;
    case 0x10: case 0x13: case 0x14: case 0x18: case 0x1a:
        return 1;
    default:
        return 0;
    }
}
