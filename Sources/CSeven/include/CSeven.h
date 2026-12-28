#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct Seven Seven;
typedef int (*SevenFile)(void *context, uint32_t index);
typedef bool (*SevenCancel)(void);

Seven *sevenCreate(const char *executable, const char *password, SevenCancel cancelled);
void sevenFree(Seven *seven);
bool sevenAdd(Seven *seven, const char *path, uint64_t size, bool directory);
bool sevenWrite(Seven *seven, int fd, bool hideNames, SevenFile source, void *context);

bool sevenOpen(Seven *seven, int fd);
// The volume callback stays valid for the lifetime of this session.
bool sevenOpenVolumes(Seven *seven, const uint64_t *sizes, uint32_t count, SevenFile volume, void *context);
bool sevenHidden(Seven *seven);
uint32_t sevenCount(Seven *seven);
bool sevenItem(Seven *seven, uint32_t index, const char **path, uint64_t *size,
               bool *directory, bool *encrypted, uint32_t *crc);
bool sevenExtract(Seven *seven, const uint32_t *indices, uint32_t count, SevenFile target, void *context);

#ifdef __cplusplus
}
#endif
