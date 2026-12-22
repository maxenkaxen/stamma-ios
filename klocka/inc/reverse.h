#ifndef STAMMA_REVERSE_H
#define STAMMA_REVERSE_H
#include "link.h"

bool reverse_active(void);
void reverse_begin(LinkCallback cb);
void reverse_connection(int result, bool connected, const char *addr);
void reverse_stop(void);
bool reverse_scanning(void);
void reverse_try_connected(const char *addr);
void reverse_tick(double now);
bool reverse_send(const uint8_t *packet, size_t length);
bool reverse_writing(void);
/* Skickar ett litet paket där ett misslyckat försök bara loggas. */
bool reverse_soft(const uint8_t *packet, size_t length);
unsigned reverse_mtu(void);
void reverse_accept(void);
/* Telefonen har redan anslutit: använd Stämmas tjänst i telefonen över samma länk. */
void reverse_attach(LinkCallback cb, const char *addr);
/* Sant medan kopplingen sätts upp; inte när den är klar. */
bool reverse_busy(void);
/* Sant för en automatisk koppling som ännu inte är klar. */
bool reverse_quiet(void);
#endif
