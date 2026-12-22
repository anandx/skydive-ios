#import "SkydiveAudio.h"
#include "TrojanWire.h"
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

// Served by the current paired screenshot loop.
uint64_t skydive_launch_begin(uint32_t target);
uint64_t skydive_launch_begin_named(const uint8_t *name, size_t length);
int32_t skydive_launch_poll(uint64_t request, bool clear);
bool skydive_launch_available(void);
int32_t skydive_launch_ms(uint64_t request, bool service);
void skydive_watch_launch(uint64_t request, void (*callback)(uint64_t));
bool skydive_track_key(uint64_t request, void (*callback)(uint64_t, bool));
void skydive_cancel_key(uint64_t request);
