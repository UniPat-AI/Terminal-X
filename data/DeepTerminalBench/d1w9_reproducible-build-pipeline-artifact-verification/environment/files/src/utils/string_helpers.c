#include "utils/helpers.h"
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

char *str_reverse(const char *s) {
    size_t len = strlen(s);
    char *result = malloc(len + 1);
    if (!result) return NULL;
    for (size_t i = 0; i < len; i++) {
        result[i] = s[len - 1 - i];
    }
    result[len] = '\0';
    return result;
}

char *str_to_upper(const char *s) {
    size_t len = strlen(s);
    char *result = malloc(len + 1);
    if (!result) return NULL;
    for (size_t i = 0; i < len; i++) {
        result[i] = toupper((unsigned char)s[i]);
    }
    result[len] = '\0';
    return result;
}

size_t str_count_char(const char *s, char c) {
    size_t count = 0;
    while (*s) {
        if (*s == c) count++;
        s++;
    }
    return count;
}
