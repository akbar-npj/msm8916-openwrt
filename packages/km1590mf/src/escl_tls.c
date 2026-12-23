// SPDX-License-Identifier: GPL-2.0-only
//
// TLS for the eSCL shim.  See escl_tls.h.
//
// The shim serves one connection at a time from a single-threaded loop, so a
// single session object is enough; there is no shared state to protect.

#include "escl_tls.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <mbedtls/ctr_drbg.h>
#include <mbedtls/ecp.h>
#include <mbedtls/entropy.h>
#include <mbedtls/error.h>
#include <mbedtls/net_sockets.h>
#include <mbedtls/pk.h>
#include <mbedtls/ssl.h>
#include <mbedtls/x509_crt.h>

static mbedtls_entropy_context g_entropy;
static mbedtls_ctr_drbg_context g_drbg;
static mbedtls_x509_crt g_crt;
static mbedtls_pk_context g_key;
static mbedtls_ssl_config g_conf;
static mbedtls_ssl_context *g_ssl;
static int g_fd = -1;
static int g_ready;
static int g_active;

static int bio_send(void *ctx, const unsigned char *buf, size_t len)
{
	int fd = *(int *)ctx;

	for (;;) {
		ssize_t n = send(fd, buf, len, MSG_NOSIGNAL);

		if (n >= 0)
			return (int)n;
		if (errno == EINTR)
			continue;
		return MBEDTLS_ERR_NET_SEND_FAILED;
	}
}

static int bio_recv(void *ctx, unsigned char *buf, size_t len)
{
	int fd = *(int *)ctx;

	for (;;) {
		ssize_t n = recv(fd, buf, len, 0);

		if (n >= 0)
			return (int)n;
		if (errno == EINTR)
			continue;
		return MBEDTLS_ERR_NET_RECV_FAILED;
	}
}

static int write_file(const char *path, const unsigned char *data, size_t len,
		      mode_t mode)
{
	int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, mode);
	size_t off = 0;

	if (fd < 0)
		return -1;
	while (off < len) {
		ssize_t n = write(fd, data + off, len - off);

		if (n <= 0) {
			close(fd);
			return -1;
		}
		off += (size_t)n;
	}
	close(fd);
	return 0;
}

static void mkdir_parent(const char *path)
{
	char dir[256];
	char *slash;

	snprintf(dir, sizeof(dir), "%s", path);
	slash = strrchr(dir, '/');
	if (!slash || slash == dir)
		return;
	*slash = '\0';
	mkdir(dir, 0700);
}

/*
 * A self-signed certificate, generated once per device.  It is not trusted
 * by anything and does not need to be: eSCL clients (iOS OpenAirScan and
 * sane-airscan among them) accept it, and the point of the TLS session here
 * is to satisfy clients that refuse plain HTTP, not to prove identity.
 */
static int gen_self_signed(const char *cert_path, const char *key_path,
			   const char *cn)
{
	mbedtls_x509write_cert crt;
	mbedtls_mpi serial;
	unsigned char buf[8192];
	unsigned char sb[8];
	char subj[200], nb[16], na[16];
	time_t now = time(NULL);
	struct tm tm;
	int rc = -1;

	mbedtls_x509write_crt_init(&crt);
	mbedtls_mpi_init(&serial);

	gmtime_r(&now, &tm);
	strftime(nb, sizeof(nb), "%Y%m%d%H%M%S", &tm);
	tm.tm_year += 10;
	strftime(na, sizeof(na), "%Y%m%d%H%M%S", &tm);

	if (mbedtls_pk_setup(&g_key,
			     mbedtls_pk_info_from_type(MBEDTLS_PK_ECKEY)) != 0)
		goto out;
	if (mbedtls_ecp_gen_key(MBEDTLS_ECP_DP_SECP256R1, mbedtls_pk_ec(g_key),
				mbedtls_ctr_drbg_random, &g_drbg) != 0)
		goto out;

	if (mbedtls_ctr_drbg_random(&g_drbg, sb, sizeof(sb)) != 0)
		goto out;
	sb[0] &= 0x7f;                     /* positive */
	if (mbedtls_mpi_read_binary(&serial, sb, sizeof(sb)) != 0)
		goto out;

	mbedtls_x509write_crt_set_version(&crt, MBEDTLS_X509_CRT_VERSION_3);
	mbedtls_x509write_crt_set_md_alg(&crt, MBEDTLS_MD_SHA256);
	if (mbedtls_x509write_crt_set_serial(&crt, &serial) != 0)
		goto out;
	if (mbedtls_x509write_crt_set_validity(&crt, nb, na) != 0)
		goto out;

	snprintf(subj, sizeof(subj), "CN=%s,O=escl_shim", cn);
	if (mbedtls_x509write_crt_set_subject_name(&crt, subj) != 0)
		goto out;
	if (mbedtls_x509write_crt_set_issuer_name(&crt, subj) != 0)
		goto out;
	mbedtls_x509write_crt_set_subject_key(&crt, &g_key);
	mbedtls_x509write_crt_set_issuer_key(&crt, &g_key);
	if (mbedtls_x509write_crt_set_basic_constraints(&crt, 0, -1) != 0)
		goto out;
	if (mbedtls_x509write_crt_set_key_usage(
		    &crt, MBEDTLS_X509_KU_DIGITAL_SIGNATURE |
				  MBEDTLS_X509_KU_KEY_ENCIPHERMENT) != 0)
		goto out;

	memset(buf, 0, sizeof(buf));
	if (mbedtls_x509write_crt_pem(&crt, buf, sizeof(buf),
				      mbedtls_ctr_drbg_random, &g_drbg) != 0)
		goto out;
	if (write_file(cert_path, buf, strlen((char *)buf), 0644) != 0)
		goto out;

	memset(buf, 0, sizeof(buf));
	if (mbedtls_pk_write_key_pem(&g_key, buf, sizeof(buf)) != 0)
		goto out;
	if (write_file(key_path, buf, strlen((char *)buf), 0600) != 0)
		goto out;

	rc = 0;
out:
	mbedtls_x509write_crt_free(&crt);
	mbedtls_mpi_free(&serial);
	return rc;
}

int escl_tls_init(const char *cert_path, const char *key_path, const char *cn)
{
	mbedtls_entropy_init(&g_entropy);
	mbedtls_ctr_drbg_init(&g_drbg);
	mbedtls_x509_crt_init(&g_crt);
	mbedtls_pk_init(&g_key);
	mbedtls_ssl_config_init(&g_conf);
	g_ready = 0;

	if (mbedtls_ctr_drbg_seed(&g_drbg, mbedtls_entropy_func, &g_entropy,
				  (const unsigned char *)"escl_shim", 9) != 0) {
		fprintf(stderr, "escl: TLS: RNG seeding failed\n");
		return -1;
	}

	if (access(cert_path, R_OK) != 0 || access(key_path, R_OK) != 0) {
		mkdir_parent(cert_path);
		if (gen_self_signed(cert_path, key_path, cn) != 0) {
			fprintf(stderr,
				"escl: TLS: cannot generate a certificate in %s\n",
				cert_path);
			return -1;
		}
		fprintf(stderr, "escl: TLS: generated a self-signed certificate "
				"in %s\n", cert_path);
	}

	if (mbedtls_x509_crt_parse_file(&g_crt, cert_path) != 0) {
		fprintf(stderr, "escl: TLS: cannot parse %s\n", cert_path);
		return -1;
	}

	/* Generation left the private key in this context, and
	 * mbedtls_pk_parse_key() refuses a context that already holds a key.
	 * Start from an empty one so the file we just wrote is what gets
	 * loaded -- which also proves the file is readable. */
	mbedtls_pk_free(&g_key);
	mbedtls_pk_init(&g_key);
	if (mbedtls_pk_parse_keyfile(&g_key, key_path, "",
				     mbedtls_ctr_drbg_random, &g_drbg) != 0) {
		fprintf(stderr, "escl: TLS: cannot parse %s\n", key_path);
		return -1;
	}

	if (mbedtls_ssl_config_defaults(&g_conf, MBEDTLS_SSL_IS_SERVER,
					MBEDTLS_SSL_TRANSPORT_STREAM,
					MBEDTLS_SSL_PRESET_DEFAULT) != 0)
		return -1;
	mbedtls_ssl_conf_rng(&g_conf, mbedtls_ctr_drbg_random, &g_drbg);
	mbedtls_ssl_conf_authmode(&g_conf, MBEDTLS_SSL_VERIFY_NONE);
	mbedtls_ssl_conf_min_tls_version(&g_conf, MBEDTLS_SSL_VERSION_TLS1_2);
	if (mbedtls_ssl_conf_own_cert(&g_conf, &g_crt, &g_key) != 0) {
		fprintf(stderr, "escl: TLS: cannot load the certificate\n");
		return -1;
	}

	g_ready = 1;
	return 0;
}

int escl_tls_start(int fd)
{
	int r;

	if (!g_ready)
		return -1;

	if (!g_ssl) {
		g_ssl = calloc(1, sizeof(*g_ssl));
		if (!g_ssl)
			return -1;
		mbedtls_ssl_init(g_ssl);
	}

	g_fd = fd;
	if (mbedtls_ssl_setup(g_ssl, &g_conf) != 0)
		return -1;
	mbedtls_ssl_set_bio(g_ssl, &g_fd, bio_send, bio_recv, NULL);

	for (;;) {
		r = mbedtls_ssl_handshake(g_ssl);
		if (r == 0) {
			g_active = 1;
			return 0;
		}
		if (r == MBEDTLS_ERR_SSL_WANT_READ ||
		    r == MBEDTLS_ERR_SSL_WANT_WRITE)
			continue;
		return -1;
	}
}

void escl_tls_stop(void)
{
	if (!g_ssl)
		return;
	mbedtls_ssl_close_notify(g_ssl);
	mbedtls_ssl_session_reset(g_ssl);
	g_active = 0;
	g_fd = -1;
}

int escl_tls_on(void)
{
	return g_active && g_ssl != NULL && g_fd >= 0;
}

ssize_t escl_tls_read(void *buf, size_t n)
{
	int r;

	if (!escl_tls_on())
		return -1;
	r = mbedtls_ssl_read(g_ssl, buf, n);
	if (r == MBEDTLS_ERR_SSL_WANT_READ || r == MBEDTLS_ERR_SSL_WANT_WRITE)
		return -1;
	return r;
}

int escl_tls_write(const void *buf, size_t n)
{
	const unsigned char *p = buf;
	size_t off = 0;

	if (!escl_tls_on())
		return -1;
	while (off < n) {
		int r = mbedtls_ssl_write(g_ssl, p + off, n - off);

		if (r == MBEDTLS_ERR_SSL_WANT_READ ||
		    r == MBEDTLS_ERR_SSL_WANT_WRITE)
			continue;
		if (r <= 0)
			return -1;
		off += (size_t)r;
	}
	return 0;
}

void escl_tls_free(void)
{
	if (g_ssl) {
		mbedtls_ssl_free(g_ssl);
		free(g_ssl);
		g_ssl = NULL;
	}
	mbedtls_ssl_config_free(&g_conf);
	mbedtls_pk_free(&g_key);
	mbedtls_x509_crt_free(&g_crt);
	mbedtls_ctr_drbg_free(&g_drbg);
	mbedtls_entropy_free(&g_entropy);
	g_ready = 0;
	g_active = 0;
	g_fd = -1;
}
