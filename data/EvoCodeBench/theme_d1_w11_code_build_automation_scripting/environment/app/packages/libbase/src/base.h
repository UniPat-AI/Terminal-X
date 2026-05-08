#ifndef BASE_H
#define BASE_H

int base_version(void);
const char *base_name(void);
unsigned long base_hash(const char *s);
int base_clamp(int value, int lo, int hi);

#endif /* BASE_H */
