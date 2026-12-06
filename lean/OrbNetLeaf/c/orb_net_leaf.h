#ifndef ORB_NET_LEAF_H
#define ORB_NET_LEAF_H
#include <openssl/ssl.h>
#include <pthread.h>

typedef struct { pthread_mutex_t mu; SSL_CTX *ctx; SSL *ssl; int fd; } onl_tls_t;

#endif
