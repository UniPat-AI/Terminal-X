#ifndef NET_H
#define NET_H

int net_default_port(void);
const char *net_encode_msg(const char *msg, char *buf, int buflen);
int net_parse_header(const char *raw, char *method, char *path, int mlen, int plen);

#endif /* NET_H */
