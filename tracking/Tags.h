#pragma once
#include "Vision.h"
#include <stdint.h>
void *tags_create(void);
void tags_free(void *state);
void tags_pattern(int tag, uint8_t *pattern);
int tags_find(void *state, uint8_t *bgra, int width, int height, int stride, int rotated, double *out);
