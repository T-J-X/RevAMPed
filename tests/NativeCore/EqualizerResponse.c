/* Cross-check the response of the actual rounded sections. This independent
 * calculation uses cos(theta) directly and multiplies power ratios in long
 * double. The render check separately measures samples from REVEQProcess. */
#include "AudioDSP.h"
#include <float.h>
#include <math.h>
#include <stdio.h>

static const double centers[] = {31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};

static double referenceDB(const REVEQConfiguration *configuration, double frequency) {
    const long double angle = 2 * acosl(-1) * frequency / configuration->sampleRate;
    const long double sine = sinl(angle), cosine = cosl(angle);
    const long double gain = configuration->linearGain;
    long double power = gain * gain;
    for (unsigned j = 0; j < REVEQBandCount; ++j) {
        const REVEQBiquad c = configuration->bands[j];
        const long double nr = ((long double)c.b0 + c.b2) * cosine + c.b1;
        const long double ni = ((long double)c.b0 - c.b2) * sine;
        const long double dr = (1.0L + c.a2) * cosine + c.a1;
        const long double di = (1.0L - c.a2) * sine;
        power *= (nr * nr + ni * ni) / (dr * dr + di * di);
    }
    return (double)(10 * log10l(power));
}

static bool checkPoint(const REVEQConfiguration *configuration, double frequency,
                       double *largestDifference, double *highestDB) {
    const double measured = REVEQResponseDB(configuration, frequency);
    const double reference = referenceDB(configuration, frequency);
    if (!isfinite(measured) || !isfinite(reference)) return false;
    *largestDifference = fmax(*largestDifference, fabs(reference - measured));
    *highestDB = fmax(*highestDB, reference);
    return fabs(reference - measured) <= 0.001 && reference <= -0.99;
}

int main(void) {
    const double rates[] = {
        8000, 8000.01, 8000.1, 8001, 8005, 8100, 8250, 11025, 12000,
        16000, 16000.02, 16000.1, 16001, 16080, 17000, 22050, 24000,
        32000, 32000.04, 32000.1, 32001, 32075, 33000, 44100, 48000,
        88200, 96000, 176400, 192000, 352800, 384000, 705600, 768000
    };
    double highestDB = -INFINITY, largestDifference = 0, neutralError = 0;
    unsigned configurations = 0, probes = 0, neutral = 0;
    if (REVEQBandIsActive(48000, REVEQBandCount) || REVEQBandIsActive(NAN, 0) ||
        REVEQBandIsActive(INFINITY, 0) || REVEQBandIsActive(7999, 0) || REVEQBandIsActive(768001, 0))
        return 1;

    // A matching manual cut must not trigger an additional automatic dB.
    // Check the first sixteen representable rates above the active boundary.
    for (unsigned band = 7; band < REVEQBandCount; ++band) {
        const double center = centers[band];
        double rate = 2 * center / (1 - 0x1p-20);
        if (REVEQBandIsActive(nextafter(rate, 0), band)) return 1;
        for (unsigned i = 0; i < 16; ++i) {
            rate = nextafter(rate, INFINITY);
            if (!REVEQBandIsActive(rate, band)) return 1;
            double gains[REVEQBandCount] = {0};
            gains[band] = 12;
            REVEQConfiguration c;
            REVEQMakeConfiguration(rate, gains, -12, true, true, &c);
            const double response = REVEQResponseDB(&c, center);
            if (c.headroomDB != 0 || !isfinite(response) || fabs(response) > 0.001) return 1;
            neutralError = fmax(neutralError, fabs(response));
            ++neutral;
        }
    }

    for (unsigned i = 0; i < sizeof rates / sizeof rates[0]; ++i) {
        const double rate = rates[i], nyquist = rate / 2;
        for (unsigned t = 0; t < 5; ++t) {
            double gains[REVEQBandCount];
            for (unsigned j = 0; j < REVEQBandCount; ++j) {
                const double direction = (j + t) % 2 ? -1 : 1;
                const double magnitude = t < 3 ? 12 : ((j * 17 + t * 7) % 115 + 2) / 10.0;
                gains[j] = t == 0 ? 12 : direction * magnitude;
            }
            REVEQConfiguration c;
            REVEQMakeConfiguration(rate, gains, 0, true, true, &c);
            // Logarithmic samples across the band plus a second sweep
            // concentrated within 100 Hz of the upper endpoint.
            for (unsigned n = 0; n < 3000; ++n) {
                const double f = n < 2000 ? 0.125 * pow(8 * nyquist, (n + 0.5) / 2000)
                                          : nyquist - pow(10, -8 + 10.0 * (n - 2000) / 1000);
                if (!checkPoint(&c, f, &largestDifference, &highestDB)) {
                    fprintf(stderr, "Response mismatch at %.12g Hz, rate %.12g, profile %u\n", f, rate, t);
                    return 1;
                }
                ++probes;
            }
            for (unsigned j = 0; j < REVEQBandCount; ++j) {
                const REVEQBiquad b = c.bands[j];
                if (!(fabs(b.a2) < 1 && (1 - fabs(b.a1)) + b.a2 > 0)) return 1;
                if (centers[j] >= nyquist) continue;
                if (!checkPoint(&c, centers[j], &largestDifference, &highestDB)) return 1;
                ++probes;
            }
            ++configurations;
        }
    }
    if (configurations != 165 || probes != 496505 || neutral != 48) return 1;
    printf("PASS EQ profiles=%u comparisons=%u neutral_trims=%u precision_bits=%d "
           "max_deviation_dB=%.12g max_response_dB=%.12g max_trim_error_dB=%.12g\n",
           configurations, probes, neutral, LDBL_MANT_DIG, largestDifference, highestDB, neutralError);
    return 0;
}
