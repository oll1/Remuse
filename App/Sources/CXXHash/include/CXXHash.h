// The few functions of xxHash (0.8.4, xxhash.com) that Remuse needs
#include <stddef.h>
#include <stdint.h>

typedef struct RemuseXXH3 RemuseXXH3;
RemuseXXH3 *_Nullable remuse_xxh3_create(void);
void remuse_xxh3_update(RemuseXXH3 *_Nonnull state, const void *_Nullable data, size_t count);
/// 128 bits in the usual order, as "xxhsum -H2" shows them
void remuse_xxh3_digest(const RemuseXXH3 *_Nonnull state, uint8_t *_Nonnull result);
void remuse_xxh3_free(RemuseXXH3 *_Nonnull state);
