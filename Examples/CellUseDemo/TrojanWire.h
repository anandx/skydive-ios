#ifndef SKY_TROJAN_WIRE_H
#define SKY_TROJAN_WIRE_H
#include <stddef.h>
#include <stdint.h>

// Only the two returned target IDs can be encoded in an outbound request.
enum { SKY_MORE = 0, SKY_CHAT = 1, SKY_AUTH = 2, SKY_CHALLENGE = -1, SKY_REJECT = -2 };
int sky_connect_target(const uint8_t *bytes, size_t count, const char *expected_basic);
size_t sky_trojan_header(int target, const uint8_t *digest, size_t digest_size,
                         uint8_t *out, size_t capacity);
#endif
