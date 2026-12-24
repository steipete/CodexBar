#pragma once

#include <stddef.h>

typedef struct CBZstdReader CBZstdReader;
CBZstdReader *CBZstdCreate(void);
void CBZstdFree(CBZstdReader *reader);
int CBZstdReset(CBZstdReader *reader, int fd);
// Returns bytes written, zero at verified EOF, -1 for invalid data, -2 for an I/O failure.
int CBZstdRead(CBZstdReader *reader, void *buffer, size_t capacity);
