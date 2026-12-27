#include "LSSpeed.h"
#include <math.h>
#include <stddef.h>

static const double kLSKmPerMile = 1.609344;

double LSSpeedShown(double kmh, bool miles) { return miles ? kmh / kLSKmPerMile : kmh; }
double LSSpeedFromShown(double value, bool miles) { return miles ? value * kLSKmPerMile : value; }
double LSSpeedShownMinimum(bool miles) { (void)miles; return 1.0; }
double LSSpeedShownMaximum(bool miles) { return miles ? 310.0 : 500.0; }

double LSNextSpeedKmh(double kmh, int direction, bool miles) {
    // Small steps at walking pace, bigger ones at driving speeds.
    static const double metric[] = {1, 2, 3, 4, 5, 6, 8, 10, 12, 15, 20, 25, 30, 35, 40, 45, 50, 60, 70, 80, 90, 100,
                                    110, 120, 130, 150, 175, 200, 250, 300, 400, 500};
    static const double imperial[] = {1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 15, 20, 25, 30, 35, 40, 45, 50, 55, 60, 65, 70, 75, 80,
                                      90, 100, 120, 150, 200, 250, 310};
    const double *steps = miles ? imperial : metric;
    size_t count = miles ? sizeof imperial / sizeof *imperial : sizeof metric / sizeof *metric;
    if (!isfinite(kmh) || direction == 0) return kmh;
    double shown = LSSpeedShown(kmh, miles);
    // 80 km/h reads as 50 mph; stepping it to exactly 50 would look like nothing happened. Speeds
    // show one decimal below 10 and none above.
    double same = shown < 10 ? 0.05 : 0.5;
    if (direction > 0) {
        for (size_t i = 0; i < count; i++) if (steps[i] > shown + same) return LSSpeedFromShown(steps[i], miles);
        return kmh;
    }
    for (size_t i = count; i > 0; i--) if (steps[i - 1] < shown - same) return LSSpeedFromShown(steps[i - 1], miles);
    return kmh;
}

// km/h and where it is on the slider. Straight lines in between.
static const double kLSScale[][2] = {{1, 0}, {5, 0.12}, {8, 0.26}, {12, 0.40}, {15, 0.54}, {20, 0.60}, {50, 0.72}, {130, 0.90}, {500, 1}};
static const int kLSScaleCount = sizeof kLSScale / sizeof *kLSScale;
static const double kLSNotches[LSSpeedNotchCount] = {5, 8, 12, 15, 50};
static const double kLSNotchHold = 0.01;

static double LSAlongScale(double value, int from, int to) {
    if (value <= kLSScale[0][from]) return kLSScale[0][to];
    for (int i = 1; i < kLSScaleCount; i++) {
        const double *low = kLSScale[i - 1], *high = kLSScale[i];
        if (value <= high[from]) return low[to] + (value - low[from]) / (high[from] - low[from]) * (high[to] - low[to]);
    }
    return kLSScale[kLSScaleCount - 1][to];
}

double LSSpeedOfNotch(int notch) { return notch >= 0 && notch < LSSpeedNotchCount ? kLSNotches[notch] : NAN; }
double LSSpeedPosition(double kmh) { return isfinite(kmh) ? LSAlongScale(kmh, 0, 1) : 0; }

int LSSpeedNotch(double kmh) {
    for (int notch = 0; notch < LSSpeedNotchCount; notch++) if (fabs(kmh - LSSpeedOfNotch(notch)) < 0.01) return notch;
    return -1;
}

double LSSpeedAtPosition(double position, bool miles) {
    if (!isfinite(position)) position = 0;
    for (int notch = 0; notch < LSSpeedNotchCount; notch++) {
        if (fabs(position - LSSpeedPosition(kLSNotches[notch])) <= kLSNotchHold) return LSSpeedOfNotch(notch);
    }
    if (position >= 0.999) return LSSpeedFromShown(LSSpeedShownMaximum(miles), miles); // 310 mph is not on a step of 50.
    double shown = LSSpeedShown(LSAlongScale(position, 1, 0), miles);
    double step = shown < 9.75 ? 0.5 : (shown < 19.5 ? 1 : (shown < 97.5 ? 5 : (shown < 195 ? 10 : 50)));
    shown = round(shown / step) * step;
    shown = fmax(LSSpeedShownMinimum(miles), fmin(LSSpeedShownMaximum(miles), shown));
    // 5 mph and the jog's 8 km/h read the same, so they are the same. And no value is rounded past a
    // notch: just under a bike's 9.3 mph comes no 9.5.
    double same = shown < 10 ? 0.05 : 0.5;
    for (int notch = 0; notch < LSSpeedNotchCount; notch++) {
        double preset = LSSpeedShown(LSSpeedOfNotch(notch), miles);
        if (fabs(preset - shown) < same || (position < LSSpeedPosition(kLSNotches[notch])) != (shown < preset)) return LSSpeedOfNotch(notch);
    }
    return LSSpeedFromShown(shown, miles);
}

bool LSSpeedMeetsNotch(double from, double to) {
    if (!isfinite(from) || !isfinite(to) || fabs(from - to) < 0.01) return false;
    if (LSSpeedNotch(to) >= 0) return true;
    for (int notch = 0; notch < LSSpeedNotchCount; notch++) {
        double kmh = LSSpeedOfNotch(notch);
        if (LSSpeedNotch(from) != notch && (from < kmh) != (to < kmh)) return true;
    }
    return false;
}
