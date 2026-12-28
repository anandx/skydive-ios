#include "TrojanWire.h"
#include <string.h>

static int equal_ci(const uint8_t *p, size_t n, const char *s) {
    if (strlen(s) != n) return 0;
    for (size_t i = 0; i < n; ++i) {
        unsigned c = p[i];
        if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
        if (c != (unsigned char)s[i]) return 0;
    }
    return 1;
}

// Reject ambiguous requests, bodies and pipelining. No client-supplied destination
// or HTTP header is copied into the upstream connection.
int sky_connect_target(const uint8_t *p, size_t n, const char *token) {
    if (!token || !*token || n > 8192 || (!p && n)) return SKY_REJECT;
    if (n < 4) return SKY_MORE;
    size_t pos = 0;
    int target = SKY_MORE, authorized = 0;
    while (pos < n) {
        size_t begin = pos;
        while (pos < n && p[pos] != '\r') {
            if (p[pos] < 32 || p[pos] > 126) return SKY_REJECT;
            ++pos;
        }
        if (pos + 1 >= n) return n == 8192 ? SKY_REJECT : SKY_MORE;
        if (p[pos + 1] != '\n') return SKY_REJECT;
        size_t end = pos;
        pos += 2;
        if (begin == 0) {
            if (equal_ci(p, end, "connect chatgpt.com:443 http/1.1")) target = SKY_CHAT;
            else if (equal_ci(p, end, "connect auth.openai.com:443 http/1.1")) target = SKY_AUTH;
            else return SKY_REJECT;
            continue;
        }
        if (begin == end) {
            if (pos != n) return SKY_REJECT;
            return authorized ? target : SKY_CHALLENGE;
        }
        size_t k = begin;
        while (k < end && p[k] != ':') {
            if (p[k] == ' ') return SKY_REJECT;
            ++k;
        }
        if (k == end || k == begin) return SKY_REJECT;
        size_t v = k + 1;
        while (v < end && p[v] == ' ') ++v;
        if (equal_ci(p + begin, k - begin, "transfer-encoding")) return SKY_REJECT;
        if (equal_ci(p + begin, k - begin, "content-length") &&
            !(end - v == 1 && p[v] == '0')) return SKY_REJECT;
        if (!equal_ci(p + begin, k - begin, "proxy-authorization")) continue;
        if (authorized || end - v < 6 || !equal_ci(p + v, 6, "basic ")) return SKY_REJECT;
        v += 6;
        if (end - v != strlen(token)) return SKY_REJECT;
        unsigned mismatch = 0;
        for (size_t j = 0; j < end - v; ++j) mismatch |= p[v+j] ^ (uint8_t)token[j];
        if (mismatch) return SKY_REJECT;
        authorized = 1;
    }
    return n == 8192 ? SKY_REJECT : SKY_MORE;
}

size_t sky_trojan_header(int target, const uint8_t *digest, size_t digest_size,
                         uint8_t *out, size_t capacity) {
    static const char hex[] = "0123456789abcdef";
    const char *host = target == SKY_CHAT ? "chatgpt.com" : target == SKY_AUTH ? "auth.openai.com" : NULL;
    if (!host || !digest || digest_size != 28 || !out) return 0;
    size_t len = strlen(host);
    if (capacity < 65 + len) return 0;
    size_t i = 0;
    for (size_t j = 0; j < digest_size; ++j) {
        out[i++] = (uint8_t)hex[digest[j] >> 4];
        out[i++] = (uint8_t)hex[digest[j] & 15];
    }
    out[i++] = 13; out[i++] = 10;
    out[i++] = 1; out[i++] = 3; // TCP CONNECT, domain name
    out[i++] = (uint8_t)len;
    memcpy(out + i, host, len);
    i += len;
    out[i++] = 1; out[i++] = 187; // 443, network byte order
    out[i++] = 13; out[i++] = 10;
    return i;
}
