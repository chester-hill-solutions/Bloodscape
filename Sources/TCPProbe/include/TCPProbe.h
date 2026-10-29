#ifndef CRAB_TCP_PROBE_H
#define CRAB_TCP_PROBE_H

#include <stdint.h>

/// Counts established TCP connections whose local port is `port`, across IPv4 and IPv6.
///
/// Returns -1 when the kernel table could not be read, so the caller can report `unavailable`
/// rather than a false zero. This is the loopback table only; the app's own in-process DevTools
/// dispatch opens no TCP connection, so an established socket is an external client.
int crab_cdp_attached_clients(uint16_t port);

#endif
