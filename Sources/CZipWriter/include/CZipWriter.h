#pragma once
#include <stdbool.h>
#include <stdint.h>

void *mzCreateZIP(const char *path);
int mzBeginEntry(void *zip, const char *path, int64_t size, bool directory, bool encrypted, const char *password);
int mzWriteBytes(void *zip, const void *bytes, uint32_t count);
int mzEndEntry(void *zip);
int mzFinishZIP(void *zip);
