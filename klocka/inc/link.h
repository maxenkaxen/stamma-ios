#ifndef CHARM_LINK_H
#define CHARM_LINK_H
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

#define SPEECH  "b41c5a02-6f0d-4c57-9a3e-5d2f7c1e8a10"
#define REPLY   "b41c5a03-6f0d-4c57-9a3e-5d2f7c1e8a10"

typedef enum { ACCESS_CODE, NOTICE, PROPOSAL, PHONE_ONLY, SCANNING_PHONE, COMPARE_CODE, TAP_CODE, REVERSE_ERROR,
               SEARCHING, READY, PAIR_PHONE, LINK_FAILED, SENT, HEARD, ANSWER, PHONE_ERROR, MEASURE, PHONE_NOTICE } LinkEvent;
static inline bool watch_message(char c) {
    return c=='T' || c=='S' || c=='F' || c=='A' || c=='B' || c=='C' || c=='V' || c=='H' || c=='N';
}
static inline LinkEvent watch_event(char c) {
    switch (c) {
        case 'T': return HEARD;
        case 'S': return ANSWER;
        case 'V': return ACCESS_CODE;
        case 'A': return NOTICE;
        case 'B': return PHONE_ONLY;
        case 'C': return PROPOSAL;
        case 'H': return MEASURE;
        case 'N': return PHONE_NOTICE;
        default: return PHONE_ERROR;
    }
}
typedef void (*LinkCallback)(LinkEvent event, const char *text);

bool link_open(LinkCallback callback);
void link_find_phone(void);
void link_close(void);
bool link_send(const uint8_t *packet, size_t length);
/* Sant medan ett paket väntar på kvittens. Då får inget annat skickas. */
bool link_busy(void);
/* Väcker telefonen. Ett misslyckat försök visas aldrig för Max. */
bool link_ping(void);
/* Som link_ping, men med valfritt innehåll. */
bool link_soft(const uint8_t *packet, size_t length);
unsigned link_mtu(void);
void link_tick(double now);
#endif
