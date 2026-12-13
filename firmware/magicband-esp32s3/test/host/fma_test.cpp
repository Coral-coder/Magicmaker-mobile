// Checks mb::detail::fmaExact against the C library's fmaf on random and edge inputs.
#include <math.h>
#include <stdio.h>
#include <random>
#include "../../band_engine.h"
int main() {
    std::mt19937_64 g(12345);
    long bad = 0, n = 0;
    auto check = [&](float a, float b, float c) {
        float x = mb::detail::fmaExact(a, b, c), y = fmaf(b, c, a);
        n++;
        if (!(x == y || (isnan(x) && isnan(y))) || (x == 0 && y == 0 && signbit(x) != signbit(y))) {
            if (++bad < 10) printf("fma(%a,%a,%a): %a vs %a\n", a, b, c, x, y);
        }
    };
    for (int i = 0; i < 2000000; i++) {
        uint32_t u[3];
        for (auto& v : u) v = (uint32_t)g();
        float f[3];
        for (int k = 0; k < 3; k++) f[k] = mb::detail::bitsToFloat(u[k]);
        check(f[0], f[1], f[2]);
        // band-like values: small integers and unit fractions
        float a = (float)(g() % 256), b = (float)((int)(g() % 511) - 255), c = (float)(g() % 100000) / 100000.0f;
        check(a, b, c);
    }
    printf("fmaExact: %ld/%ld match fmaf\n", n - bad, n);
    return bad == 0 ? 0 : 1;
}
