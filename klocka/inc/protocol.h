#ifndef STAMMA_PROTOCOL_H
#define STAMMA_PROTOCOL_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define TEXT_SIZE 512
#define THREADS 6

typedef enum {
    HEARD, ANSWER, PHONE_ERROR, PHONE_NOTICE, ACCESS_CODE, NOTICE, PHONE_ONLY,
    PROPOSAL, WORKING, PARTIAL, THREAD_LIST, KNOCK, MESSAGE_COUNT,
    SCANNING_PHONE, COMPARE_CODE, TAP_CODE, REVERSE_ERROR,
    SEARCHING, READY, PAIR_PHONE, LINK_FAILED, SENT
} LinkEvent;

typedef struct {
    char text[TEXT_SIZE];
    size_t used;
    bool broken;
} Parts;
typedef struct { Parts part[MESSAGE_COUNT]; } Inbox;
typedef struct { char id, state, title[TEXT_SIZE]; } Thread;

typedef enum { INVALID, WAITING, COMPLETE } Delivery;
void begin_request(Inbox *box, uint8_t command);
Delivery receive_part(Inbox *box, const char *packet, size_t size, LinkEvent *event, char *out);
int read_threads(Thread *rows, const char *text);
bool proposal_valid(const char *text);
size_t command_packet(uint8_t *packet, uint8_t kind, const char *tag, char thread);

#endif
