#ifndef LS_STICK_H
#define LS_STICK_H

#include <stdbool.h>

// Moving the location by hand, with the joystick on the screen or a game controller (#34). Plain
// C, so it can be tested on Linux.

typedef struct {
    double latitude, longitude;
    double east, north;     // m/s
    double heading;         // Degrees, where it last went.
    double moved;           // Meters since the start, which the drift of the speed depends on.
} LSStickState;

typedef struct {
    double fastest;         // m/s with the stick all the way out.
    double acceleration, deceleration;   // m/s²
    double variation;       // How far the speed drifts either way, as LSMotionVariationForLevel.
    unsigned seed;
} LSStickParams;

// One step. x is east and y north, each -1 to 1; the length says how fast.
void LSStickStep(LSStickState *state, const LSStickParams *params, double x, double y, double dt);
double LSStickSpeed(const LSStickState *state);
// Takes the slack out of a stick: nothing near its middle, all of it a little before its rim, and
// never longer than 1.
void LSStickShape(double *x, double *y);
// Whether a stick at this length (0 to 1, after LSStickShape) has just come all the way out. *out
// remembers it: a thumb trembling at the rim gets there once, until it has come back a little.
bool LSStickReachesRim(bool *out, double length);
// "north", "north-east" and so on.
const char *LSStickDirection(double heading);

#endif
