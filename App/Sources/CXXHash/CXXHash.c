#define XXH_INLINE_ALL
#include "xxhash.h"
#include "CXXHash.h"

RemuseXXH3 *remuse_xxh3_create(void) {
    XXH3_state_t *state = XXH3_createState();
    if (state) XXH3_128bits_reset(state);
    return (RemuseXXH3 *)state;
}
void remuse_xxh3_update(RemuseXXH3 *state, const void *data, size_t count) { XXH3_128bits_update((XXH3_state_t *)state, data, count); }
void remuse_xxh3_digest(const RemuseXXH3 *state, uint8_t *result) {
    XXH128_canonical_t c;
    XXH128_canonicalFromHash(&c, XXH3_128bits_digest((const XXH3_state_t *)state));
    memcpy(result, c.digest, 16);
}
void remuse_xxh3_free(RemuseXXH3 *state) { XXH3_freeState((XXH3_state_t *)state); }
