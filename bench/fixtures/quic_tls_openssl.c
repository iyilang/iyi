/* A local, line-oriented peer for OpenSSL's third-party QUIC TLS API.
 * CRYPTO bytes travel over stdin/stdout, never through TLS records. */
#include <openssl/core_dispatch.h>
#include <openssl/crypto.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/ssl.h>

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_CRYPTO (1u << 20)

static const unsigned char client_params[] = {0x0f, 0x04, 0x11,
                                              0x22, 0x33, 0x44};
static const unsigned char server_params[] = {
    0x00, 0x04, 0x55, 0x66, 0x77, 0x88, 0x0f, 0x04, 0x99, 0xaa, 0xbb, 0xcc};

typedef struct {
  unsigned int read_level;
  unsigned int write_level;
  unsigned char *record;
  size_t record_len;
  int server;
  int got_params;
  const char *reason;
} Peer;

static void print_hex(const unsigned char *data, size_t len) {
  static const char digits[] = "0123456789abcdef";
  for (size_t i = 0; i < len; ++i) {
    putchar(digits[data[i] >> 4]);
    putchar(digits[data[i] & 15]);
  }
  if (len == 0)
    putchar('-');
}

static int unhex_digit(unsigned char c) {
  if (c >= '0' && c <= '9')
    return c - '0';
  if (c >= 'a' && c <= 'f')
    return c - 'a' + 10;
  return -1;
}

static int crypto_send(SSL *ssl, const unsigned char *buf, size_t len,
                       size_t *consumed, void *arg) {
  Peer *p = arg;
  (void)ssl;
  if (len == 0 || len > MAX_CRYPTO)
    return 0;
  printf("DATA %u ", p->write_level);
  print_hex(buf, len);
  putchar('\n');
  if (fflush(stdout) != 0)
    return 0;
  *consumed = len;
  return 1;
}

/* The callback API leaves QUIC's required-extension checks to its caller.
 * This pipe protocol supplies exactly one complete handshake message. */
static int check_server_extensions(Peer *p) {
  const unsigned char *b = p->record;
  size_t n = p->record_len;
  int got_alpn = 0, got_params = 0;
  if (p->server || n == 0 || b[0] != 8)
    return 1;
  if (n < 6 || (((size_t)b[1] << 16) | ((size_t)b[2] << 8) | b[3]) != n - 4 ||
      (((size_t)b[4] << 8) | b[5]) != n - 6) {
    p->reason = "malformed-extensions";
    return 0;
  }
  for (size_t pos = 6; pos < n;) {
    if (n - pos < 4) {
      p->reason = "malformed-extensions";
      return 0;
    }
    unsigned int type = ((unsigned int)b[pos] << 8) | b[pos + 1];
    size_t size = ((size_t)b[pos + 2] << 8) | b[pos + 3];
    if (size > n - pos - 4) {
      p->reason = "malformed-extensions";
      return 0;
    }
    if (type == 16)
      got_alpn++;
    if (type == 57)
      got_params++;
    pos += 4 + size;
  }
  if (got_params != 1) {
    p->reason = "missing-params";
    return 0;
  }
  if (got_alpn != 1) {
    p->reason = "missing-alpn";
    return 0;
  }
  return 1;
}

static int crypto_recv(SSL *ssl, const unsigned char **buf, size_t *len,
                       void *arg) {
  Peer *p = arg;
  char *line = NULL;
  size_t capacity = 0;
  unsigned int level;
  int offset = 0;
  (void)ssl;
  if (p->record != NULL)
    return 0;
  printf("WAIT %u\n", p->read_level);
  if (fflush(stdout) != 0 || getline(&line, &capacity, stdin) < 0) {
    free(line);
    return 0;
  }
  if (sscanf(line, "DATA %u %n", &level, &offset) != 1 || offset == 0 ||
      level != p->read_level) {
    free(line);
    return 0;
  }
  size_t n = strcspn(line + offset, "\r\n");
  if (n == 0 || (n & 1) || n / 2 > MAX_CRYPTO || line[offset + n] != '\n') {
    free(line);
    return 0;
  }
  p->record = malloc(n / 2);
  if (p->record == NULL) {
    free(line);
    return 0;
  }
  p->record_len = n / 2;
  for (size_t i = 0; i < p->record_len; ++i) {
    int a = unhex_digit((unsigned char)line[offset + 2 * i]);
    int b = unhex_digit((unsigned char)line[offset + 2 * i + 1]);
    if (a < 0 || b < 0) {
      free(p->record);
      p->record = NULL;
      free(line);
      return 0;
    }
    p->record[i] = (unsigned char)((a << 4) | b);
  }
  free(line);
  if (!check_server_extensions(p)) {
    free(p->record);
    p->record = NULL;
    p->record_len = 0;
    return 0;
  }
  *buf = p->record;
  *len = p->record_len;
  return 1;
}

static int crypto_release(SSL *ssl, size_t len, void *arg) {
  Peer *p = arg;
  (void)ssl;
  if (p->record == NULL || len != p->record_len)
    return 0;
  free(p->record);
  p->record = NULL;
  p->record_len = 0;
  return 1;
}

static int yield_secret(SSL *ssl, uint32_t level, int direction,
                        const unsigned char *secret, size_t len, void *arg) {
  Peer *p = arg;
  unsigned char digest[EVP_MAX_MD_SIZE];
  unsigned int digest_len = 0;
  const SSL_CIPHER *cipher = SSL_get_current_cipher(ssl);
  if ((level != OSSL_RECORD_PROTECTION_LEVEL_HANDSHAKE &&
       level != OSSL_RECORD_PROTECTION_LEVEL_APPLICATION) ||
      (direction != 0 && direction != 1) || cipher == NULL ||
      !EVP_Digest(secret, len, digest, &digest_len, EVP_sha256(), NULL) ||
      digest_len != 32)
    return 0;
  if (direction)
    p->write_level = level;
  else
    p->read_level = level;
  printf("SECRET %u %c %u ", (unsigned)level, direction ? 'w' : 'r',
         (unsigned)SSL_CIPHER_get_protocol_id(cipher));
  print_hex(digest, digest_len);
  OPENSSL_cleanse(digest, sizeof(digest));
  putchar('\n');
  return fflush(stdout) == 0;
}

static int got_params(SSL *ssl, const unsigned char *params, size_t len,
                      void *arg) {
  Peer *p = arg;
  const unsigned char *expected = p->server ? client_params : server_params;
  size_t expected_len =
      p->server ? sizeof(client_params) : sizeof(server_params);
  (void)ssl;
  if (++p->got_params > (p->server ? 2 : 1) || len != expected_len ||
      memcmp(params, expected, len) != 0) {
    p->reason = "bad-params";
    return 0;
  }
  if (p->got_params > 1)
    return 1;
  fputs("PARAM ", stdout);
  print_hex(params, len);
  putchar('\n');
  return fflush(stdout) == 0;
}

static int alert_cb(SSL *ssl, unsigned char alert, void *arg) {
  (void)ssl;
  (void)arg;
  printf("ALERT %u\n", (unsigned)alert);
  return fflush(stdout) == 0;
}

static const OSSL_DISPATCH callbacks[] = {
    {OSSL_FUNC_SSL_QUIC_TLS_CRYPTO_SEND, (void (*)(void))crypto_send},
    {OSSL_FUNC_SSL_QUIC_TLS_CRYPTO_RECV_RCD, (void (*)(void))crypto_recv},
    {OSSL_FUNC_SSL_QUIC_TLS_CRYPTO_RELEASE_RCD, (void (*)(void))crypto_release},
    {OSSL_FUNC_SSL_QUIC_TLS_YIELD_SECRET, (void (*)(void))yield_secret},
    {OSSL_FUNC_SSL_QUIC_TLS_GOT_TRANSPORT_PARAMS, (void (*)(void))got_params},
    {OSSL_FUNC_SSL_QUIC_TLS_ALERT, (void (*)(void))alert_cb},
    {0, NULL}};

static int check_client_hello(SSL *ssl, int *alert, void *arg) {
  Peer *peer = arg;
  const unsigned char *data;
  size_t len;
  if (!SSL_client_hello_get0_ext(ssl, 57, &data, &len)) {
    peer->reason = "missing-params";
    *alert = SSL_AD_MISSING_EXTENSION;
    return SSL_CLIENT_HELLO_ERROR;
  }
  if (!SSL_client_hello_get0_ext(ssl, 16, &data, &len)) {
    peer->reason = "missing-alpn";
    *alert = SSL_AD_NO_APPLICATION_PROTOCOL;
    return SSL_CLIENT_HELLO_ERROR;
  }
  return SSL_CLIENT_HELLO_SUCCESS;
}

static int select_alpn(SSL *ssl, const unsigned char **out,
                       unsigned char *outlen, const unsigned char *in,
                       unsigned int inlen, void *arg) {
  static const unsigned char h3[] = {2, 'h', '3'};
  (void)ssl;
  (void)arg;
  if (SSL_select_next_proto((unsigned char **)out, outlen, h3, sizeof(h3), in,
                            inlen) != OPENSSL_NPN_NEGOTIATED)
    return SSL_TLSEXT_ERR_ALERT_FATAL;
  return SSL_TLSEXT_ERR_OK;
}

int main(int argc, char **argv) {
  SSL_CTX *ctx = NULL;
  SSL *ssl = NULL;
  Peer peer = {0};
  int ok = 0, server;
  const unsigned char *selected = NULL;
  const char *group = NULL;
  unsigned int selected_len = 0;
  if (argc != 7 || (strcmp(argv[1], "client") && strcmp(argv[1], "server"))) {
    fputs("usage: quic_tls_openssl client|server cert.pem key.pem roots.pem "
          "h3|h2 group\n",
          stderr);
    return 2;
  }
  server = strcmp(argv[1], "server") == 0;
  peer.server = server;
  if (strncmp(OpenSSL_version(OPENSSL_VERSION), "OpenSSL 4.1.", 12) != 0) {
    fputs("OpenSSL runtime is not 4.1\n", stderr);
    return 2;
  }
  printf("VERSION %s\n", OpenSSL_version(OPENSSL_VERSION));
  if ((ctx = SSL_CTX_new(TLS_method())) == NULL ||
      !SSL_CTX_set_min_proto_version(ctx, TLS1_3_VERSION) ||
      !SSL_CTX_set_max_proto_version(ctx, TLS1_3_VERSION) ||
      !SSL_CTX_use_certificate_chain_file(ctx, argv[2]) ||
      !SSL_CTX_use_PrivateKey_file(ctx, argv[3], SSL_FILETYPE_PEM) ||
      !SSL_CTX_check_private_key(ctx) ||
      !SSL_CTX_load_verify_locations(ctx, argv[4], NULL))
    goto done;
  SSL_CTX_set_verify(
      ctx, SSL_VERIFY_PEER | (server ? SSL_VERIFY_FAIL_IF_NO_PEER_CERT : 0),
      NULL);
  SSL_CTX_set_session_cache_mode(ctx, SSL_SESS_CACHE_OFF);
  SSL_CTX_set_num_tickets(ctx, 0);
  if (server) {
    SSL_CTX_set_alpn_select_cb(ctx, select_alpn, NULL);
    SSL_CTX_set_client_hello_cb(ctx, check_client_hello, &peer);
  }
  if ((ssl = SSL_new(ctx)) == NULL ||
      !SSL_set_quic_tls_cbs(ssl, callbacks, &peer) ||
      !SSL_set1_groups_list(ssl, !server && strcmp(argv[6], "secp384r1") == 0
                                     ? "X25519:secp384r1"
                                     : argv[6]) ||
      !SSL_set_quic_tls_transport_params(
          ssl, server ? server_params : client_params,
          server ? sizeof(server_params) : sizeof(client_params)))
    goto done;
  if (server) {
    SSL_set_accept_state(ssl);
  } else {
    size_t n = strlen(argv[5]);
    unsigned char wire[256];
    if (n == 0 || n > 255)
      goto done;
    wire[0] = (unsigned char)n;
    memcpy(wire + 1, argv[5], n);
    if (SSL_set_alpn_protos(ssl, wire, (unsigned int)n + 1) != 0 ||
        !SSL_set_tlsext_host_name(ssl, "localhost") ||
        !SSL_set1_dnsname(ssl, "localhost"))
      goto done;
    SSL_set_connect_state(ssl);
  }
  if (SSL_do_handshake(ssl) != 1)
    goto done;
  SSL_get0_alpn_selected(ssl, &selected, &selected_len);
  group = SSL_group_to_name(ssl, (int)SSL_get_negotiated_group(ssl));
  if (peer.got_params == 0 || selected_len != 2 || memcmp(selected, "h3", 2) ||
      SSL_get_verify_result(ssl) != X509_V_OK ||
      SSL_get0_peer_certificate(ssl) == NULL || group == NULL ||
      OPENSSL_strcasecmp(group, argv[6]) != 0)
    goto done;
  printf("OK h3 1 %s\n", argv[6]);
  fflush(stdout);
  ok = 1;
done:
  if (!ok) {
    unsigned long error = ERR_peek_last_error();
    const char *diagnostic = ERR_reason_error_string(error);
    printf("ERR %lu verify=%ld reason=%s openssl_reason=%s\n", error,
           ssl ? SSL_get_verify_result(ssl) : -1L,
           peer.reason ? peer.reason : "openssl",
           diagnostic ? diagnostic : "none");
    fflush(stdout);
  }
  free(peer.record);
  SSL_free(ssl);
  SSL_CTX_free(ctx);
  return ok ? 0 : 1;
}
