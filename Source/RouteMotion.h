#ifndef LS_ROUTE_MOTION_H
#define LS_ROUTE_MOTION_H

#include <stdbool.h>
#include <stddef.h>

// Pure motion model for route playback. The live simulator and the time estimates
// (ETA, "finish in", GPX/TCX/FIT export) all advance the same state with this code.

// One leg of a planned route: From to the first stop, stop to stop, or the last stop to To.
// A leg can play at its own speed and with its own physics, e.g. a walk between two drives.
typedef struct {
    double end;                  // Meters along the path where the leg ends, not decreasing.
                                 // The last leg runs to the end of the path whatever this says.
    double cruiseSpeed;          // m/s. Zero, negative or NaN plays the leg at params->cruiseSpeed.
    double acceleration;         // m/s^2. This and the three below: zero or less uses params.
    double deceleration;
    double lateralAcceleration;
    double minimumCornerSpeed;
    bool haltAtEnd;              // Smooth motion comes to rest at the end, e.g. where the mode changes.
    double variationLength;      // Meters, see LSMotionParams. Zero or less uses params.
    bool followsLimits;          // Plays at the speed of the road (LSMotionRoute.limitSpeed) where it is known.
    double trafficScale;         // Share of its speed that traffic leaves. Zero or less uses params.
} LSMotionLeg;

// Something that can hold a car up on the road, but is no stop of the trip.
// The last two belong to a drive-thru, where every car stops.
typedef enum { LSMotionHaltLight = 0, LSMotionHaltStopSign = 1, LSMotionHaltGate = 2, LSMotionHaltSpeaker = 3, LSMotionHaltWindow = 4 } LSMotionHaltKind;

typedef struct {
    const double *cumulative;     // Meters from the start, increasing; cumulative[0] == 0.
    const double *cornerRadius;   // Meters per point, INFINITY where the path is straight. May be NULL.
    const double *recordedSpeed;  // m/s of the segment ending at each point (index 0 unused). May be NULL.
    size_t count;
    const double *stopDistance;   // Meters along the path, increasing, inside (0, total).
    const double *stopDwell;      // Seconds per stop. Negative: a planned stop that uses defaultDwell.
                                  // Zero or more: a pause found in a recording, used with recorded pace only.
    size_t stopCount;
    const LSMotionLeg *legs;      // In order along the path. May be NULL: the whole path plays with params.
    size_t legCount;
    const double *stopWait;       // Seconds a planned stop waits instead of defaultDwell; negative or
                                  // NAN where it has no wait of its own. May be NULL.
    const double *limitEnd;       // Sections of road, in order: meters along the path where each ends.
    const double *limitSpeed;     // m/s on each section; zero, negative or NAN where it is not known.
    size_t limitCount;            // The last section runs to the end of the path. 0: nothing known.
    const double *haltDistance;   // Lights, stop signs and gates: meters along the path, not decreasing.
    const double *haltWait;       // Seconds to wait at each; 0 drives through, as at a green light.
    size_t haltCount;
    const double *slowStart;      // Parts crept through, such as the ramps of a garage, in order and
    const double *slowEnd;        // without overlaps: meters along the path.
    const double *slowSpeed;      // The most to go there, m/s, whatever the leg's speed.
    size_t slowCount;
} LSMotionRoute;

typedef struct {
    double cruiseSpeed;          // m/s when not following recorded pace.
    double paceMultiplier;       // Scales recorded pace, e.g. 2 plays a recording twice as fast.
    bool useRecordedPace;
    bool smooth;                 // Accelerate, brake before stops, slow down for turns.
    double acceleration;         // m/s^2
    double deceleration;         // m/s^2, positive.
    double lateralAcceleration;  // m/s^2 allowed in turns.
    double minimumCornerSpeed;   // m/s
    double defaultDwell;         // Seconds to wait at planned stops; 0 drives through.
    double substep;              // Largest integration step in seconds; 0 means 0.1.
    double variation;            // How far the speed drifts around cruise, as a share of it (0.06 is
                                 // 6 % either way). 0 keeps it exact. Not used with recorded pace.
    double variationLength;      // Meters over which the drift changes noticeably; 0 means 100.
    unsigned variationSeed;      // Picks the pattern. The drift depends only on the distance and the
                                 // seed, so estimates, exports and a resumed route all agree.
    bool followsLimits;          // See LSMotionLeg; for a path without legs.
    double limitFactor;          // Times the speed on legs that follow the limits, e.g. 1.1 for 10 % over. Zero or less means 1.
    double trafficScale;         // See LSMotionLeg. Zero or less means 1: a free road.
} LSMotionParams;

typedef struct {
    double covered;          // Meters along the path.
    double speed;            // m/s right now.
    size_t segment;          // First point index whose cumulative distance is beyond covered.
    size_t nextStop;
    size_t leg;              // Leg the position is on; at a leg's end it is already on the next one.
    double dwellRemaining;
    bool dwelling;
    bool finished;
    size_t limit;            // Section of road the position is on.
    size_t nextHalt;         // The first light, sign or gate not reached yet.
    double haltRemaining;    // Seconds left at the one before nextHalt, while halted.
    bool halted;
} LSMotionState;

double LSMotionTotal(const LSMotionRoute *route);
void LSMotionReset(LSMotionState *state);
// Places the state at a distance, e.g. after the route was paused and replaced.
void LSMotionSeek(const LSMotionRoute *route, LSMotionState *state, double covered);
// Finds the position's section and next halt again after those arrays changed under a moving state.
void LSMotionResync(const LSMotionRoute *route, LSMotionState *state);
// Advances by dt seconds and returns the time used, which is less than dt only on arrival.
double LSMotionStep(const LSMotionRoute *route, const LSMotionParams *params, LSMotionState *state, double dt);
double LSMotionDwellForStop(const LSMotionRoute *route, const LSMotionParams *params, size_t index);
// Speed the route aims for at the current position, before braking limits.
double LSMotionCruise(const LSMotionRoute *route, const LSMotionParams *params, const LSMotionState *state);
// The params that apply on a leg: its own speed and physics where it has them.
LSMotionParams LSMotionParamsForLeg(const LSMotionRoute *route, const LSMotionParams *params, size_t leg);

// The drift for a level from 0 (exact) to 5 (loose), as LSMotionParams.variation.
double LSMotionVariationForLevel(int level);
// The drift pattern at a distance, from -1 to 1. Smooth, and the same for the same arguments.
double LSMotionVariationAt(double covered, double length, unsigned seed);

// How a kind of movement speeds up, brakes and takes turns.
typedef enum { LSMotionKindWalking = 0, LSMotionKindCycling = 1, LSMotionKindDriving = 2, LSMotionKindRunning = 3 } LSMotionKind;
// The kind a speed moves like: up to 7 km/h walking, up to 14 km/h running, up to 25 km/h
// cycling, faster driving.
LSMotionKind LSMotionKindForKmh(double kmh);
// Sets acceleration, deceleration, lateralAcceleration, minimumCornerSpeed and variationLength
// for a kind. profile: 0 gentle, 1 normal, 2 sporty.
void LSMotionApplyPhysics(LSMotionParams *params, LSMotionKind kind, int profile);
// Fills one LSMotionLeg per leg from where it ends (meters), its own speed (km/h, or NAN to
// play at the route speed, which moves like routeKind) and its path (any value that tells
// paths apart, e.g. a transport type; 0 for a leg that follows no streets). A leg with its own
// speed gets that kind's physics. A leg halts at its end where the next leg moves like another
// kind (walking and running on is one movement) or follows other streets.
void LSMotionFillLegs(LSMotionLeg *legs, size_t count, const double *ends, const double *ownKmh,
                      const unsigned long *paths, LSMotionKind routeKind, int profile);
// Index of the leg at a distance along the path (the next leg from its first meter on).
size_t LSMotionLegAt(const LSMotionRoute *route, double covered);
// The seconds each light, sign and gate holds the car up on the run a seed stands for: some
// lights are red and some green, a stop sign takes a moment, a gate has to open, ordering and
// paying take a minute or two each. The same place waits the same time for the same seed.
void LSMotionFillHalts(double *waits, size_t count, const double *distances, const int *kinds, unsigned seed);
// Seconds from standing at `from` to reaching `to` (meters), waits on the way included and
// their sum in *waited (may be NULL). NAN past `limit` seconds.
double LSMotionTimeBetween(const LSMotionRoute *route, const LSMotionParams *params, double from, double to, double limit, double *waited);
// The trafficScale at which that takes `seconds`, within `low` and `high`. The waits stay as
// they are; only the driving slows down.
double LSMotionTrafficScale(const LSMotionRoute *route, const LSMotionParams *params, double from, double to,
                            double seconds, double low, double high);
// Seconds from the start to the end, or NAN if it would take longer than `limit` seconds.
double LSMotionEstimateDuration(const LSMotionRoute *route, const LSMotionParams *params, double dt, double limit);

// Turn radius at each point from the heading change across a window of `window` meters
// on either side. Straight points get INFINITY.
void LSRouteCornerRadii(const double *latitude, const double *longitude, const double *cumulative,
                        size_t count, double window, double *radiusOut);

#endif
