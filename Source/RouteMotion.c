#include "RouteMotion.h"
#include "RouteGeometry.h"
#include <math.h>
#include <stdint.h>

static const double kLSPi = 3.14159265358979323846;
// Fast enough for a recorded flight, and slow enough that "moving" never rounds to standing still.
static const double kLSMinimumSpeed = 0.1;
static const double kLSMaximumSpeed = 340.0;
// The last few centimeters before a stop are not crept through at walking pace.
static const double kLSArrivalDistance = 0.25;
static const double kLSArrivalSpeed = 0.75;

static double LSClamp(double value, double low, double high) {
    return value < low ? low : (value > high ? high : value);
}

double LSMotionTotal(const LSMotionRoute *route) {
    return route && route->cumulative && route->count >= 2 ? route->cumulative[route->count - 1] : 0.0;
}

void LSMotionReset(LSMotionState *state) {
    if (!state) return;
    *state = (LSMotionState){0};
    state->segment = 1;
}

size_t LSMotionLegAt(const LSMotionRoute *route, double covered) {
    if (!route || !route->legs || route->legCount == 0) return 0;
    size_t leg = 0;
    while (leg + 1 < route->legCount && route->legs[leg].end <= covered) leg++;
    return leg;
}

LSMotionKind LSMotionKindForKmh(double kmh) {
    if (kmh <= 7.0) return LSMotionKindWalking;
    if (kmh <= 14.0) return LSMotionKindRunning;
    return kmh <= 25.0 ? LSMotionKindCycling : LSMotionKindDriving;
}

static bool LSOnFoot(LSMotionKind kind) {
    return kind == LSMotionKindWalking || kind == LSMotionKindRunning;
}

double LSMotionVariationForLevel(int level) {
    static const double amounts[] = {0.0, 0.03, 0.06, 0.10, 0.15, 0.22};
    return amounts[level < 0 ? 0 : (level > 5 ? 5 : level)];
}

// A value from -1 to 1 for a whole number, scrambled so neighbours are unrelated (splitmix64).
static double LSLatticeValue(int64_t cell, unsigned seed) {
    uint64_t x = (uint64_t)cell * 0x9E3779B97F4A7C15u + ((uint64_t)seed + 1u) * 0xD1B54A32D192ED03u;
    x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9u;
    x = (x ^ (x >> 27)) * 0x94D049BB133111EBu;
    x ^= x >> 31;
    return (double)(x >> 11) / 4503599627370496.0 - 1.0;
}

static double LSSmoothNoise(double position, unsigned seed) {
    double cell = floor(position), t = position - cell;
    double a = LSLatticeValue((int64_t)cell, seed), b = LSLatticeValue((int64_t)cell + 1, seed);
    return a + (b - a) * t * t * (3.0 - 2.0 * t);
}

double LSMotionVariationAt(double covered, double length, unsigned seed) {
    if (!isfinite(covered)) return 0.0;
    double scale = isfinite(length) && length > 0.0 ? length : 100.0;
    // A slow drift with a quicker, smaller one on top, so it has no rhythm to notice.
    return 0.7 * LSSmoothNoise(covered / scale, seed) + 0.3 * LSSmoothNoise(covered / (scale * 0.31), seed ^ 0x5A17u);
}

void LSMotionApplyPhysics(LSMotionParams *params, LSMotionKind kind, int profile) {
    if (!params) return;
    switch (kind) {
        case LSMotionKindWalking: params->acceleration = 0.6; params->deceleration = 1.0; params->lateralAcceleration = 1.5; params->minimumCornerSpeed = 0.8; break;
        case LSMotionKindRunning: params->acceleration = 1.0; params->deceleration = 1.6; params->lateralAcceleration = 2.0; params->minimumCornerSpeed = 1.5; break;
        case LSMotionKindCycling: params->acceleration = 0.9; params->deceleration = 2.0; params->lateralAcceleration = 2.0; params->minimumCornerSpeed = 2.0; break;
        default: params->acceleration = 2.2; params->deceleration = 3.0; params->lateralAcceleration = 2.8; params->minimumCornerSpeed = 3.0; break;
    }
    // About half a minute at the kind's usual speed.
    params->variationLength = kind == LSMotionKindWalking ? 40.0 : (kind == LSMotionKindRunning ? 90.0 : (kind == LSMotionKindCycling ? 130.0 : 400.0));
    double scale = profile == 0 ? 0.6 : (profile == 2 ? 1.6 : 1.0);
    double lateral = profile == 0 ? 0.85 : (profile == 2 ? 1.2 : 1.0);
    params->acceleration *= scale;
    params->deceleration *= scale;
    params->lateralAcceleration *= lateral;
}

void LSMotionFillLegs(LSMotionLeg *legs, size_t count, const double *ends, const double *ownKmh,
                      const unsigned long *paths, LSMotionKind routeKind, int profile) {
    if (!legs || !ends || !ownKmh || !paths) return;
    for (size_t index = 0; index < count; index++) {
        bool own = isfinite(ownKmh[index]) && ownKmh[index] > 0.0;
        LSMotionLeg leg = {.end = ends[index], .cruiseSpeed = NAN};
        if (own) {
            LSMotionParams physics = {0};
            LSMotionApplyPhysics(&physics, LSMotionKindForKmh(ownKmh[index]), profile);
            leg.cruiseSpeed = ownKmh[index] / 3.6;
            leg.acceleration = physics.acceleration;
            leg.deceleration = physics.deceleration;
            leg.lateralAcceleration = physics.lateralAcceleration;
            leg.minimumCornerSpeed = physics.minimumCornerSpeed;
            leg.variationLength = physics.variationLength;
        }
        if (index + 1 < count) {
            // Getting out of the car: smooth motion comes to rest where the kind of movement
            // or the path changes, then sets off again.
            bool nextOwn = isfinite(ownKmh[index + 1]) && ownKmh[index + 1] > 0.0;
            LSMotionKind here = own ? LSMotionKindForKmh(ownKmh[index]) : routeKind;
            LSMotionKind there = nextOwn ? LSMotionKindForKmh(ownKmh[index + 1]) : routeKind;
            bool otherStreets = paths[index] != 0 && paths[index + 1] != 0 && paths[index] != paths[index + 1];
            leg.haltAtEnd = otherStreets || (here != there && !(LSOnFoot(here) && LSOnFoot(there)));
        }
        legs[index] = leg;
    }
}

static void LSAdvanceLeg(const LSMotionRoute *route, LSMotionState *state) {
    if (!route->legs) return;
    while (state->leg + 1 < route->legCount && route->legs[state->leg].end <= state->covered) state->leg++;
}

LSMotionParams LSMotionParamsForLeg(const LSMotionRoute *route, const LSMotionParams *params, size_t index) {
    LSMotionParams result = *params;
    if (!route || !route->legs || index >= route->legCount) return result;
    const LSMotionLeg *leg = &route->legs[index];
    if (isfinite(leg->cruiseSpeed) && leg->cruiseSpeed > 0.0) result.cruiseSpeed = leg->cruiseSpeed;
    if (leg->acceleration > 0.0) result.acceleration = leg->acceleration;
    if (leg->deceleration > 0.0) result.deceleration = leg->deceleration;
    if (leg->lateralAcceleration > 0.0) result.lateralAcceleration = leg->lateralAcceleration;
    if (leg->minimumCornerSpeed > 0.0) result.minimumCornerSpeed = leg->minimumCornerSpeed;
    if (leg->variationLength > 0.0) result.variationLength = leg->variationLength;
    result.followsLimits = leg->followsLimits;
    if (leg->trafficScale > 0.0) result.trafficScale = leg->trafficScale;
    return result;
}

// What a leg aims for on a section of road, before the drift. leg are the leg's own params.
static double LSSectionSpeed(const LSMotionRoute *route, const LSMotionParams *leg, size_t section) {
    double speed = isfinite(leg->cruiseSpeed) ? leg->cruiseSpeed : kLSMinimumSpeed;
    if (leg->followsLimits && section < route->limitCount) {
        double road = route->limitSpeed[section];
        if (isfinite(road) && road > 0.0) speed = road;
        // Also where the speed of the road is not known: who drives fast does so everywhere.
        if (leg->limitFactor > 0.0) speed *= leg->limitFactor;
    }
    if (leg->trafficScale > 0.0 && isfinite(leg->trafficScale)) speed *= leg->trafficScale;
    return LSClamp(speed, kLSMinimumSpeed, kLSMaximumSpeed);
}

// The most to go at a distance along the path. There are only ever a few slow parts.
static double LSSlowSpeed(const LSMotionRoute *route, double covered) {
    for (size_t index = 0; index < route->slowCount; index++) {
        if (covered < route->slowStart[index]) break;
        if (covered < route->slowEnd[index] && route->slowSpeed[index] > 0.0) return route->slowSpeed[index];
    }
    return INFINITY;
}

static void LSAdvanceLimit(const LSMotionRoute *route, LSMotionState *state) {
    while (state->limit + 1 < route->limitCount && route->limitEnd[state->limit] <= state->covered) state->limit++;
}

void LSMotionResync(const LSMotionRoute *route, LSMotionState *state) {
    if (!route || !state) return;
    state->limit = 0;
    LSAdvanceLimit(route, state);
    state->nextHalt = 0;
    while (state->nextHalt < route->haltCount && route->haltDistance[state->nextHalt] <= state->covered + 1e-6) state->nextHalt++;
}

void LSMotionSeek(const LSMotionRoute *route, LSMotionState *state, double covered) {
    if (!state) return;
    LSMotionReset(state);
    double total = LSMotionTotal(route);
    if (!(total > 0.0) || !isfinite(covered)) { state->finished = !(total > 0.0); return; }
    state->covered = LSClamp(covered, 0.0, total);
    while (state->segment + 1 < route->count && route->cumulative[state->segment] <= state->covered) state->segment++;
    while (state->nextStop < route->stopCount && route->stopDistance[state->nextStop] <= state->covered) state->nextStop++;
    LSAdvanceLeg(route, state);
    LSMotionResync(route, state);
    state->finished = state->covered >= total;
}

double LSMotionDwellForStop(const LSMotionRoute *route, const LSMotionParams *params, size_t index) {
    if (!route || !params || index >= route->stopCount) return 0.0;
    double dwell = route->stopDwell ? route->stopDwell[index] : -1.0;
    if (!isfinite(dwell)) return 0.0;
    double own = dwell < 0.0 && route->stopWait ? route->stopWait[index] : -1.0;
    if (isfinite(own) && own >= 0.0) return own;
    if (dwell < 0.0) return isfinite(params->defaultDwell) && params->defaultDwell > 0.0 ? params->defaultDwell : 0.0;
    if (!params->useRecordedPace) return 0.0;
    double multiplier = isfinite(params->paceMultiplier) && params->paceMultiplier > 0.0 ? params->paceMultiplier : 1.0;
    return dwell / multiplier;
}

double LSMotionCruise(const LSMotionRoute *route, const LSMotionParams *params, const LSMotionState *state) {
    LSMotionParams leg = LSMotionParamsForLeg(route, params, state->leg);
    double cruise = LSSectionSpeed(route, &leg, state->limit), slow = LSSlowSpeed(route, state->covered);
    if (!params->useRecordedPace && params->variation > 0.0) {
        double amount = fmin(params->variation, 0.5), drift = LSMotionVariationAt(state->covered, leg.variationLength, params->variationSeed);
        cruise *= 1.0 + amount * drift;
        // Creeping varies as well, but never above what is the most there.
        slow *= 1.0 - amount * (0.5 - 0.5 * drift);
    }
    cruise = fmin(cruise, slow);
    if (params->useRecordedPace && route->recordedSpeed && route->count >= 2) {
        size_t index = state->segment < route->count ? state->segment : route->count - 1;
        if (index == 0) index = 1;
        double recorded = route->recordedSpeed[index];
        double multiplier = isfinite(params->paceMultiplier) && params->paceMultiplier > 0.0 ? params->paceMultiplier : 1.0;
        if (isfinite(recorded) && recorded > 0.0) cruise = recorded * multiplier;
    }
    return LSClamp(cruise, kLSMinimumSpeed, kLSMaximumSpeed);
}

// The highest speed from which every upcoming stop, turn, change of mode, slower leg and
// the destination can still be met by braking at the configured rate. params are the
// current leg's (LSMotionParamsForLeg); base are the route's, which other legs start from.
static double LSBrakingLimit(const LSMotionRoute *route, const LSMotionParams *base, const LSMotionParams *params,
                             const LSMotionState *state, double cruise) {
    double braking = params->deceleration > 0.0 ? params->deceleration : 1.0;
    // From the current speed too: it can be above cruise just after entering a slower leg.
    double fastest = fmax(cruise, state->speed);
    double horizon = fastest * fastest / (2.0 * braking) + 5.0;
    double limit = INFINITY;
    if (route->legs) {
        for (size_t index = state->leg; index + 1 < route->legCount; index++) {
            double distance = route->legs[index].end - state->covered;
            if (distance > horizon) break;
            if (distance < 0.0) continue;
            if (route->legs[index].haltAtEnd) {
                limit = fmin(limit, sqrt(2.0 * braking * distance));
                break;
            }
            if (params->useRecordedPace) continue;
            // A slower leg is reached at its own speed instead of being braked into.
            LSMotionParams nextLeg = LSMotionParamsForLeg(route, base, index + 1);
            size_t section = state->limit;
            while (section + 1 < route->limitCount && route->limitEnd[section] <= route->legs[index].end) section++;
            double next = LSSectionSpeed(route, &nextLeg, section);
            if (next < cruise) limit = fmin(limit, sqrt(next * next + 2.0 * braking * distance));
        }
    }
    if (params->followsLimits && !params->useRecordedPace) {
        // Slower road ahead on this leg: down to its speed where it begins, not after it.
        double legEnd = route->legs && state->leg + 1 < route->legCount ? route->legs[state->leg].end : INFINITY;
        for (size_t section = state->limit; section + 1 < route->limitCount; section++) {
            double distance = route->limitEnd[section] - state->covered;
            if (distance > horizon || route->limitEnd[section] >= legEnd) break;
            if (distance < 0.0) continue;
            double next = LSSectionSpeed(route, params, section + 1);
            if (next < cruise) limit = fmin(limit, sqrt(next * next + 2.0 * braking * distance));
        }
    }
    for (size_t index = 0; index < route->slowCount && !params->useRecordedPace; index++) {
        double distance = route->slowStart[index] - state->covered, next = route->slowSpeed[index];
        if (distance > horizon) break;
        if (distance < 0.0 || !(next > 0.0) || next >= cruise) continue;
        limit = fmin(limit, sqrt(next * next + 2.0 * braking * distance));
    }
    for (size_t index = state->nextHalt; index < route->haltCount; index++) {
        double distance = route->haltDistance[index] - state->covered;
        if (distance > horizon) break;
        if (distance < 0.0 || !(route->haltWait[index] > 0.0)) continue;
        limit = fmin(limit, sqrt(2.0 * braking * distance));
        break;
    }
    double toEnd = LSMotionTotal(route) - state->covered;
    if (toEnd <= horizon) limit = fmin(limit, sqrt(2.0 * braking * fmax(0.0, toEnd)));
    for (size_t index = state->nextStop; index < route->stopCount; index++) {
        double distance = route->stopDistance[index] - state->covered;
        if (distance > horizon) break;
        if (distance < 0.0 || LSMotionDwellForStop(route, params, index) <= 0.0) continue;
        limit = fmin(limit, sqrt(2.0 * braking * distance));
        break;
    }
    if (route->cornerRadius && params->lateralAcceleration > 0.0) {
        for (size_t index = state->segment; index < route->count; index++) {
            double distance = route->cumulative[index] - state->covered;
            if (distance > horizon) break;
            double radius = route->cornerRadius[index];
            if (distance < 0.0 || !isfinite(radius) || radius <= 0.0) continue;
            double corner = fmax(params->minimumCornerSpeed, sqrt(params->lateralAcceleration * radius));
            if (corner >= cruise) continue;
            limit = fmin(limit, sqrt(corner * corner + 2.0 * braking * distance));
        }
    }
    return limit;
}

double LSMotionStep(const LSMotionRoute *route, const LSMotionParams *params, LSMotionState *state, double dt) {
    if (!route || !params || !state || state->finished || route->count < 2 || !isfinite(dt) || dt <= 0.0) return 0.0;
    double total = LSMotionTotal(route);
    if (!(total > 0.0)) { state->finished = true; return 0.0; }
    double substep = params->substep > 0.0 ? params->substep : 0.1;
    double remaining = dt;
    unsigned guard = 0;
    while (remaining > 1e-9 && !state->finished && guard++ < 200000) {
        if (state->dwelling) {
            double used = fmin(remaining, state->dwellRemaining);
            state->dwellRemaining -= used;
            remaining -= used;
            state->speed = 0.0;
            if (state->dwellRemaining <= 1e-9) {
                state->dwelling = false;
                state->dwellRemaining = 0.0;
                state->nextStop++;
            }
            continue;
        }
        if (state->halted) {
            double used = fmin(remaining, state->haltRemaining);
            state->haltRemaining -= used;
            remaining -= used;
            state->speed = 0.0;
            if (state->haltRemaining <= 1e-9) {
                state->halted = false;
                state->haltRemaining = 0.0;
            }
            continue;
        }
        // Passing a stop with no wait leaves it behind.
        while (state->nextStop < route->stopCount && route->stopDistance[state->nextStop] < state->covered - 1e-9) state->nextStop++;
        while (state->nextHalt < route->haltCount && (route->haltDistance[state->nextHalt] < state->covered - 1e-9 ||
               (!(route->haltWait[state->nextHalt] > 0.0) && route->haltDistance[state->nextHalt] <= state->covered))) state->nextHalt++;
        LSAdvanceLeg(route, state);
        LSAdvanceLimit(route, state);
        LSMotionParams leg = LSMotionParamsForLeg(route, params, state->leg);
        double acceleration = leg.acceleration > 0.0 ? leg.acceleration : 1.0;
        double deceleration = leg.deceleration > 0.0 ? leg.deceleration : 1.0;
        // A drifting speed is followed in small steps too, or a long step would miss the drift.
        bool drifting = params->variation > 0.0 && !params->useRecordedPace;
        double step = params->smooth || drifting ? fmin(remaining, substep) : remaining;
        double cruise = LSMotionCruise(route, params, state);
        if (params->smooth) {
            double limit = LSBrakingLimit(route, params, &leg, state, cruise);
            double target = fmin(cruise, limit);
            if (state->speed < target) {
                state->speed = fmin(target, state->speed + acceleration * step);
            } else if (state->speed > target) {
                // Stops and turns are met firmly; a lower cruise speed is eased into.
                double rate = limit < cruise ? 2.5 * deceleration : deceleration;
                state->speed = fmax(target, state->speed - rate * step);
            }
        } else {
            state->speed = cruise;
        }
        double next = state->covered + state->speed * step;
        if (!params->smooth && params->useRecordedPace && state->speed > 0.0) {
            // Recorded pace changes per segment; end the step where the segment ends.
            double segmentEnd = route->cumulative[state->segment < route->count ? state->segment : route->count - 1];
            if (segmentEnd > state->covered && next > segmentEnd) {
                step = (segmentEnd - state->covered) / state->speed;
                next = segmentEnd;
            }
        }
        if (!params->smooth && leg.followsLimits && state->speed > 0.0 && state->limit + 1 < route->limitCount) {
            // The next section of road can have another speed; end the step where this one ends.
            double sectionEnd = route->limitEnd[state->limit];
            if (sectionEnd > state->covered && next > sectionEnd) {
                step = (sectionEnd - state->covered) / state->speed;
                next = sectionEnd;
            }
        }
        if (!params->smooth && state->speed > 0.0) {
            // Slow parts begin and end on the spot as well.
            for (size_t index = 0; index < route->slowCount; index++) {
                double edge = route->slowStart[index] > state->covered ? route->slowStart[index] : route->slowEnd[index];
                if (edge <= state->covered || next <= edge) continue;
                step = (edge - state->covered) / state->speed;
                next = edge;
            }
        }
        bool halted = false;
        if (route->legs && state->leg + 1 < route->legCount) {
            double legEnd = route->legs[state->leg].end;
            if (!params->smooth && state->speed > 0.0) {
                // The next leg can play at another speed; end the step where this one ends.
                if (legEnd > state->covered && next > legEnd) {
                    step = (legEnd - state->covered) / state->speed;
                    next = legEnd;
                }
            } else if (params->smooth && route->legs[state->leg].haltAtEnd &&
                       (next >= legEnd - 1e-9 || (legEnd - next < kLSArrivalDistance && state->speed < kLSArrivalSpeed))) {
                next = legEnd;
                halted = true;
            }
        }
        bool arrivedAtStop = false;
        double dwell = 0.0;
        while (state->nextStop < route->stopCount) {
            double stopAt = route->stopDistance[state->nextStop];
            dwell = LSMotionDwellForStop(route, params, state->nextStop);
            if (next >= stopAt - 1e-9) {
                // One without a wait is passed, and the next can be within the same step.
                if (!(dwell > 0.0)) { state->nextStop++; continue; }
                if (!params->smooth && state->speed > 0.0) step = fmax(0.0, (stopAt - state->covered) / state->speed);
                next = stopAt;
                arrivedAtStop = true;
            } else if (params->smooth && dwell > 0.0 && stopAt - next < kLSArrivalDistance && state->speed < kLSArrivalSpeed) {
                next = stopAt;
                arrivedAtStop = true;
            }
            break;
        }
        // A red light, a stop sign or a gate before that stop holds the car up first.
        bool heldUp = false;
        double wait = 0.0;
        for (size_t index = state->nextHalt; index < route->haltCount; index++) {
            double haltAt = route->haltDistance[index];
            if (haltAt > next + kLSArrivalDistance) break;
            wait = route->haltWait[index];
            if (!(wait > 0.0) || !isfinite(wait)) continue;
            bool there = next >= haltAt - 1e-9 || (params->smooth && haltAt - next < kLSArrivalDistance && state->speed < kLSArrivalSpeed);
            if (!there || (arrivedAtStop && haltAt > next)) break;
            if (!params->smooth && state->speed > 0.0) step = fmax(0.0, (haltAt - state->covered) / state->speed);
            next = fmax(haltAt, state->covered);
            arrivedAtStop = false;
            halted = false;
            heldUp = true;
            state->nextHalt = index + 1;
            break;
        }
        bool arrivedAtEnd = false;
        if (next >= total - 1e-9 || (params->smooth && total - next < kLSArrivalDistance && state->speed < kLSArrivalSpeed)) {
            if (!params->smooth && state->speed > 0.0 && next > total) step = fmax(0.0, (total - state->covered) / state->speed);
            next = total;
            arrivedAtEnd = true;
        }
        state->covered = next;
        remaining -= step;
        while (state->segment + 1 < route->count && route->cumulative[state->segment] <= state->covered) state->segment++;
        LSAdvanceLeg(route, state);
        LSAdvanceLimit(route, state);
        if (arrivedAtEnd) {
            state->finished = true;
            state->speed = 0.0;
        } else if (heldUp) {
            state->halted = true;
            state->haltRemaining = wait;
            state->speed = 0.0;
        } else if (arrivedAtStop) {
            state->dwelling = true;
            state->dwellRemaining = dwell;
            state->speed = 0.0;
        } else if (halted) {
            // At rest where the mode changes; the next leg starts from standing.
            state->speed = 0.0;
        }
    }
    return dt - fmax(0.0, remaining);
}

void LSMotionFillHalts(double *waits, size_t count, const double *distances, const int *kinds, unsigned seed) {
    if (!waits || !distances || !kinds) return;
    for (size_t index = 0; index < count; index++) {
        // By place, not by number, so the waits stay when other lights are added or left out.
        int64_t place = (int64_t)llround(distances[index]);
        double chance = LSLatticeValue(place, seed ^ 0x11C7u) * 0.5 + 0.5, share = LSLatticeValue(place, seed ^ 0x7A3Du) * 0.5 + 0.5;
        switch (kinds[index]) {
            // Nearly half are red on the way, for a few seconds up to most of a minute.
            case LSMotionHaltLight: waits[index] = chance < 0.45 ? 4.0 + 41.0 * share : 0.0; break;
            case LSMotionHaltStopSign: waits[index] = 1.5 + 3.0 * share; break;
            case LSMotionHaltGate: waits[index] = 30.0 + 45.0 * share; break;
            case LSMotionHaltSpeaker:
            case LSMotionHaltWindow: waits[index] = 60.0 + 60.0 * share; break;
            default: waits[index] = 0.0; break;
        }
    }
}

double LSMotionTimeBetween(const LSMotionRoute *route, const LSMotionParams *params, double from, double to, double limit, double *waited) {
    if (waited) *waited = 0.0;
    if (!route || !params || !(to > from) || LSMotionTotal(route) <= 0.0) return NAN;
    LSMotionState state;
    LSMotionSeek(route, &state, from);
    double elapsed = 0.0, end = fmin(to, LSMotionTotal(route)) - 0.5;
    while (!state.finished && state.covered < end) {
        bool standing = state.dwelling || state.halted;
        double used = LSMotionStep(route, params, &state, 0.5);
        if (used <= 0.0) return NAN;
        elapsed += used;
        if (waited && standing) *waited += used;
        if (elapsed > limit) return NAN;
    }
    return elapsed;
}

double LSMotionTrafficScale(const LSMotionRoute *route, const LSMotionParams *params, double from, double to,
                            double seconds, double low, double high) {
    if (!params || !(seconds > 0.0) || !isfinite(seconds)) return 1.0;
    LSMotionParams trial = *params;
    double scale = 1.0;
    // Driving time goes roughly with one over the speed, so a few corrections land on it.
    for (int round = 0; round < 6; round++) {
        trial.trafficScale = scale;
        double waited = 0.0, taken = LSMotionTimeBetween(route, &trial, from, to, 40.0 * 86400.0, &waited);
        if (!isfinite(taken)) return 1.0;
        if (fabs(taken - seconds) <= fmax(1.0, seconds * 0.005)) break;
        double driving = taken - waited, wanted = seconds - waited;
        if (!(driving > 0.0)) break;
        double next = LSClamp(wanted > 1.0 ? scale * driving / wanted : high, low, high);
        if (fabs(next - scale) < 1e-4) break;
        scale = next;
    }
    return scale;
}

double LSMotionEstimateDuration(const LSMotionRoute *route, const LSMotionParams *params, double dt, double limit) {
    if (!route || !params || LSMotionTotal(route) <= 0.0) return NAN;
    if (!(dt > 0.0) || !isfinite(dt)) dt = 1.0;
    LSMotionState state;
    LSMotionReset(&state);
    double elapsed = 0.0;
    while (!state.finished) {
        double used = LSMotionStep(route, params, &state, dt);
        elapsed += used;
        if (used <= 0.0 || elapsed > limit) return NAN;
    }
    return elapsed;
}

void LSRouteCornerRadii(const double *latitude, const double *longitude, const double *cumulative,
                        size_t count, double window, double *radiusOut) {
    if (!radiusOut) return;
    for (size_t index = 0; index < count; index++) radiusOut[index] = INFINITY;
    if (!latitude || !longitude || !cumulative || count < 3 || !(window > 0.0)) return;
    size_t back = 0, ahead = 1;
    for (size_t index = 1; index + 1 < count; index++) {
        while (back + 1 < index && cumulative[index] - cumulative[back + 1] >= window) back++;
        if (ahead <= index) ahead = index + 1;
        while (ahead + 1 < count && cumulative[ahead] - cumulative[index] < window) ahead++;
        double before = cumulative[index] - cumulative[back];
        double after = cumulative[ahead] - cumulative[index];
        if (before < 1.0 || after < 1.0) continue;
        LSRouteCoordinate a = {latitude[back], longitude[back]};
        LSRouteCoordinate b = {latitude[index], longitude[index]};
        LSRouteCoordinate c = {latitude[ahead], longitude[ahead]};
        double incoming = LSRouteBearing(a, b), outgoing = LSRouteBearing(b, c);
        if (!isfinite(incoming) || !isfinite(outgoing)) continue;
        double turn = fabs(fmod(outgoing - incoming + 540.0, 360.0) - 180.0);
        if (turn < 12.0) continue;
        radiusOut[index] = (before + after) / (turn * kLSPi / 180.0);
    }
}
