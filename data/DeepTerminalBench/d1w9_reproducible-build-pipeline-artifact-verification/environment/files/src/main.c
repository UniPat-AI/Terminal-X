#include <stdio.h>
#include <stdlib.h>
#include "math/ops.h"
#include "utils/helpers.h"
#include "utils/pool.h"

int main(int argc, char *argv[]) {
    printf("MathUtils v1.2.0\n");
    printf("Build date: %s %s\n", __DATE__, __TIME__);

    /* Math operations */
    printf("add(3, 4) = %d\n", add(3, 4));
    printf("multiply(5, 6) = %d\n", multiply(5, 6));
    printf("power(2.0, 10) = %.1f\n", power(2.0, 10));
    printf("circle_area(5.0) = %.4f\n", circle_area(5.0));

    /* String operations */
    char *rev = str_reverse("hello");
    printf("reverse(\"hello\") = \"%s\"\n", rev);
    free(rev);

    char *upper = str_to_upper("hello world");
    printf("upper(\"hello world\") = \"%s\"\n", upper);
    free(upper);

    printf("count_char(\"banana\", 'a') = %zu\n", str_count_char("banana", 'a'));

    /* Memory pool */
    MemoryPool *pool = pool_create(1024);
    if (pool) {
        void *p1 = pool_alloc(pool, 128);
        void *p2 = pool_alloc(pool, 256);
        printf("Pool: allocated %p and %p\n", p1, p2);
        pool_reset(pool);
        pool_destroy(pool);
    }

    return 0;
}
