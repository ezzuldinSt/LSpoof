#ifndef LS_SPEED_H
#define LS_SPEED_H

#include <stdbool.h>

// Speeds are kept in km/h everywhere (routes, files, backups). These turn them into what is
// shown and typed, in km/h or in miles per hour.
double LSSpeedShown(double kmh, bool miles);
double LSSpeedFromShown(double value, bool miles);
// The limits of a typed speed, in the shown unit: whole numbers within 1 to 500 km/h.
double LSSpeedShownMinimum(bool miles);
double LSSpeedShownMaximum(bool miles);
// The next speed Slower (direction < 0) or Faster steps to, in km/h, on round values of the
// shown unit. Returns kmh itself when it cannot go further.
double LSNextSpeedKmh(double kmh, int direction, bool miles);

#endif
