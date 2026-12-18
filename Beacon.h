#pragma once
#include <openssl/evp.h>

// MiBeacon v5 uses a 12-byte nonce, a one-byte AAD and a four-byte tag.
// OpenSSL verifies the tag during the final CCM update. Never use failed output.
static inline int open_beacon(const unsigned char *key, const unsigned char *nonce,
                              const unsigned char *payload, int size, const unsigned char *tag,
                              unsigned char *out) {
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    unsigned char aad = 0x11;
    int n = 0;
    if (!ctx) return 0;
    int valid = EVP_DecryptInit_ex(ctx, EVP_aes_128_ccm(), NULL, NULL, NULL) == 1
        && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_CCM_SET_IVLEN, 12, NULL) == 1
        && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_CCM_SET_TAG, 4, (void *)tag) == 1
        && EVP_DecryptInit_ex(ctx, NULL, NULL, key, nonce) == 1
        && EVP_DecryptUpdate(ctx, NULL, &n, NULL, size) == 1
        && EVP_DecryptUpdate(ctx, NULL, &n, &aad, 1) == 1
        && EVP_DecryptUpdate(ctx, out, &n, payload, size) == 1
        && n == size;
    EVP_CIPHER_CTX_free(ctx);
    return valid;
}
