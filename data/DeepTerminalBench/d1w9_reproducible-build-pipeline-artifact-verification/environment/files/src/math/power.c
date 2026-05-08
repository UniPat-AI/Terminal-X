#include "math/ops.h"
#include <math.h>

double power(double base, int exponent) {
    if (exponent < 0 || exponent > MAX_EXPONENT) {
        return 0.0;
    }
    double result = 1.0;
    for (int i = 0; i < exponent; i++) {
        result *= base;
    }
    return result;
}

double circle_area(double radius) {
    return PI * radius * radius;
}
