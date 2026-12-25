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
