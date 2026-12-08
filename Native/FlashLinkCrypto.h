// SPDX-License-Identifier: GPL-3.0-only
#ifndef FLASHLINK_CRYPTO_H
#define FLASHLINK_CRYPTO_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Initialize mbedTLS & PSA crypto once at app startup. Returns 0 on success.
int fl_crypto_init(void);

/// Load existing RSA-2048 client cert/key PEM files or generate and persist them.
/// Writes 64-char lowercase SHA-256 hex fingerprint (plus NUL) to out_fp_hex (min 65 bytes).
int fl_crypto_ensure_identity(const char *cert_pem_path, const char *key_pem_path, char *out_fp_hex);

/// Compute 64-char lowercase SHA-256 hex fingerprint of a PEM certificate string.
int fl_crypto_cert_sha256_pem(const char *cert_pem, char *out_fp_hex);

/// Extract DER bytes of a PEM certificate. Returns 0 on success.
int fl_crypto_cert_pem_to_der(const char *cert_pem, uint8_t *out_der, size_t max_der, size_t *out_len);

/// Sign arbitrary bytes with RSA-2048 SHA-256 (PKCS#1 v1.5) using client private key PEM string.
int fl_crypto_rsa_sign_sha256(const char *key_pem, const uint8_t *data, size_t data_len,
                              uint8_t *out_sig, size_t max_sig, size_t *out_sig_len);

/// Verify RSA SHA-256 signature against a PEM X.509 certificate. Returns 0 if valid.
int fl_crypto_rsa_verify_sha256(const char *cert_pem, const uint8_t *data, size_t data_len,
                                const uint8_t *sig, size_t sig_len);

/// Extract X.509 certificate signature bytes (raw ASN.1 BIT STRING payload).
int fl_crypto_cert_signature(const char *cert_pem, uint8_t *out_sig, size_t max_sig, size_t *out_len);

/// Derive Moonlight Gen7+ AES-128 key = SHA256(salt16 || pin_bytes)[0..16].
void fl_moonlight_derive_aes_key(const uint8_t *salt16, const char *pin_utf8, uint8_t *out_key16);

/// AES-128-ECB encrypt/decrypt (len must be a multiple of 16). Returns 0 on success.
int fl_aes_ecb_encrypt(const uint8_t *key16, const uint8_t *in_bytes, uint8_t *out_bytes, size_t len);
int fl_aes_ecb_decrypt(const uint8_t *key16, const uint8_t *in_bytes, uint8_t *out_bytes, size_t len);

/// SHA-256 digest of input buffer.
void fl_sha256(const uint8_t *data, size_t len, uint8_t *out32);

/// Connect via TCP + TLS (optionally mTLS with client_cert_pem/client_key_pem),
/// pin either expected_server_sha256_hex (64 hex chars) or ca_pem (if expected_server_sha256_hex is NULL),
/// send request_bytes, and read response into out_buf.
/// If read_until_newline != 0, stops right after first '\n'. Otherwise reads until EOF or HTTP response completion.
/// Also optionally copies leaf peer cert PEM (NUL-terminated) into out_peer_cert_pem.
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
                    size_t max_peer_cert_pem);

#ifdef __cplusplus
}
#endif

#endif // FLASHLINK_CRYPTO_H
