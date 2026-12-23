// SPDX-License-Identifier: GPL-2.0-only
//
// TLS for the eSCL shim, built on mbedtls.
//
// Why: some eSCL clients (iOS OpenAirScan, for one) browse only for
// _uscans._tcp and refuse plain HTTP.  The shim answers both on the same
// port: a connection whose first byte is 0x16 is a TLS ClientHello, anything
// else is HTTP.
//
// The certificate is self-signed and generated on first use.  Clients that
// talk to scanners expect exactly that -- they cannot validate a certificate
// for a device that only has a link-local address, and the ones that support
// HTTPS accept an untrusted chain for local devices.

#ifndef ESCL_TLS_H
#define ESCL_TLS_H

#include <stddef.h>
#include <sys/types.h>

/* Load cert/key, generating a self-signed pair when either is missing.
 * Returns 0 when the shim can serve TLS. */
int escl_tls_init(const char *cert_path, const char *key_path,
		  const char *common_name);

/* Run the handshake on an accepted socket.  Returns 0 on success. */
int escl_tls_start(int fd);

/* True while a TLS session is established. */
int escl_tls_on(void);

/* Session I/O.  Return -1 on error, like read()/send(). */
ssize_t escl_tls_read(void *buf, size_t n);
int escl_tls_write(const void *buf, size_t n);

/* Send close_notify and reset the session for the next connection. */
void escl_tls_stop(void);

void escl_tls_free(void);

#endif /* ESCL_TLS_H */
