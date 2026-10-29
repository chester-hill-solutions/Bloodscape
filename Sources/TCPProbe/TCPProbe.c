#include "TCPProbe.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/in_pcb.h>
#include <netinet/tcp_fsm.h>
#include <netinet/tcp_var.h>

// The kernel's `xtcpcb64` record is 524 bytes while the SDK's `sizeof(struct xtcpcb64)` is 472;
// the kernel's `xinpcb64` is 16 bytes shorter, so `t_state` sits at 244 rather than the SDK's 292.
// Measured on macOS 15.2 against a real loopback connection. The local/foreign ports used below are
// before that difference, so they need no adjustment.
#define CRAB_TCP_STATE_OFFSET 244

static int crab_tcp_state(const struct xtcpcb64 *pcb) {
    return *(const int *)((const char *)pcb + CRAB_TCP_STATE_OFFSET);
}
#include <stdlib.h>
#include <sys/sysctl.h>
#include <sys/types.h>

static int crab_count_family(int family, uint16_t port) {
    int mib[4] = { CTL_NET, family, IPPROTO_TCP, TCPCTL_PCBLIST };
    size_t length = 0;
    if (sysctl(mib, 4, NULL, &length, NULL, 0) != 0 || length == 0) {
        return -1;
    }
    char *buffer = malloc(length);
    if (buffer == NULL) {
        return -1;
    }
    if (sysctl(mib, 4, buffer, &length, NULL, 0) != 0) {
        free(buffer);
        return -1;
    }

    int count = 0;
    char *cursor = buffer;
    char *end = buffer + length;

    // The table starts with an xinpgen header; each following record carries its own length.
    if ((size_t)(end - cursor) >= sizeof(struct xinpgen)) {
        struct xinpgen *generation = (struct xinpgen *)cursor;
        if (generation->xig_len < sizeof(struct xinpgen)) {
            free(buffer);
            return -1;
        }
        cursor += generation->xig_len;
    }

    while ((size_t)(end - cursor) >= sizeof(struct xtcpcb64)) {
        struct xtcpcb64 *pcb = (struct xtcpcb64 *)cursor;
        if (pcb->xt_len < sizeof(struct xtcpcb64)) {
            break;
        }
        if (crab_tcp_state(pcb) == TCPS_ESTABLISHED) {
            uint16_t local = pcb->xt_inpcb.inp_lport;
            // `inp_lport` is network order on macOS; accepting host order too keeps this correct if
            // the kernel representation changes, without inventing a match.
            if (ntohs(local) == port || local == port) {
                count++;
            }
        }
        cursor += pcb->xt_len;
    }

    free(buffer);
    return count;
}

int crab_cdp_attached_clients(uint16_t port) {
    int ipv4 = crab_count_family(PF_INET, port);
    int ipv6 = crab_count_family(PF_INET6, port);
    if (ipv4 < 0 && ipv6 < 0) {
        return -1;
    }
    return (ipv4 < 0 ? 0 : ipv4) + (ipv6 < 0 ? 0 : ipv6);
}
