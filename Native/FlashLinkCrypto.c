// SPDX-License-Identifier: GPL-3.0-only
#define MBEDTLS_ALLOW_PRIVATE_ACCESS
#include "FlashLinkCrypto.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>

#include <mbedtls/aes.h>
#include <mbedtls/ctr_drbg.h>
#include <mbedtls/entropy.h>
#include <mbedtls/net_sockets.h>
#include <mbedtls/pem.h>
#include <mbedtls/pk.h>
#include <mbedtls/rsa.h>
#include <mbedtls/sha256.h>
#include <mbedtls/ssl.h>
#include <mbedtls/x509_crt.h>
#include <psa/crypto.h>

static int g_crypto_initialized = 0;

static void bytes_to_hex(const uint8_t *in, size_t len, char *out) {
    static const char alpha[] = "0123456789abcdef";
    for (size_t i = 0; i < len; i++) {
        out[i * 2] = alpha[(in[i] >> 4) & 0x0f];
        out[i * 2 + 1] = alpha[in[i] & 0x0f];
    }
    out[len * 2] = '\0';
}

static int read_entire_file(const char *path, uint8_t **out_buf, size_t *out_len) {
    FILE *f = fopen(path, "rb");
    if (!f) return -1;
    if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return -1; }
    long sz = ftell(f);
    if (sz < 0 || sz > 1024 * 1024) { fclose(f); return -1; }
    if (fseek(f, 0, SEEK_SET) != 0) { fclose(f); return -1; }
    uint8_t *buf = (uint8_t *)malloc((size_t)sz + 1);
    if (!buf) { fclose(f); return -1; }
    size_t n = fread(buf, 1, (size_t)sz, f);
    fclose(f);
    if (n != (size_t)sz) { free(buf); return -1; }
    buf[n] = '\0';
    *out_buf = buf;
    *out_len = n;
    return 0;
}

static int write_entire_file(const char *path, const uint8_t *buf, size_t len) {
    FILE *f = fopen(path, "wb");
    if (!f) return -1;
    size_t n = fwrite(buf, 1, len, f);
    int rc = fclose(f);
    return (n == len && rc == 0) ? 0 : -1;
}

int fl_crypto_init(void) {
    if (g_crypto_initialized) return 0;
    psa_status_t st = psa_crypto_init();
    if (st != PSA_SUCCESS) return -1;
    g_crypto_initialized = 1;
    return 0;
}

static int init_drbg(mbedtls_entropy_context *entropy, mbedtls_ctr_drbg_context *ctr_drbg) {
    mbedtls_entropy_init(entropy);
    mbedtls_ctr_drbg_init(ctr_drbg);
    const char *pers = "flashlink_ios_crypto";
    return mbedtls_ctr_drbg_seed(ctr_drbg, mbedtls_entropy_func, entropy,
                                 (const unsigned char *)pers, strlen(pers));
}

int fl_crypto_cert_sha256_pem(const char *cert_pem, char *out_fp_hex) {
    if (!cert_pem || !out_fp_hex) return -1;
    mbedtls_x509_crt crt;
    mbedtls_x509_crt_init(&crt);
    int rc = mbedtls_x509_crt_parse(&crt, (const unsigned char *)cert_pem, strlen(cert_pem) + 1);
    if (rc == 0) {
        uint8_t digest[32];
        mbedtls_sha256(crt.raw.p, crt.raw.len, digest, 0);
        bytes_to_hex(digest, 32, out_fp_hex);
    }
    mbedtls_x509_crt_free(&crt);
    return rc == 0 ? 0 : -1;
}

int fl_crypto_cert_pem_to_der(const char *cert_pem, uint8_t *out_der, size_t max_der, size_t *out_len) {
    if (!cert_pem || !out_der || !out_len) return -1;
    mbedtls_x509_crt crt;
    mbedtls_x509_crt_init(&crt);
    int rc = mbedtls_x509_crt_parse(&crt, (const unsigned char *)cert_pem, strlen(cert_pem) + 1);
    if (rc == 0) {
        if (crt.raw.len > max_der) {
            rc = -1;
        } else {
            memcpy(out_der, crt.raw.p, crt.raw.len);
            *out_len = crt.raw.len;
        }
    }
    mbedtls_x509_crt_free(&crt);
    return rc == 0 ? 0 : -1;
}

int fl_crypto_cert_signature(const char *cert_pem, uint8_t *out_sig, size_t max_sig, size_t *out_len) {
    if (!cert_pem || !out_sig || !out_len) return -1;
    mbedtls_x509_crt crt;
    mbedtls_x509_crt_init(&crt);
    int rc = mbedtls_x509_crt_parse(&crt, (const unsigned char *)cert_pem, strlen(cert_pem) + 1);
    if (rc == 0) {
        if (crt.sig.len > max_sig) {
            rc = -1;
        } else {
            memcpy(out_sig, crt.sig.p, crt.sig.len);
            *out_len = crt.sig.len;
        }
    }
    mbedtls_x509_crt_free(&crt);
    return rc == 0 ? 0 : -1;
}

int fl_crypto_ensure_identity(const char *cert_pem_path, const char *key_pem_path, char *out_fp_hex) {
    if (fl_crypto_init() != 0) return -1;

    uint8_t *cert_buf = NULL, *key_buf = NULL;
    size_t cert_len = 0, key_len = 0;
    if (read_entire_file(cert_pem_path, &cert_buf, &cert_len) == 0 &&
        read_entire_file(key_pem_path, &key_buf, &key_len) == 0) {
        int fp_rc = fl_crypto_cert_sha256_pem((const char *)cert_buf, out_fp_hex);
        free(cert_buf);
        free(key_buf);
        if (fp_rc == 0) return 0;
    } else {
        free(cert_buf);
        free(key_buf);
    }

    mbedtls_entropy_context entropy;
    mbedtls_ctr_drbg_context ctr_drbg;
    mbedtls_pk_context key;
    mbedtls_x509write_cert crt;
    mbedtls_pk_init(&key);
    mbedtls_x509write_crt_init(&crt);

    int rc = init_drbg(&entropy, &ctr_drbg);
    if (rc == 0) rc = mbedtls_pk_setup(&key, mbedtls_pk_info_from_type(MBEDTLS_PK_RSA));
    if (rc == 0) rc = mbedtls_rsa_gen_key(mbedtls_pk_rsa(key), mbedtls_ctr_drbg_random, &ctr_drbg, 2048, 65537);

    uint8_t serial[16];
    if (rc == 0) rc = mbedtls_ctr_drbg_random(&ctr_drbg, serial, sizeof(serial));
    if (rc == 0) {
        serial[0] &= 0x7f; // Ensure positive ASN.1 INTEGER
        mbedtls_x509write_crt_set_version(&crt, MBEDTLS_X509_CRT_VERSION_3);
        mbedtls_x509write_crt_set_md_alg(&crt, MBEDTLS_MD_SHA256);
        mbedtls_x509write_crt_set_subject_key(&crt, &key);
        mbedtls_x509write_crt_set_issuer_key(&crt, &key);
        rc = mbedtls_x509write_crt_set_subject_name(&crt, "CN=FlashLink iOS Client");
        if (rc == 0) rc = mbedtls_x509write_crt_set_issuer_name(&crt, "CN=FlashLink iOS Client");
        if (rc == 0) rc = mbedtls_x509write_crt_set_serial_raw(&crt, serial, sizeof(serial));
        if (rc == 0) rc = mbedtls_x509write_crt_set_validity(&crt, "20240101000000", "20491231235959");
        if (rc == 0) rc = mbedtls_x509write_crt_set_basic_constraints(&crt, 0, -1);
    }

    uint8_t cert_pem[8192];
    uint8_t key_pem[8192];
    if (rc == 0) rc = mbedtls_x509write_crt_pem(&crt, cert_pem, sizeof(cert_pem), mbedtls_ctr_drbg_random, &ctr_drbg);
    if (rc == 0) rc = mbedtls_pk_write_key_pem(&key, key_pem, sizeof(key_pem));
    if (rc == 0) rc = write_entire_file(cert_pem_path, cert_pem, strlen((const char *)cert_pem));
    if (rc == 0) rc = write_entire_file(key_pem_path, key_pem, strlen((const char *)key_pem));
    if (rc == 0) rc = fl_crypto_cert_sha256_pem((const char *)cert_pem, out_fp_hex);

    mbedtls_x509write_crt_free(&crt);
    mbedtls_pk_free(&key);
    mbedtls_ctr_drbg_free(&ctr_drbg);
    mbedtls_entropy_free(&entropy);
    return rc == 0 ? 0 : -1;
}

int fl_crypto_rsa_sign_sha256(const char *key_pem, const uint8_t *data, size_t data_len,
                              uint8_t *out_sig, size_t max_sig, size_t *out_sig_len) {
    if (!key_pem || !data || !out_sig || !out_sig_len) return -1;
    if (fl_crypto_init() != 0) return -1;

    mbedtls_entropy_context entropy;
    mbedtls_ctr_drbg_context ctr_drbg;
    mbedtls_pk_context key;
    mbedtls_pk_init(&key);

    int rc = init_drbg(&entropy, &ctr_drbg);
    if (rc == 0) rc = mbedtls_pk_parse_key(&key, (const unsigned char *)key_pem, strlen(key_pem) + 1,
                                           NULL, 0, mbedtls_ctr_drbg_random, &ctr_drbg);
    uint8_t hash[32];
    if (rc == 0) {
        mbedtls_sha256(data, data_len, hash, 0);
        rc = mbedtls_pk_sign(&key, MBEDTLS_MD_SHA256, hash, sizeof(hash),
                             out_sig, max_sig, out_sig_len,
                             mbedtls_ctr_drbg_random, &ctr_drbg);
    }
    mbedtls_pk_free(&key);
    mbedtls_ctr_drbg_free(&ctr_drbg);
    mbedtls_entropy_free(&entropy);
    return rc == 0 ? 0 : -1;
}

int fl_crypto_rsa_verify_sha256(const char *cert_pem, const uint8_t *data, size_t data_len,
                                const uint8_t *sig, size_t sig_len) {
    if (!cert_pem || !data || !sig) return -1;
    mbedtls_x509_crt crt;
    mbedtls_x509_crt_init(&crt);
    int rc = mbedtls_x509_crt_parse(&crt, (const unsigned char *)cert_pem, strlen(cert_pem) + 1);
    if (rc == 0) {
        uint8_t hash[32];
        mbedtls_sha256(data, data_len, hash, 0);
        rc = mbedtls_pk_verify(&crt.pk, MBEDTLS_MD_SHA256, hash, sizeof(hash), sig, sig_len);
    }
    mbedtls_x509_crt_free(&crt);
    return rc == 0 ? 0 : -1;
}

void fl_moonlight_derive_aes_key(const uint8_t *salt16, const char *pin_utf8, uint8_t *out_key16) {
    uint8_t buf[256];
    size_t pin_len = strlen(pin_utf8);
    if (pin_len > sizeof(buf) - 16) pin_len = sizeof(buf) - 16;
    memcpy(buf, salt16, 16);
    memcpy(buf + 16, pin_utf8, pin_len);
    uint8_t digest[32];
    mbedtls_sha256(buf, 16 + pin_len, digest, 0);
    memcpy(out_key16, digest, 16);
}

int fl_aes_ecb_encrypt(const uint8_t *key16, const uint8_t *in_bytes, uint8_t *out_bytes, size_t len) {
    if (len % 16 != 0) return -1;
    mbedtls_aes_context ctx;
    mbedtls_aes_init(&ctx);
    int rc = mbedtls_aes_setkey_enc(&ctx, key16, 128);
    for (size_t off = 0; rc == 0 && off < len; off += 16) {
        rc = mbedtls_aes_crypt_ecb(&ctx, MBEDTLS_AES_ENCRYPT, in_bytes + off, out_bytes + off);
    }
    mbedtls_aes_free(&ctx);
    return rc == 0 ? 0 : -1;
}

int fl_aes_ecb_decrypt(const uint8_t *key16, const uint8_t *in_bytes, uint8_t *out_bytes, size_t len) {
    if (len % 16 != 0) return -1;
    mbedtls_aes_context ctx;
    mbedtls_aes_init(&ctx);
    int rc = mbedtls_aes_setkey_dec(&ctx, key16, 128);
    for (size_t off = 0; rc == 0 && off < len; off += 16) {
        rc = mbedtls_aes_crypt_ecb(&ctx, MBEDTLS_AES_DECRYPT, in_bytes + off, out_bytes + off);
    }
    mbedtls_aes_free(&ctx);
    return rc == 0 ? 0 : -1;
}

void fl_sha256(const uint8_t *data, size_t len, uint8_t *out32) {
    mbedtls_sha256(data, len, out32, 0);
}

typedef struct {
    const char *expected_sha256_hex;
    char *out_peer_pem;
    size_t max_peer_pem;
    int matched;
} pin_verify_ctx;

static int der_to_pem_cert(const uint8_t *der, size_t der_len, char *out_pem, size_t max_pem) {
    size_t olen = 0;
    return mbedtls_pem_write_buffer("-----BEGIN CERTIFICATE-----\n",
                                    "-----END CERTIFICATE-----\n",
                                    der, der_len,
                                    (unsigned char *)out_pem, max_pem, &olen);
}

static int pin_verify_cb(void *data, mbedtls_x509_crt *crt, int depth, uint32_t *flags) {
    pin_verify_ctx *ctx = (pin_verify_ctx *)data;
    if (depth == 0) {
        uint8_t digest[32];
        char hex[65];
        mbedtls_sha256(crt->raw.p, crt->raw.len, digest, 0);
        bytes_to_hex(digest, 32, hex);
        if (ctx->out_peer_pem && ctx->max_peer_pem > 0) {
            der_to_pem_cert(crt->raw.p, crt->raw.len, ctx->out_peer_pem, ctx->max_peer_pem);
        }
        if (ctx->expected_sha256_hex && ctx->expected_sha256_hex[0] != '\0') {
            if (strcasecmp(hex, ctx->expected_sha256_hex) == 0) {
                ctx->matched = 1;
                *flags = 0;
            } else {
                *flags |= MBEDTLS_X509_BADCERT_OTHER;
            }
        } else {
            ctx->matched = 1;
            *flags = 0;
        }
    } else {
        *flags = 0;
    }
    return 0;
}

static int connect_tcp_timeout(const char *host, int port, int timeout_ms) {
    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    char port_str[16];
    snprintf(port_str, sizeof(port_str), "%d", port);

    struct addrinfo *res = NULL;
    if (getaddrinfo(host, port_str, &hints, &res) != 0 || !res) return -1;

    int sock = -1;
    for (struct addrinfo *p = res; p != NULL; p = p->ai_next) {
        sock = socket(p->ai_family, p->ai_socktype, p->ai_protocol);
        if (sock < 0) continue;

        int one = 1;
        setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));

        int flags = fcntl(sock, F_GETFL, 0);
        fcntl(sock, F_SETFL, flags | O_NONBLOCK);

        int rc = connect(sock, p->ai_addr, p->ai_addrlen);
        if (rc < 0 && errno != EINPROGRESS) {
            close(sock);
            sock = -1;
            continue;
        }
        if (rc != 0) {
            fd_set wfds;
            FD_ZERO(&wfds);
            FD_SET(sock, &wfds);
            struct timeval tv;
            tv.tv_sec = timeout_ms / 1000;
            tv.tv_usec = (timeout_ms % 1000) * 1000;
            int sel = select(sock + 1, NULL, &wfds, NULL, &tv);
            if (sel <= 0) {
                close(sock);
                sock = -1;
                continue;
            }
            int so_err = 0;
            socklen_t len = sizeof(so_err);
            if (getsockopt(sock, SOL_SOCKET, SO_ERROR, &so_err, &len) != 0 || so_err != 0) {
                close(sock);
                sock = -1;
                continue;
            }
        }
        fcntl(sock, F_SETFL, flags);
        break;
    }
    freeaddrinfo(res);
    return sock;
}

int fl_tls_exchange(const char *host,
                    int port,
                    int timeout_ms,
                    const char *expected_server_sha256_hex,
                    const char *ca_pem,
                    const char *client_cert_pem,
                    const char *client_key_pem,
                    const uint8_t *request_bytes,
                    size_t request_len,
                    int read_until_newline,
                    uint8_t *out_buf,
                    size_t max_out,
                    size_t *out_len,
                    char *out_peer_cert_pem,
                    size_t max_peer_cert_pem) {
    if (!host || !request_bytes || !out_buf || !out_len) return -1;
    if (fl_crypto_init() != 0) return -1;
    *out_len = 0;
    if (out_peer_cert_pem && max_peer_cert_pem > 0) out_peer_cert_pem[0] = '\0';

    int sock = connect_tcp_timeout(host, port, timeout_ms);
    if (sock < 0) return -2;

    mbedtls_net_context server_fd;
    mbedtls_net_init(&server_fd);
    server_fd.fd = sock;

    mbedtls_entropy_context entropy;
    mbedtls_ctr_drbg_context ctr_drbg;
    mbedtls_ssl_context ssl;
    mbedtls_ssl_config conf;
    mbedtls_x509_crt cacert;
    mbedtls_x509_crt clicert;
    mbedtls_pk_context pkey;

    mbedtls_ssl_init(&ssl);
    mbedtls_ssl_config_init(&conf);
    mbedtls_x509_crt_init(&cacert);
    mbedtls_x509_crt_init(&clicert);
    mbedtls_pk_init(&pkey);

    int rc = init_drbg(&entropy, &ctr_drbg);
    if (rc == 0) rc = mbedtls_ssl_config_defaults(&conf, MBEDTLS_SSL_IS_CLIENT,
                                                  MBEDTLS_SSL_TRANSPORT_STREAM,
                                                  MBEDTLS_SSL_PRESET_DEFAULT);
    pin_verify_ctx vctx = { expected_server_sha256_hex, out_peer_cert_pem, max_peer_cert_pem, 0 };
    int use_pin = (expected_server_sha256_hex && expected_server_sha256_hex[0] != '\0') || !(ca_pem && ca_pem[0] != '\0');
    if (rc == 0) {
        mbedtls_ssl_conf_rng(&conf, mbedtls_ctr_drbg_random, &ctr_drbg);
        mbedtls_ssl_conf_read_timeout(&conf, (uint32_t)timeout_ms);
        if (!use_pin && ca_pem && ca_pem[0] != '\0') {
            rc = mbedtls_x509_crt_parse(&cacert, (const unsigned char *)ca_pem, strlen(ca_pem) + 1);
            if (rc == 0) {
                mbedtls_ssl_conf_ca_chain(&conf, &cacert, NULL);
                mbedtls_ssl_conf_authmode(&conf, MBEDTLS_SSL_VERIFY_REQUIRED);
            }
        } else {
            mbedtls_ssl_conf_authmode(&conf, MBEDTLS_SSL_VERIFY_REQUIRED);
            mbedtls_ssl_conf_verify(&conf, pin_verify_cb, &vctx);
        }
    }
    if (rc == 0 && client_cert_pem && client_key_pem &&
        client_cert_pem[0] != '\0' && client_key_pem[0] != '\0') {
        rc = mbedtls_x509_crt_parse(&clicert, (const unsigned char *)client_cert_pem, strlen(client_cert_pem) + 1);
        if (rc == 0) rc = mbedtls_pk_parse_key(&pkey, (const unsigned char *)client_key_pem, strlen(client_key_pem) + 1,
                                               NULL, 0, mbedtls_ctr_drbg_random, &ctr_drbg);
        if (rc == 0) rc = mbedtls_ssl_conf_own_cert(&conf, &clicert, &pkey);
    }
    if (rc == 0) rc = mbedtls_ssl_setup(&ssl, &conf);
    if (rc == 0 && !use_pin) rc = mbedtls_ssl_set_hostname(&ssl, host);
    if (rc == 0) {
        mbedtls_ssl_set_bio(&ssl, &server_fd, mbedtls_net_send, mbedtls_net_recv, mbedtls_net_recv_timeout);
        while ((rc = mbedtls_ssl_handshake(&ssl)) != 0) {
            if (rc != MBEDTLS_ERR_SSL_WANT_READ && rc != MBEDTLS_ERR_SSL_WANT_WRITE) break;
        }
    }
    if (rc == 0 && use_pin && !vctx.matched) {
        rc = -3;
    }

    size_t sent = 0;
    while (rc == 0 && sent < request_len) {
        int w = mbedtls_ssl_write(&ssl, request_bytes + sent, request_len - sent);
        if (w > 0) sent += (size_t)w;
        else if (w != MBEDTLS_ERR_SSL_WANT_READ && w != MBEDTLS_ERR_SSL_WANT_WRITE) {
            rc = w;
            break;
        }
    }

    size_t total = 0;
    while (rc == 0 && total < max_out) {
        int r = mbedtls_ssl_read(&ssl, out_buf + total, max_out - total);
        if (r > 0) {
            size_t prev = total;
            total += (size_t)r;
            if (read_until_newline) {
                if (memchr(out_buf + prev, '\n', (size_t)r) != NULL) break;
            }
        } else if (r == 0 || r == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY) {
            break;
        } else if (r == MBEDTLS_ERR_SSL_WANT_READ || r == MBEDTLS_ERR_SSL_WANT_WRITE) {
            continue;
        } else {
            if (total > 0) break;
            rc = r;
            break;
        }
    }

    if (rc == 0) {
        *out_len = total;
        mbedtls_ssl_close_notify(&ssl);
    }

    mbedtls_pk_free(&pkey);
    mbedtls_x509_crt_free(&clicert);
    mbedtls_x509_crt_free(&cacert);
    mbedtls_ssl_free(&ssl);
    mbedtls_ssl_config_free(&conf);
    mbedtls_ctr_drbg_free(&ctr_drbg);
    mbedtls_entropy_free(&entropy);
    mbedtls_net_free(&server_fd);
    return rc == 0 ? 0 : -1;
}
