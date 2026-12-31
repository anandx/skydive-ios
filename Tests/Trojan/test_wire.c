#include "TrojanWire.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

#define CHAT "CONNECT chatgpt.com:443 HTTP/1.1\r\n"
#define AUTH "CONNECT auth.openai.com:443 HTTP/1.1\r\n"
#define BASIC "Proxy-Authorization: Basic dTpw\r\n"
#define END "\r\n"

static int parse(const char *text) {
    return sky_connect_target((const uint8_t *)text, strlen(text), "dTpw");
}

static void fragments(const char *message, int target) {
    for (size_t i = 0; i < strlen(message); i++) {
        assert(sky_connect_target((const uint8_t *)message, i, "dTpw") == SKY_MORE);
    }
    assert(parse(message) == target);
}

static void check_header(int target, const char *host) {
    // SHA-224("abc"), a public test vector. The production digest is computed by CommonCrypto.
    const uint8_t digest[] = {
        0x23,0x09,0x7d,0x22,0x34,0x05,0xd8,0x22,0x86,0x42,0xa4,0x77,0xbd,0xa2,
        0x55,0xb3,0x2a,0xad,0xbc,0xe4,0xbd,0xa0,0xb3,0xf7,0xe3,0x6c,0x9d,0xa7
    };
    const char *expected = "23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7\r\n\x01\x03";
    uint8_t buf[96] = {0};
    size_t length = 65 + strlen(host);
    assert(sky_trojan_header(target, digest, 28, buf, length - 1) == 0);
    assert(sky_trojan_header(target, digest, 27, buf, sizeof buf) == 0);
    assert(sky_trojan_header(99, digest, 28, buf, sizeof buf) == 0);
    assert(sky_trojan_header(target, digest, 28, buf, length) == length);
    assert(!memcmp(buf, expected, 60));
    assert(buf[60] == strlen(host));
    assert(!memcmp(buf + 61, host, strlen(host)));
    assert(!memcmp(buf + length - 4, "\x01\xbb\r\n", 4));
    assert(!buf[length]);
}

int main(void) {
    assert(sky_connect_target(NULL, 1, "abc") == SKY_REJECT);
    assert(sky_connect_target(NULL, 0, NULL) == SKY_REJECT);
    assert(sky_connect_target(NULL, 0, "") == SKY_REJECT);
    fragments(CHAT "Host: chatgpt.com:443\r\n" BASIC END, SKY_CHAT);
    fragments(AUTH BASIC "Content-Length: 0\r\n" END, SKY_AUTH);
    fragments(CHAT END, SKY_CHALLENGE);
    assert(parse(CHAT "proxy-authorization: basic dTpw\r\n" END) == SKY_CHAT);
    assert(parse(CHAT "Proxy-Authorization: Basic dTpx\r\n" END) == SKY_REJECT);
    assert(parse(CHAT BASIC BASIC END) == SKY_REJECT);
    assert(parse(CHAT BASIC END "extra") == SKY_REJECT);
    assert(parse(CHAT BASIC END AUTH BASIC END) == SKY_REJECT);
    assert(parse(CHAT "Proxy-Authorization : Basic dTpw\r\n" END) == SKY_REJECT);
    assert(parse(CHAT "Proxy-Authorization: Basic dTpwX\r\n" END) == SKY_REJECT);
    assert(parse(CHAT BASIC "Content-Length: 1\r\n" END) == SKY_REJECT);
    assert(parse(CHAT BASIC "Transfer-Encoding: chunked\r\n" END) == SKY_REJECT);
    assert(parse("CONNECT chatgpt.com.invalid:443 HTTP/1.1\r\n" BASIC END) == SKY_REJECT);
    assert(parse("CONNECT chatgpt.com:80 HTTP/1.1\r\n" BASIC END) == SKY_REJECT);
    assert(parse("CONNECT 10.7.0.1:443 HTTP/1.1\r\n" BASIC END) == SKY_REJECT);
    assert(parse("CONNECT api.openai.com:443 HTTP/1.1\r\n" BASIC END) == SKY_REJECT);
    assert(parse("GET / HTTP/1.1\r\n" BASIC END) == SKY_REJECT);
    assert(parse(CHAT "bad\nheader\r\n" BASIC END) == SKY_REJECT);
    uint8_t huge[8193];
    memset(huge, 'x', sizeof huge);
    assert(sky_connect_target(huge, sizeof huge, "abc") == SKY_REJECT);
    assert(sky_connect_target(huge, 8192, "abc") == SKY_REJECT);
    const char prefix[] = CHAT BASIC "X-Padding: ";
    const char suffix[] = "\r\n" END;
    memcpy(huge, prefix, sizeof prefix - 1);
    memcpy(huge + 8192 - (sizeof suffix - 1), suffix, sizeof suffix - 1);
    assert(sky_connect_target(huge, 8191, "dTpw") == SKY_MORE);
    assert(sky_connect_target(huge, 8192, "dTpw") == SKY_CHAT);
    assert(sky_connect_target(huge, sizeof huge, "dTpw") == SKY_REJECT);
    check_header(SKY_CHAT, "chatgpt.com");
    check_header(SKY_AUTH, "auth.openai.com");
    puts("Trojan wire: fragmented CONNECT, authorization, allowlist, bounds and both destination frames passed.");
    return 0;
}
