#ifndef STORE_H
#define STORE_H

#define STORE_MAX_ENTRIES 256
#define STORE_KEY_LEN     64
#define STORE_VAL_LEN     256

typedef struct {
    char key[STORE_KEY_LEN];
    char value[STORE_VAL_LEN];
    int  occupied;
} store_entry_t;

typedef struct {
    store_entry_t entries[STORE_MAX_ENTRIES];
    int count;
} store_t;

void store_init(store_t *s);
int  store_put(store_t *s, const char *key, const char *value);
const char *store_get(store_t *s, const char *key);
int  store_delete(store_t *s, const char *key);
int  store_count(store_t *s);

#endif /* STORE_H */
