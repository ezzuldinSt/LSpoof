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

// The speed slider. A position runs from 0 to 1, with the presets as notches at even distances
// and most of the way between them kept for the speeds people move at.
enum { LSSpeedNotchCount = 5 };
double LSSpeedOfNotch(int notch);          // km/h: walk, jog, run, bike, drive
double LSSpeedPosition(double kmh);
// The speed at a position, in km/h: a notch when it is close to one, a round value of the shown
// unit otherwise. The notches hold on a little.
double LSSpeedAtPosition(double position, bool miles);
// The notch a speed is on, or -1.
int LSSpeedNotch(double kmh);
// Whether a drag from one speed to the next reached or passed a notch.
bool LSSpeedMeetsNotch(double from, double to);

#endif
