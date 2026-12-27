#include "LSStick.h"
#include "RouteMotion.h"
#include <math.h>

static const double kLSPi = 3.14159265358979323846;
static const double kLSMetersPerDegree = 111194.9;
static const double kLSDeadZone = 0.14, kLSFullZone = 0.96;

double LSStickSpeed(const LSStickState *state) { return state ? hypot(state->east, state->north) : 0.0; }

void LSStickShape(double *x, double *y) {
    double length = hypot(*x, *y);
    if (!(length > kLSDeadZone)) { *x = 0.0; *y = 0.0; return; }
    double wanted = fmin(1.0, (length - kLSDeadZone) / (kLSFullZone - kLSDeadZone));
    *x *= wanted / length;
    *y *= wanted / length;
}

bool LSStickReachesRim(bool *out, double length) {
    if (length < 0.9 || !isfinite(length)) *out = false;
    if (!(length >= 0.999) || *out) return false;
    *out = true;
    return true;
}

void LSStickStep(LSStickState *state, const LSStickParams *params, double x, double y, double dt) {
    if (!state || !params || !(dt > 0.0) || !isfinite(dt)) return;
    dt = fmin(dt, 1.0);
    if (!isfinite(x) || !isfinite(y)) { x = 0.0; y = 0.0; }
    double length = hypot(x, y);
    if (length > 1.0) { x /= length; y /= length; length = 1.0; }
    double fastest = params->fastest > 0.0 && isfinite(params->fastest) ? params->fastest : 0.0;
    // A person's pace drifts, also with the stick held still.
    if (params->variation > 0.0 && length > 0.0) {
        fastest *= 1.0 + params->variation * LSMotionVariationAt(state->moved, fmax(20.0, fastest * 12.0), params->seed);
    }
    double toEast = x * fastest - state->east, toNorth = y * fastest - state->north, change = hypot(toEast, toNorth);
    bool slower = length * fastest < LSStickSpeed(state);
    double most = (slower ? params->deceleration : params->acceleration) * dt;
    if (change <= most || !(change > 0.0)) {
        state->east += toEast;
        state->north += toNorth;
    } else {
        state->east += toEast * most / change;
        state->north += toNorth * most / change;
    }
    double speed = LSStickSpeed(state);
    if (length == 0.0 && speed < 0.05) { state->east = 0.0; state->north = 0.0; return; }
    if (speed > 0.15) {
        double heading = atan2(state->east, state->north) * 180.0 / kLSPi;
        state->heading = heading < 0.0 ? heading + 360.0 : heading;
    }
    state->moved += speed * dt;
    // Short steps, so flat ground does. The poles are out of reach.
    double latitude = state->latitude + state->north * dt / kLSMetersPerDegree;
    // Held beyond 85 degrees, it goes no further, and does not jump back either.
    double limit = fmax(85.0, fabs(state->latitude));
    state->latitude = fmax(-limit, fmin(limit, latitude));
    double across = fmax(1.0, kLSMetersPerDegree * cos(state->latitude * kLSPi / 180.0));
    state->longitude = remainder(state->longitude + state->east * dt / across, 360.0);
}

const char *LSStickDirection(double heading) {
    static const char *const names[] = {"north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"};
    double turn = fmod(heading, 360.0);
    if (!isfinite(turn)) return names[0];
    if (turn < 0.0) turn += 360.0;
    return names[(int)floor(turn / 45.0 + 0.5) % 8];
}
