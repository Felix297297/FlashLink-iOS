#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Inject direct mbedtls_gcm fast-paths into moonlight-common-c PlatformCrypto.c.

In mbedTLS 3.6.x, mbedtls_cipher_auth_decrypt_ext enforces strict output buffer capacity
checks against *outputDataLength, whereas several moonlight-common-c callers (such as
RtspConnection.c decryptRtspMessage) pass an uninitialized local int for outputDataLength
(OpenSSL EVP_DecryptUpdate treats it as output-only). Using mbedtls_gcm_crypt_and_tag and
mbedtls_gcm_auth_decrypt directly avoids reading *outputDataLength before writing it.
"""

import re
import sys
from pathlib import Path

ENCRYPT_FASTPATH = """
    if (algorithm == ALGORITHM_AES_GCM) {
        mbedtls_gcm_context gcm;
        mbedtls_gcm_init(&gcm);
        int rc = mbedtls_gcm_setkey(&gcm, MBEDTLS_CIPHER_ID_AES, key, (unsigned int)(keyLength * 8));
        if (rc == 0) {
            rc = mbedtls_gcm_crypt_and_tag(&gcm, MBEDTLS_GCM_ENCRYPT,
                                           (size_t)inputDataLength,
                                           iv, (size_t)ivLength,
                                           NULL, 0,
                                           inputData, outputData,
                                           (size_t)tagLength, tag);
        }
        mbedtls_gcm_free(&gcm);
        if (rc == 0 && outputDataLength != NULL) {
            *outputDataLength = inputDataLength;
        }
        return rc == 0;
    }
"""

DECRYPT_FASTPATH = """
    if (algorithm == ALGORITHM_AES_GCM) {
        mbedtls_gcm_context gcm;
        mbedtls_gcm_init(&gcm);
        int rc = mbedtls_gcm_setkey(&gcm, MBEDTLS_CIPHER_ID_AES, key, (unsigned int)(keyLength * 8));
        if (rc == 0) {
            rc = mbedtls_gcm_auth_decrypt(&gcm,
                                          (size_t)inputDataLength,
                                          iv, (size_t)ivLength,
                                          NULL, 0,
                                          tag, (size_t)tagLength,
                                          inputData, outputData);
        }
        mbedtls_gcm_free(&gcm);
        if (rc == 0 && outputDataLength != NULL) {
            *outputDataLength = inputDataLength;
        }
        return rc == 0;
    }
    if (algorithm == ALGORITHM_AES_CBC && (flags & CIPHER_FLAG_RESET_IV) && (flags & CIPHER_FLAG_FINISH)) {
        if (inputDataLength <= 0 || (inputDataLength % 16) != 0 || ivLength < 16) {
            return false;
        }
        mbedtls_aes_context aes;
        mbedtls_aes_init(&aes);
        unsigned char ivCopy[16];
        memcpy(ivCopy, iv, 16);
        int rc = mbedtls_aes_setkey_dec(&aes, key, (unsigned int)(keyLength * 8));
        if (rc == 0) {
            rc = mbedtls_aes_crypt_cbc(&aes, MBEDTLS_AES_DECRYPT, (size_t)inputDataLength, ivCopy, inputData, outputData);
        }
        mbedtls_aes_free(&aes);
        if (rc != 0) {
            return false;
        }
        int outLen = inputDataLength;
        unsigned char pad = outputData[outLen - 1];
        int validPkcs7 = (pad >= 1 && pad <= 16 && pad <= outLen);
        if (validPkcs7) {
            for (int i = 0; i < pad; i++) {
                if (outputData[outLen - 1 - i] != pad) {
                    validPkcs7 = 0;
                    break;
                }
            }
        }
        if (flags & CIPHER_FLAG_PAD_TO_BLOCK_SIZE) {
            if (!validPkcs7) {
                return false;
            }
            outLen -= pad;
        } else if (validPkcs7) {
            // Sunshine always PKCS#7 pads AES-CBC audio packets (OpenSSL unpads by default on EVP_DecryptFinal)
            outLen -= pad;
        }
        if (outputDataLength != NULL) {
            *outputDataLength = outLen;
        }
        return true;
    }
"""


def inject_after_signature(src: str, func_name: str, snippet: str) -> str:
    pattern = re.compile(r"\bbool\s+" + re.escape(func_name) + r"\s*\([^)]*\)\s*\{", re.MULTILINE | re.DOTALL)
    match = pattern.search(src)
    if not match:
        raise RuntimeError(f"Could not locate {func_name} in PlatformCrypto.c")
    pos = match.end()
    return src[:pos] + snippet + src[pos:]


def main() -> int:
    if len(sys.argv) != 2:
        print("Usage: patch_platform_crypto.py <path/to/PlatformCrypto.c>", file=sys.stderr)
        return 1
    target = Path(sys.argv[1])
    src = target.read_text(encoding="utf-8")
    if "mbedtls_gcm_auth_decrypt" in src:
        print("PlatformCrypto.c already patched.")
        return 0
    src = "#include <mbedtls/gcm.h>\n#include <mbedtls/aes.h>\n" + src
    src = inject_after_signature(src, "PltEncryptMessage", ENCRYPT_FASTPATH)
    src = inject_after_signature(src, "PltDecryptMessage", DECRYPT_FASTPATH)
    target.write_text(src, encoding="utf-8")
    print("Patched PlatformCrypto.c with direct mbedtls_gcm AES-GCM handlers.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
