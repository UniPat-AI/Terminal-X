#ifndef CRYPTO_H
#define CRYPTO_H

unsigned long crypto_sign(const char *data, const char *key);
int crypto_verify(const char *data, const char *key, unsigned long sig);
unsigned long crypto_hmac(const char *msg, const char *secret);

#endif /* CRYPTO_H */
