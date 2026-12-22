#ifndef STAMMA_LINK_H
#define STAMMA_LINK_H
#include "protocol.h"

#define SERVICE "b41c5a01-6f0d-4c57-9a3e-5d2f7c1e8a10"
#define SPEECH  "b41c5a02-6f0d-4c57-9a3e-5d2f7c1e8a10"
#define REPLY   "b41c5a03-6f0d-4c57-9a3e-5d2f7c1e8a10"

typedef void (*LinkCallback)(LinkEvent event, const char *text);

bool link_open(LinkCallback callback);
void link_find_phone(void);
void link_foreground(bool enabled);
void link_close(void);
bool link_send(const uint8_t *packet, size_t length);
/* Sant medan ett paket väntar på kvittens. Då får inget annat skickas. */
bool link_busy(void);
/* Väcker telefonen. Ett misslyckat försök visas aldrig på skärmen. */
bool link_ping(void);
/* Som link_ping, men med valfritt innehåll. */
bool link_soft(const uint8_t *packet, size_t length);
unsigned link_mtu(void);
void link_tick(double now);
#endif
