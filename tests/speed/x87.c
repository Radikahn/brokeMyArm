/* A reverberation the way games of 2012 calculate it: comb and all-pass filters,
 * once with the old floating point unit (x87) and once with SSE2. Under Rosetta the
 * old one is calculated in software, with 80 bits.
 *
 * Both have to give the same sound. */
#include "speed.h"
#include <math.h>

#define RATE 48000
#define COMBS 8
#define PASSES 4
static const int comb_length[COMBS] = {1215, 1293, 1390, 1476, 1548, 1623, 1695, 1760};
static const int pass_length[PASSES] = {605, 480, 371, 245};
static float comb[COMBS][2048], comb_low[COMBS], pass[PASSES][1024];
static int comb_at[COMBS], pass_at[PASSES];

static void reset(void)
{
    memset(comb, 0, sizeof comb), memset(comb_low, 0, sizeof comb_low), memset(pass, 0, sizeof pass);
    memset(comb_at, 0, sizeof comb_at), memset(pass_at, 0, sizeof pass_at);
}

#define SSE __attribute__((noinline, target("sse2")))
#define REVERB(name, attributes, type)                                                      \
    attributes static float name(float in)                                                  \
    {                                                                                       \
        type out = 0;                                                                       \
        for (int i = 0; i < COMBS; i++) {                                                   \
            type y = comb[i][comb_at[i]];                                                   \
            comb_low[i] = (float)(y * (type)0.8 + comb_low[i] * (type)0.2);                 \
            comb[i][comb_at[i]] = (float)(in * (type)0.015 + comb_low[i] * (type)0.84);     \
            if (++comb_at[i] >= comb_length[i]) comb_at[i] = 0;                             \
            out += y;                                                                       \
        }                                                                                   \
        for (int i = 0; i < PASSES; i++) {                                                  \
            type y = pass[i][pass_at[i]];                                                   \
            pass[i][pass_at[i]] = (float)(out + y * (type)0.5);                             \
            if (++pass_at[i] >= pass_length[i]) pass_at[i] = 0;                             \
            out = y - out;                                                                  \
        }                                                                                   \
        return (float)out;                                                                  \
    }
/* long double is x87 on both kinds of processor, without any special flags. */
REVERB(old_way, __attribute__((noinline)), long double)
REVERB(new_way, SSE, double)

static double seconds_for(float (*f)(float), float *out, int samples)
{
    reset();
    double start = now();
    for (int i = 0; i < samples; i++) out[i] = f(i % 4800 < 100 ? (float)sin(i * 0.05) : 0);
    return now() - start;
}

int main(void)
{
    static float a[RATE * 4], b[RATE * 4];
    const int samples = RATE * 4;
    double slow = seconds_for(old_way, a, samples), fast = seconds_for(new_way, b, samples);
    double loudest = 0, difference = 0;
    for (int i = 0; i < samples; i++) {
        loudest = fmax(loudest, fabs(a[i]));
        difference = fmax(difference, fabs(a[i] - b[i]));
    }
    check(loudest > 0.001, "there is no sound");
    check(difference < loudest * 1e-4, "both ways have to give the same sound");
    /* Of the time there is, for one voice. */
    result("x87-per-sample", slow * 1e9 / samples, "ns");
    result("sse2-per-sample", fast * 1e9 / samples, "ns");
    result("x87-part-of-real-time", slow / 4 * 100, "percent");
    return 0;
}
