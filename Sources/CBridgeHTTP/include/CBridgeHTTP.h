#pragma once
#include <stddef.h>

// Returns zero on success, one when the supplied buffer is full, or two on transport failure.
int supvan_bridge_request(const char *url, const char *method, const char *authorization,
                          const void *body, size_t body_size, unsigned char *result,
                          size_t capacity, long timeout_ms, size_t *length, long *status);
