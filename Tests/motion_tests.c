// Host tests for the route motion model. Run with Tests/run.sh.
#include "../Source/RouteMotion.h"
#include "../Source/RouteGeometry.h"
#include "../Source/LSSpeed.h"
#include "../Source/LSLineArrows.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static int failures = 0, checks = 0;
#define CHECK(cond, ...) do { checks++; if (!(cond)) { failures++; printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

typedef struct { double *lat, *lon, *cum, *radius; size_t count; } Path;

static double distanceMeters(double lat1, double lon1, double lat2, double lon2) {
    double r = 6371008.8, p = 3.14159265358979323846 / 180.0;
    double dlat = (lat2 - lat1) * p, dlon = (lon2 - lon1) * p;
    double a = sin(dlat / 2) * sin(dlat / 2) + cos(lat1 * p) * cos(lat2 * p) * sin(dlon / 2) * sin(dlon / 2);
    return 2 * r * atan2(sqrt(a), sqrt(1 - a));
}

// An L: `leg` meters east, then `leg` meters north, a point every `spacing` meters.
static Path makeL(double leg, double spacing) {
    size_t perLeg = (size_t)(leg / spacing);
    Path path = {0};
    path.count = perLeg * 2 + 1;
    path.lat = calloc(path.count, sizeof(double)); path.lon = calloc(path.count, sizeof(double));
    path.cum = calloc(path.count, sizeof(double)); path.radius = calloc(path.count, sizeof(double));
    double lat0 = 48.0, lon0 = 11.0, mPerDegLat = 111320.0, mPerDegLon = 111320.0 * cos(lat0 * 3.14159265358979323846 / 180.0);
    for (size_t i = 0; i < path.count; i++) {
        double east = i <= perLeg ? i * spacing : leg;
        double north = i <= perLeg ? 0 : (i - perLeg) * spacing;
        path.lat[i] = lat0 + north / mPerDegLat;
        path.lon[i] = lon0 + east / mPerDegLon;
        path.cum[i] = i == 0 ? 0 : path.cum[i - 1] + distanceMeters(path.lat[i - 1], path.lon[i - 1], path.lat[i], path.lon[i]);
    }
    LSRouteCornerRadii(path.lat, path.lon, path.cum, path.count, 15.0, path.radius);
    return path;
}

static void freePath(Path *path) {
    free(path->lat); free(path->lon); free(path->cum); free(path->radius);
    *path = (Path){0};
}

static LSMotionParams driving(bool smooth) {
    LSMotionParams p = {0};
    p.cruiseSpeed = 50 / 3.6; p.paceMultiplier = 1; p.smooth = smooth;
    p.acceleration = 2.2; p.deceleration = 3.0; p.lateralAcceleration = 2.8; p.minimumCornerSpeed = 3.0;
    return p;
}

static void testCornerRadii(void) {
    Path path = makeL(200, 5);
    size_t corner = path.count / 2;
    CHECK(isfinite(path.radius[corner]), "corner point has a radius");
    CHECK(path.radius[corner] > 10 && path.radius[corner] < 30, "90 degree corner radius %.1f is plausible", path.radius[corner]);
    CHECK(!isfinite(path.radius[10]) && !isfinite(path.radius[path.count - 10]), "straight points have no radius");
    CHECK(!isfinite(path.radius[0]) && !isfinite(path.radius[path.count - 1]), "end points have no radius");
    freePath(&path);
}

static void testConstantSpeed(void) {
    Path path = makeL(500, 10);
    LSMotionRoute route = {.cumulative = path.cum, .cornerRadius = path.radius, .count = path.count};
    LSMotionParams params = driving(false);
    double total = LSMotionTotal(&route);
    double duration = LSMotionEstimateDuration(&route, &params, 1.0, 1e6);
    CHECK(fabs(duration - total / params.cruiseSpeed) < 1e-6, "constant speed duration %.3f vs %.3f", duration, total / params.cruiseSpeed);
    LSMotionState state; LSMotionReset(&state);
    double used = LSMotionStep(&route, &params, &state, 10.0);
    CHECK(fabs(used - 10.0) < 1e-9 && fabs(state.covered - params.cruiseSpeed * 10.0) < 1e-6, "ten seconds at cruise");
    CHECK(fabs(state.speed - params.cruiseSpeed) < 1e-9, "instant speed without smoothing");
    freePath(&path);
}

static void testSmoothMotion(void) {
    Path path = makeL(400, 5);
    LSMotionRoute route = {.cumulative = path.cum, .cornerRadius = path.radius, .count = path.count};
    LSMotionParams params = driving(true);
    LSMotionState state; LSMotionReset(&state);
    double t = 0, maxSpeed = 0, cornerSpeed = INFINITY, previousCovered = 0;
    double cornerAt = path.cum[path.count / 2];
    int monotonic = 1, accelOK = 1;
    double previousSpeed = 0;
    while (!state.finished && t < 600) {
        LSMotionStep(&route, &params, &state, 0.1);
        t += 0.1;
        if (state.covered < previousCovered - 1e-9) monotonic = 0;
        if (state.speed - previousSpeed > params.acceleration * 0.1 + 1e-6) accelOK = 0;
        previousCovered = state.covered; previousSpeed = state.speed;
        if (state.speed > maxSpeed) maxSpeed = state.speed;
        if (fabs(state.covered - cornerAt) < 3) cornerSpeed = fmin(cornerSpeed, state.speed);
    }
    CHECK(state.finished, "smooth route finishes (t=%.1f)", t);
    CHECK(monotonic, "distance never goes backwards");
    CHECK(accelOK, "acceleration never exceeds the limit");
    CHECK(maxSpeed <= params.cruiseSpeed + 1e-9, "never above cruise (%.2f)", maxSpeed);
    CHECK(maxSpeed > params.cruiseSpeed * 0.95, "reaches cruise on the straights (%.2f)", maxSpeed);
    CHECK(cornerSpeed < 9.0 && cornerSpeed > 3.0, "slows to %.2f m/s for the corner", cornerSpeed);
    double plain = LSMotionTotal(&route) / params.cruiseSpeed;
    CHECK(t > plain + 5 && t < plain + 40, "smooth trip %.1f s vs constant %.1f s", t, plain);
    CHECK(state.speed == 0.0, "stopped at the destination");
    freePath(&path);
}

static void testStops(void) {
    Path path = makeL(300, 5);
    double stops[] = {150.0, 450.0};
    double dwell[] = {-1.0, -1.0};
    LSMotionRoute route = {.cumulative = path.cum, .cornerRadius = path.radius, .count = path.count, .stopDistance = stops, .stopDwell = dwell, .stopCount = 2};
    LSMotionParams params = driving(false);
    params.defaultDwell = 30.0;
    double plain = LSMotionTotal(&route) / params.cruiseSpeed;
    double withStops = LSMotionEstimateDuration(&route, &params, 1.0, 1e6);
    CHECK(fabs(withStops - (plain + 60.0)) < 1e-6, "two 30 s waits add 60 s (%.3f vs %.3f)", withStops, plain + 60);
    params.defaultDwell = 0;
    CHECK(fabs(LSMotionEstimateDuration(&route, &params, 1.0, 1e6) - plain) < 1e-6, "no wait drives through stops");

    // Smooth: speed reaches zero at the stop, waits, then continues.
    params = driving(true); params.defaultDwell = 10.0;
    LSMotionState state; LSMotionReset(&state);
    double t = 0, dwellStart = -1, dwellEnd = -1;
    while (!state.finished && t < 900) {
        LSMotionStep(&route, &params, &state, 0.1);
        t += 0.1;
        if (state.dwelling && dwellStart < 0) { dwellStart = t; CHECK(fabs(state.covered - 150.0) < 1e-9, "waits exactly at the first stop (%.3f)", state.covered); }
        if (dwellStart >= 0 && dwellEnd < 0 && !state.dwelling) dwellEnd = t;
    }
    CHECK(dwellStart > 0 && dwellEnd > 0 && fabs((dwellEnd - dwellStart) - 10.0) < 0.25, "first wait lasts 10 s (%.2f)", dwellEnd - dwellStart);
    CHECK(state.finished, "finishes after the stops");
    freePath(&path);
}

static void testRecordedPace(void) {
    Path path = makeL(100, 10);
    double *speeds = calloc(path.count, sizeof(double));
    for (size_t i = 1; i < path.count; i++) speeds[i] = i < path.count / 2 ? 2.0 : 4.0;
    double stops[] = {50.0};
    double dwell[] = {20.0};
    LSMotionRoute route = {.cumulative = path.cum, .cornerRadius = path.radius, .recordedSpeed = speeds, .count = path.count, .stopDistance = stops, .stopDwell = dwell, .stopCount = 1};
    LSMotionParams params = driving(false);
    params.useRecordedPace = true;
    double expected = 0;
    for (size_t i = 1; i < path.count; i++) expected += (path.cum[i] - path.cum[i - 1]) / speeds[i];
    double duration = LSMotionEstimateDuration(&route, &params, 0.5, 1e6);
    CHECK(fabs(duration - (expected + 20.0)) < 1e-6, "recorded pace plus recorded pause (%.3f vs %.3f)", duration, expected + 20);
    params.paceMultiplier = 2.0;
    duration = LSMotionEstimateDuration(&route, &params, 0.5, 1e6);
    CHECK(fabs(duration - (expected + 20.0) / 2.0) < 1e-6, "double pace halves the time (%.3f)", duration);
    params.useRecordedPace = false; params.paceMultiplier = 1.0;
    duration = LSMotionEstimateDuration(&route, &params, 0.5, 1e6);
    CHECK(fabs(duration - LSMotionTotal(&route) / params.cruiseSpeed) < 1e-6, "fixed speed ignores recorded pauses");
    free(speeds);
    freePath(&path);
}

static void testSeekAndGuards(void) {
    Path path = makeL(100, 10);
    double stops[] = {50.0};
    double dwell[] = {-1.0};
    LSMotionRoute route = {.cumulative = path.cum, .cornerRadius = path.radius, .count = path.count, .stopDistance = stops, .stopDwell = dwell, .stopCount = 1};
    LSMotionParams params = driving(false); params.defaultDwell = 5;
    LSMotionState state;
    LSMotionSeek(&route, &state, 120.0);
    CHECK(state.nextStop == 1 && fabs(state.covered - 120.0) < 1e-9, "seeking past a stop skips it");
    CHECK(path.cum[state.segment] > 120.0 && path.cum[state.segment - 1] <= 120.0, "seek finds the segment");
    LSMotionSeek(&route, &state, 1e9);
    CHECK(state.finished, "seeking beyond the end finishes");
    CHECK(LSMotionStep(&route, &params, &state, 1.0) == 0.0, "a finished state does not move");
    LSMotionReset(&state);
    CHECK(LSMotionStep(&route, &params, &state, NAN) == 0.0 && state.covered == 0.0, "NaN time is ignored");
    CHECK(LSMotionStep(&route, &params, &state, -1.0) == 0.0, "negative time is ignored");
    LSMotionRoute empty = {.cumulative = path.cum, .count = 1};
    CHECK(isnan(LSMotionEstimateDuration(&empty, &params, 1, 100)), "a one-point route has no duration");
    params.cruiseSpeed = 0.5;
    CHECK(isnan(LSMotionEstimateDuration(&route, &params, 1, 10)), "the estimate stops at its limit");
    freePath(&path);
}

// A straight line `length` meters east, a point every `spacing` meters.
static Path makeLine(double length, double spacing) {
    Path path = {0};
    path.count = (size_t)(length / spacing) + 1;
    path.lat = calloc(path.count, sizeof(double)); path.lon = calloc(path.count, sizeof(double));
    path.cum = calloc(path.count, sizeof(double)); path.radius = calloc(path.count, sizeof(double));
    double lat0 = 48.0, lon0 = 11.0, mPerDegLon = 111320.0 * cos(lat0 * 3.14159265358979323846 / 180.0);
    for (size_t i = 0; i < path.count; i++) {
        path.lat[i] = lat0;
        path.lon[i] = lon0 + i * spacing / mPerDegLon;
        path.cum[i] = i == 0 ? 0 : path.cum[i - 1] + distanceMeters(path.lat[i - 1], path.lon[i - 1], path.lat[i], path.lon[i]);
    }
    LSRouteCornerRadii(path.lat, path.lon, path.cum, path.count, 15.0, path.radius);
    return path;
}

// Drive, walk, drive: thirds of the path at 50, 5 and 50 km/h, like a route whose middle leg
// is set to walking. Filled the way the simulator fills them: driving and walking paths
// (MKDirectionsTransportType 1 and 2), at the speeds the planner gives each leg.
static const unsigned long kDrivingPath = 1, kWalkingPath = 2;
static void makeDriveWalkDrive(const Path *path, LSMotionLeg legs[3], bool halts) {
    double total = path->cum[path->count - 1];
    double ends[3] = {round(total / 3), round(2 * total / 3), total};
    // Each leg ends at a point of the path, the way the app takes it from the stop marker.
    for (size_t leg = 0; leg < 2; leg++) {
        size_t best = 0;
        for (size_t i = 0; i < path->count; i++) if (fabs(path->cum[i] - ends[leg]) < fabs(path->cum[best] - ends[leg])) best = i;
        ends[leg] = path->cum[best];
    }
    double speeds[3] = {50, 5, 50};
    unsigned long paths[3] = {kDrivingPath, kWalkingPath, kDrivingPath};
    LSMotionFillLegs(legs, 3, ends, speeds, paths, LSMotionKindDriving, 1);
    if (!halts) { legs[0].haltAtEnd = false; legs[1].haltAtEnd = false; }
}

static void testLegFill(void) {
    Path path = makeLine(900, 10);
    LSMotionLeg legs[3];
    makeDriveWalkDrive(&path, legs, true);
    CHECK(fabs(legs[0].cruiseSpeed - 50 / 3.6) < 1e-12 && fabs(legs[1].cruiseSpeed - 5 / 3.6) < 1e-12, "legs get their own speeds in m/s");
    CHECK(legs[1].acceleration == 0.6 && legs[1].deceleration == 1.0 && legs[1].lateralAcceleration == 1.5 && legs[1].minimumCornerSpeed == 0.8,
          "the walk moves like walking");
    CHECK(legs[0].acceleration == 2.2 && legs[2].deceleration == 3.0, "the drives move like driving");
    CHECK(legs[0].haltAtEnd && legs[1].haltAtEnd && !legs[2].haltAtEnd, "comes to rest at both changes, not at the end of the last leg");
    CHECK(legs[2].end == path.cum[path.count - 1], "the last leg runs to the end");

    double ends[4] = {100, 200, 300, 400};
    double speeds[4] = {NAN, 4, NAN, 50};
    unsigned long paths[4] = {kWalkingPath, kWalkingPath, kDrivingPath, kDrivingPath};
    LSMotionFillLegs(legs, 3, ends, speeds, paths, LSMotionKindWalking, 1);
    CHECK(isnan(legs[0].cruiseSpeed) && legs[0].acceleration == 0.0, "a leg at the route speed takes the route's speed and physics");
    CHECK(!legs[0].haltAtEnd, "walking on at another walking speed does not stop");
    CHECK(legs[1].haltAtEnd, "a change of path stops, even at a speed of the same kind");
    LSMotionLeg four[4];
    LSMotionFillLegs(four, 4, ends, speeds, paths, LSMotionKindWalking, 1);
    CHECK(four[2].haltAtEnd, "starting to drive on the same path stops first");
    LSMotionFillLegs(four, 4, ends, speeds, paths, LSMotionKindWalking, 2);
    CHECK(fabs(four[3].acceleration - 2.2 * 1.6) < 1e-12 && fabs(four[3].lateralAcceleration - 2.8 * 1.2) < 1e-12, "the sporty profile scales a leg's physics");
    CHECK(LSMotionKindForKmh(7) == LSMotionKindWalking && LSMotionKindForKmh(15) == LSMotionKindCycling && LSMotionKindForKmh(25.1) == LSMotionKindDriving,
          "speeds map to kinds of movement");
    LSMotionParams params = {0};
    LSMotionApplyPhysics(&params, LSMotionKindCycling, 0);
    CHECK(fabs(params.acceleration - 0.9 * 0.6) < 1e-12 && fabs(params.minimumCornerSpeed - 2.0) < 1e-12, "the gentle profile scales the route's physics");
    freePath(&path);
}

static void testLegSpeedsSteady(void) {
    Path path = makeLine(900, 10);
    LSMotionLeg legs[3];
    makeDriveWalkDrive(&path, legs, false);
    LSMotionRoute route = {.cumulative = path.cum, .cornerRadius = path.radius, .count = path.count, .legs = legs, .legCount = 3};
    LSMotionParams params = driving(false);
    params.cruiseSpeed = 30 / 3.6;   // The route's own speed: no leg uses it here.
    double total = LSMotionTotal(&route);
    double expected = legs[0].end / legs[0].cruiseSpeed + (legs[1].end - legs[0].end) / legs[1].cruiseSpeed +
                      (total - legs[1].end) / legs[2].cruiseSpeed;
    double duration = LSMotionEstimateDuration(&route, &params, 1.0, 1e6);
    CHECK(fabs(duration - expected) < 1e-6, "drive, walk, drive takes %.3f s vs %.3f s", duration, expected);

    // Live playback at the 0.1 s tick crosses each leg at that leg's speed.
    LSMotionState state; LSMotionReset(&state);
    double t = 0, walkSpeed = -1, driveSpeed = -1;
    size_t lastLeg = 0;
    int legsInOrder = 1;
    while (!state.finished && t < 2000) {
        LSMotionStep(&route, &params, &state, 0.1);
        t += 0.1;
        if (state.leg < lastLeg) legsInOrder = 0;
        lastLeg = state.leg;
        if (state.covered > legs[0].end + 1 && state.covered < legs[1].end - 1) walkSpeed = state.speed;
        if (state.covered > legs[1].end + 1 && !state.finished) driveSpeed = state.speed;
    }
    CHECK(fabs(t - expected) < 0.15, "live playback %.2f s matches the estimate %.2f s", t, expected);
    CHECK(fabs(walkSpeed - legs[1].cruiseSpeed) < 1e-9, "the walking leg plays at 5 km/h (%.3f m/s)", walkSpeed);
    CHECK(fabs(driveSpeed - legs[2].cruiseSpeed) < 1e-9, "the last leg drives again (%.3f m/s)", driveSpeed);
    CHECK(legsInOrder && lastLeg == 2, "the legs are passed in order");

    // One second from the start of the walk, the location is exactly one walking second in.
    LSMotionSeek(&route, &state, legs[0].end - 2 * legs[0].cruiseSpeed);
    CHECK(state.leg == 0, "seeking before the first stop stays on the first leg");
    LSMotionStep(&route, &params, &state, 3.0);
    double into = state.covered - legs[0].end;
    CHECK(fabs(into - legs[1].cruiseSpeed) < 1e-6 && state.leg == 1, "a step across a leg end changes speed there (%.3f m in)", into);

    // A leg without its own speed plays at the route's speed.
    legs[1].cruiseSpeed = NAN;
    expected = legs[0].end / legs[0].cruiseSpeed + (legs[1].end - legs[0].end) / params.cruiseSpeed + (total - legs[1].end) / legs[2].cruiseSpeed;
    duration = LSMotionEstimateDuration(&route, &params, 1.0, 1e6);
    CHECK(fabs(duration - expected) < 1e-6, "a leg on the route speed uses it (%.3f vs %.3f)", duration, expected);
    LSMotionParams onLeg = LSMotionParamsForLeg(&route, &params, 1);
    CHECK(onLeg.cruiseSpeed == params.cruiseSpeed && onLeg.acceleration == 0.6, "the leg keeps its own physics without its own speed");
    CHECK(LSMotionLegAt(&route, legs[0].end) == 1 && LSMotionLegAt(&route, legs[0].end - 0.01) == 0 && LSMotionLegAt(&route, 1e9) == 2,
          "a leg starts at the previous leg's end");

    // Planned stops at the leg ends still wait.
    double stops[] = {legs[0].end, legs[1].end};
    double dwell[] = {-1.0, -1.0};
    legs[1].cruiseSpeed = 5 / 3.6;
    route.stopDistance = stops; route.stopDwell = dwell; route.stopCount = 2;
    params.defaultDwell = 20;
    expected = legs[0].end / legs[0].cruiseSpeed + (legs[1].end - legs[0].end) / legs[1].cruiseSpeed + (total - legs[1].end) / legs[2].cruiseSpeed + 40;
    duration = LSMotionEstimateDuration(&route, &params, 1.0, 1e6);
    CHECK(fabs(duration - expected) < 1e-6, "waits at the stops add to the leg times (%.3f vs %.3f)", duration, expected);
    freePath(&path);
}

static void testLegHaltsSmooth(void) {
    Path path = makeLine(900, 5);
    LSMotionLeg legs[3];
    makeDriveWalkDrive(&path, legs, true);
    LSMotionRoute route = {.cumulative = path.cum, .cornerRadius = path.radius, .count = path.count, .legs = legs, .legCount = 3};
    LSMotionParams params = driving(true);
    LSMotionState state; LSMotionReset(&state);
    double t = 0, previousSpeed = 0, maxWalk = 0, maxDrive = 0;
    double slowestAtEnd[2] = {INFINITY, INFINITY};
    int stoppedAtEnd[2] = {0, 0}, walkAccelOK = 1, monotonic = 1;
    double previousCovered = 0;
    while (!state.finished && t < 3000) {
        size_t legBefore = state.leg;
        LSMotionStep(&route, &params, &state, 0.1);
        t += 0.1;
        if (state.covered < previousCovered - 1e-9) monotonic = 0;
        previousCovered = state.covered;
        for (int end = 0; end < 2; end++) {
            if (fabs(state.covered - legs[end].end) < 2) slowestAtEnd[end] = fmin(slowestAtEnd[end], state.speed);
            if (state.covered == legs[end].end && state.speed == 0.0) stoppedAtEnd[end] = 1;
        }
        if (legBefore == 1 && state.leg == 1) {
            maxWalk = fmax(maxWalk, state.speed);
            if (state.speed - previousSpeed > 0.6 * 0.1 + 1e-9) walkAccelOK = 0;
        }
        if (state.leg == 0 || state.leg == 2) maxDrive = fmax(maxDrive, state.speed);
        previousSpeed = state.speed;
    }
    CHECK(state.finished, "a smooth drive, walk, drive route finishes (t=%.1f)", t);
    CHECK(monotonic, "distance never goes backwards across mode changes");
    CHECK(stoppedAtEnd[0] && stoppedAtEnd[1], "comes to rest exactly where the mode changes (%d, %d)", stoppedAtEnd[0], stoppedAtEnd[1]);
    CHECK(slowestAtEnd[0] == 0.0 && slowestAtEnd[1] == 0.0, "speed reaches zero at both changes");
    CHECK(maxWalk <= legs[1].cruiseSpeed + 1e-9 && maxWalk > legs[1].cruiseSpeed * 0.95, "walks at up to 5 km/h (%.3f m/s)", maxWalk);
    CHECK(walkAccelOK, "the walking leg speeds up at walking pace");
    CHECK(maxDrive > legs[0].cruiseSpeed * 0.95 && maxDrive <= legs[0].cruiseSpeed + 1e-9, "drives at up to 50 km/h (%.2f m/s)", maxDrive);
    double steady = legs[0].end / legs[0].cruiseSpeed + (legs[1].end - legs[0].end) / legs[1].cruiseSpeed +
                    (LSMotionTotal(&route) - legs[1].end) / legs[2].cruiseSpeed;
    CHECK(t > steady + 5 && t < steady + 40, "braking and starting again add a little (%.1f s vs %.1f s steady)", t, steady);
    double estimate = LSMotionEstimateDuration(&route, &params, 0.1, 1e6);
    CHECK(fabs(estimate - t) < 0.15, "the estimate matches live playback (%.2f vs %.2f)", estimate, t);

    // Without a change of mode the location keeps moving; a slower leg is reached at its speed.
    legs[0].haltAtEnd = false; legs[1].haltAtEnd = false;
    LSMotionReset(&state);
    t = 0;
    double atFirstEnd = -1, slowest = INFINITY;
    while (!state.finished && t < 3000) {
        double before = state.covered;
        LSMotionStep(&route, &params, &state, 0.1);
        t += 0.1;
        if (before < legs[0].end && state.covered >= legs[0].end) atFirstEnd = state.speed;
        if (state.leg == 1 && state.covered < legs[1].end - 50) slowest = fmin(slowest, state.speed);
    }
    CHECK(atFirstEnd >= 0 && atFirstEnd <= legs[1].cruiseSpeed + 0.5, "slows to walking pace by the end of the drive (%.2f m/s)", atFirstEnd);
    CHECK(slowest > 0.5, "does not stop between legs of the same mode (%.2f m/s)", slowest);
    freePath(&path);
}

static void testRunning(void) {
    CHECK(LSMotionKindForKmh(8) == LSMotionKindRunning && LSMotionKindForKmh(14) == LSMotionKindRunning && LSMotionKindForKmh(14.1) == LSMotionKindCycling,
          "8 to 14 km/h move like running");
    LSMotionParams walk = {0}, run = {0};
    LSMotionApplyPhysics(&walk, LSMotionKindWalking, 1);
    LSMotionApplyPhysics(&run, LSMotionKindRunning, 1);
    CHECK(run.acceleration > walk.acceleration && run.minimumCornerSpeed > walk.minimumCornerSpeed && run.variationLength > walk.variationLength,
          "running is quicker than walking");
    LSMotionLeg legs[4];
    double ends[4] = {100, 200, 300, 400};
    double speeds[4] = {5, 12, 12, 50};
    unsigned long same[4] = {kWalkingPath, kWalkingPath, 0, 0}, mixed[4] = {kDrivingPath, 0, kDrivingPath, kWalkingPath};
    LSMotionFillLegs(legs, 4, ends, speeds, same, LSMotionKindWalking, 1);
    CHECK(!legs[0].haltAtEnd, "breaking into a run does not stop first");
    CHECK(!legs[1].haltAtEnd, "leaving the streets at the same pace does not stop");
    CHECK(legs[2].haltAtEnd, "getting into a car stops, streets or not");
    double drives[4] = {50, 50, 50, 50};
    LSMotionFillLegs(legs, 4, ends, drives, mixed, LSMotionKindDriving, 1);
    CHECK(!legs[0].haltAtEnd && !legs[1].haltAtEnd && legs[2].haltAtEnd, "only a change of streets stops a drive");
}

static void testVariation(void) {
    double low = 1, high = -1, sum = 0, biggestStep = 0, previous = LSMotionVariationAt(0, 40, 7);
    int differs = 0;
    for (int i = 0; i <= 200000; i++) {
        double meters = i * 0.1, value = LSMotionVariationAt(meters, 40, 7);
        low = fmin(low, value); high = fmax(high, value); sum += value;
        biggestStep = fmax(biggestStep, fabs(value - previous));
        previous = value;
        if (fabs(value - LSMotionVariationAt(meters, 40, 8)) > 0.05) differs++;
    }
    CHECK(low >= -1 && high <= 1 && low < -0.6 && high > 0.6, "the drift uses most of its range (%.2f to %.2f)", low, high);
    CHECK(fabs(sum / 200001) < 0.05, "it is centred on the set speed (%.3f)", sum / 200001);
    CHECK(biggestStep < 0.03, "it is smooth (%.4f in 10 cm)", biggestStep);
    CHECK(differs > 100000, "another seed is another pattern");
    CHECK(LSMotionVariationAt(123.4, 40, 7) == LSMotionVariationAt(123.4, 40, 7), "the same place and seed give the same drift");
    CHECK(LSMotionVariationAt(NAN, 40, 7) == 0 && isfinite(LSMotionVariationAt(10, 0, 0)), "odd arguments are safe");
    CHECK(LSMotionVariationForLevel(0) == 0 && LSMotionVariationForLevel(-3) == 0 && LSMotionVariationForLevel(9) == LSMotionVariationForLevel(5), "levels are clamped");
    for (int level = 1; level <= 5; level++) CHECK(LSMotionVariationForLevel(level) > LSMotionVariationForLevel(level - 1), "level %d drifts more", level);

    // A 2 km walk: live playback at 0.1 s, an estimate at 1 s and a resumed trip all agree.
    Path path = makeLine(2000, 10);
    LSMotionRoute route = {.cumulative = path.cum, .cornerRadius = path.radius, .count = path.count};
    for (int smooth = 0; smooth < 2; smooth++) {
        LSMotionParams params = {0};
        LSMotionApplyPhysics(&params, LSMotionKindWalking, 1);
        params.cruiseSpeed = 5 / 3.6; params.smooth = smooth; params.substep = 0.1;
        double plain = LSMotionEstimateDuration(&route, &params, 1.0, 1e6);
        params.variation = LSMotionVariationForLevel(3); params.variationSeed = 42;
        LSMotionState state; LSMotionReset(&state);
        double t = 0, slowest = INFINITY, fastest = 0, half = -1;
        while (!state.finished && t < 1e5) {
            LSMotionStep(&route, &params, &state, 0.1);
            t += 0.1;
            if (half < 0 && state.covered >= 1000) half = t;
            if (state.covered > 50 && state.covered < 1950) { slowest = fmin(slowest, state.speed); fastest = fmax(fastest, state.speed); }
        }
        CHECK(state.finished && slowest < params.cruiseSpeed * 0.96 && fastest > params.cruiseSpeed * 1.04, "the pace drifts (%.2f to %.2f m/s)", slowest, fastest);
        CHECK(slowest >= params.cruiseSpeed * 0.9 - 1e-9 && fastest <= params.cruiseSpeed * 1.1 + 1e-9, "and stays within its level");
        CHECK(fabs(t / plain - 1) < 0.04, "the trip takes about as long (%.0f s vs %.0f s)", t, plain);
        params.substep = 0.5;
        double estimate = LSMotionEstimateDuration(&route, &params, 1.0, 1e6);
        CHECK(fabs(estimate - t) < 2.0, "the estimate matches live playback (%.1f vs %.1f)", estimate, t);
        LSMotionSeek(&route, &state, 1000);
        double rest = 0;
        params.substep = 0.1;
        while (!state.finished && rest < 1e5) { LSMotionStep(&route, &params, &state, 0.1); rest += 0.1; }
        CHECK(fabs(half + rest - t) < 3.0, "a resumed trip follows the same pattern (%.1f vs %.1f)", half + rest, t);
        params.useRecordedPace = true;
        LSMotionReset(&state);
        CHECK(LSMotionCruise(&route, &params, &state) == params.cruiseSpeed, "a recording is never varied");
    }
    freePath(&path);
}

static void testOwnWaits(void) {
    Path path = makeLine(900, 10);
    double stops[] = {200, 400, 600};
    double dwell[] = {-1, -1, 20};
    double waits[] = {60, NAN, 45};
    LSMotionRoute route = {.cumulative = path.cum, .cornerRadius = path.radius, .count = path.count, .stopDistance = stops, .stopDwell = dwell, .stopCount = 3, .stopWait = waits};
    LSMotionParams params = driving(false);
    double plain = LSMotionTotal(&route) / params.cruiseSpeed;
    CHECK(fabs(LSMotionEstimateDuration(&route, &params, 1.0, 1e6) - plain - 60) < 1e-6, "a gate waits although the route does not");
    params.defaultDwell = 15;
    CHECK(fabs(LSMotionEstimateDuration(&route, &params, 1.0, 1e6) - plain - 75) < 1e-6, "the other stop takes the route's wait");
    waits[0] = 0;
    CHECK(fabs(LSMotionEstimateDuration(&route, &params, 1.0, 1e6) - plain - 15) < 1e-6, "a stop can also be driven through");
    CHECK(LSMotionDwellForStop(&route, &params, 2) == 0, "a recorded pause ignores a wait of its own");
    waits[0] = -1;
    CHECK(LSMotionDwellForStop(&route, &params, 0) == 15, "a negative wait means none of its own");
    freePath(&path);
}

static void testSpeedUnits(void) {
    CHECK(fabs(LSSpeedShown(50, true) - 31.0686) < 1e-3 && LSSpeedShown(50, false) == 50, "km/h shown in either unit");
    CHECK(fabs(LSSpeedFromShown(LSSpeedShown(37.5, true), true) - 37.5) < 1e-12, "and back");
    for (int miles = 0; miles < 2; miles++) {
        double low = LSSpeedFromShown(LSSpeedShownMinimum(miles), miles), high = LSSpeedFromShown(LSSpeedShownMaximum(miles), miles);
        CHECK(low >= 1 && high <= 500, "typed limits stay inside 1 to 500 km/h (%.2f to %.2f)", low, high);
        double kmh = 1, last = 0;
        int steps = 0;
        while (kmh > last && steps < 100) { last = kmh; kmh = LSNextSpeedKmh(kmh, 1, miles); steps++; }
        CHECK(steps < 40 && fabs(kmh - high) < 1e-9, "Faster ends at the fastest speed (%.2f after %d steps)", kmh, steps);
        last = INFINITY; steps = 0;
        while (kmh < last && steps < 100) { last = kmh; kmh = LSNextSpeedKmh(kmh, -1, miles); steps++; }
        CHECK(steps < 40 && fabs(kmh - low) < 1e-9, "Slower ends at the slowest speed (%.2f after %d steps)", kmh, steps);
    }
    CHECK(LSNextSpeedKmh(5, 1, false) == 6 && LSNextSpeedKmh(5, -1, false) == 4 && LSNextSpeedKmh(50, 1, false) == 60, "metric steps are unchanged");
    CHECK(fabs(LSSpeedShown(LSNextSpeedKmh(50, 1, true), true) - 35) < 1e-9 && fabs(LSSpeedShown(LSNextSpeedKmh(50, -1, true), true) - 30) < 1e-9,
          "31 mph steps to round values");
    CHECK(fabs(LSSpeedShown(LSNextSpeedKmh(8, 1, true), true) - 6) < 1e-9, "a jog that reads 5 mph steps to 6, not to 5");
    CHECK(fabs(LSSpeedShown(LSNextSpeedKmh(80, 1, true), true) - 55) < 1e-9 && fabs(LSSpeedShown(LSNextSpeedKmh(40, 1, true), true) - 30) < 1e-9 &&
          fabs(LSSpeedShown(LSNextSpeedKmh(120, -1, true), true) - 70) < 1e-9, "a speed that reads as a step moves on to the next one");
    CHECK(LSNextSpeedKmh(49.7, 1, false) == 60 && LSNextSpeedKmh(49.7, -1, false) == 45, "in km/h too");
    CHECK(LSNextSpeedKmh(500, 1, true) == 500 && LSNextSpeedKmh(1, -1, true) == 1, "speeds past the mph steps stay put");
}

// A 3 km road: 50 km/h, then 1 km at 30, then 100.
static void testRoadLimits(void) {
    Path path = makeLine(3000, 10);
    double ends[] = {1000, 2000, 3000}, speeds[] = {50 / 3.6, 30 / 3.6, 100 / 3.6};
    LSMotionRoute route = {.cumulative = path.cum, .cornerRadius = path.radius, .count = path.count, .limitEnd = ends, .limitSpeed = speeds, .limitCount = 3};
    LSMotionParams params = driving(false);
    params.cruiseSpeed = 40 / 3.6;
    double total = LSMotionTotal(&route);
    CHECK(fabs(LSMotionEstimateDuration(&route, &params, 1, 1e6) - total / (40 / 3.6)) < 0.01, "limits change nothing until they are followed");
    params.followsLimits = true;
    double exact = 1000 / speeds[0] + 1000 / speeds[1] + (total - 2000) / speeds[2];
    CHECK(fabs(LSMotionEstimateDuration(&route, &params, 1, 1e6) - exact) < 0.05, "steady: each section at its own speed (%.2f, %.2f)", LSMotionEstimateDuration(&route, &params, 1, 1e6), exact);
    params.limitFactor = 1.1;
    CHECK(fabs(LSMotionEstimateDuration(&route, &params, 1, 1e6) - exact / 1.1) < 0.05, "a tenth over the limit");
    params.limitFactor = 0;
    params.trafficScale = 0.5;
    CHECK(fabs(LSMotionEstimateDuration(&route, &params, 1, 1e6) - exact * 2) < 0.05, "traffic halves the speed");
    params.trafficScale = 0;
    speeds[1] = NAN;
    CHECK(fabs(LSMotionEstimateDuration(&route, &params, 1, 1e6) - (exact - 1000 / (30 / 3.6) + 1000 / (40 / 3.6))) < 0.05, "an unknown section plays at the speed set");
    params.limitFactor = 1.1;
    CHECK(fabs(LSMotionEstimateDuration(&route, &params, 1, 1e6) - (exact - 1000 / (30 / 3.6) + 1000 / (40 / 3.6)) / 1.1) < 0.05, "a tenth faster there too");
    params.limitFactor = 0;
    speeds[1] = 30 / 3.6;
    params.smooth = true;
    LSMotionState state;
    LSMotionReset(&state);
    double fastestSlow = 0, atEnd = 0, fastest = 0;
    while (!state.finished) {
        LSMotionStep(&route, &params, &state, 0.1);
        if (state.covered > 1005 && state.covered < 1995) fastestSlow = fmax(fastestSlow, state.speed);
        if (state.covered > 990 && state.covered <= 1000) atEnd = state.speed;
        fastest = fmax(fastest, state.speed);
    }
    CHECK(fastestSlow < speeds[1] + 0.6, "smooth: the slow part is not sped through (%.1f km/h)", fastestSlow * 3.6);
    CHECK(atEnd < speeds[1] + 2.5, "and is braked for before its sign (%.1f km/h)", atEnd * 3.6);
    CHECK(fastest > 95 / 3.6, "the fast part is used (%.1f km/h)", fastest * 3.6);
    params.useRecordedPace = true;
    double recorded[301];
    for (size_t i = 0; i < path.count; i++) recorded[i] = 5;
    route.recordedSpeed = recorded;
    CHECK(fabs(LSMotionEstimateDuration(&route, &params, 1, 1e6) - 600) < 2, "a recording keeps its own pace");
    // Seeking finds the section again.
    params.useRecordedPace = false;
    LSMotionSeek(&route, &state, 1500);
    CHECK(state.limit == 1 && fabs(LSMotionCruise(&route, &params, &state) - speeds[1]) < 1e-9, "seeking lands on the right section");
    freePath(&path);
}

static void testHalts(void) {
    Path path = makeLine(2000, 10);
    double at[] = {400, 900, 900, 1500}, waits[] = {20, 0, 5, 30};
    LSMotionRoute route = {.cumulative = path.cum, .cornerRadius = path.radius, .count = path.count, .haltDistance = at, .haltWait = waits, .haltCount = 4};
    LSMotionParams params = driving(false);
    double plain = LSMotionTotal(&route) / params.cruiseSpeed;
    CHECK(fabs(LSMotionEstimateDuration(&route, &params, 1, 1e6) - plain - 55) < 0.01, "red lights add their waits, green ones nothing (%.2f)", LSMotionEstimateDuration(&route, &params, 1, 1e6) - plain);
    params.smooth = true;
    LSMotionState state;
    LSMotionReset(&state);
    double stood[4] = {0}, before = 0;
    int halts = 0;
    bool was = false;
    while (!state.finished && before < 1e5) {
        before += LSMotionStep(&route, &params, &state, 0.1);
        if (state.halted) {
            if (!was) { CHECK(state.speed == 0 && fabs(state.covered - at[state.nextHalt - 1]) < 1e-6, "stands at the line (%.2f of %.0f)", state.covered, at[state.nextHalt - 1]); halts++; }
            stood[state.nextHalt - 1] += 0.1;
        }
        was = state.halted;
    }
    CHECK(halts == 3 && fabs(stood[0] - 20) < 0.3 && stood[1] == 0 && fabs(stood[3] - 30) < 0.3, "each once, for its time (%d halts, %.1f s, %.1f s)", halts, stood[0], stood[3]);
    // With a planned stop between and on them, and a leg that ends at one.
    double stops[] = {900, 1200}, dwell[] = {-1, -1};
    route.stopDistance = stops; route.stopDwell = dwell; route.stopCount = 2;
    params.defaultDwell = 10;
    for (int smooth = 0; smooth < 2; smooth++) {
        params.smooth = smooth;
        LSMotionReset(&state);
        double halted = 0, dwelled = 0;
        for (int i = 0; i < 100000 && !state.finished; i++) {
            bool h = state.halted, d = state.dwelling;
            double used = LSMotionStep(&route, &params, &state, 0.05);
            if (h) halted += used; else if (d) dwelled += used;
        }
        CHECK(state.finished && fabs(halted - 55) < 0.6 && fabs(dwelled - 20) < 0.6, "stops and halts at one place both count (%.1f, %.1f s)", halted, dwelled);
    }
    // Replacing the halts under a moving state.
    LSMotionSeek(&route, &state, 1000);
    CHECK(state.nextHalt == 3, "seeking leaves the passed ones behind");
    double later[] = {1100, 1800}, wait2[] = {10, 10};
    route.haltDistance = later; route.haltWait = wait2; route.haltCount = 2;
    LSMotionResync(&route, &state);
    CHECK(state.nextHalt == 0, "new ones ahead count");
    freePath(&path);
}

static void testHaltWaits(void) {
    enum { kLights = 2000 };
    static double at[kLights], waits[kLights], again[kLights];
    static int kinds[kLights];
    for (int i = 0; i < kLights; i++) { at[i] = i * 137.0; kinds[i] = LSMotionHaltLight; }
    LSMotionFillHalts(waits, kLights, at, kinds, 5);
    LSMotionFillHalts(again, kLights, at, kinds, 5);
    int red = 0, same = 0, other = 0;
    bool within = true;
    double sum = 0;
    for (int i = 0; i < kLights; i++) {
        same += waits[i] == again[i];
        if (waits[i] > 0) { red++; sum += waits[i]; within = within && waits[i] >= 4 && waits[i] <= 45; }
    }
    CHECK(within, "red lights last 4 to 45 s");
    CHECK(same == kLights, "the same seed waits the same");
    CHECK(red > kLights * 0.40 && red < kLights * 0.50, "%d of %d lights are red", red, kLights);
    CHECK(sum / red > 22 && sum / red < 27, "%.1f s on average", sum / red);
    LSMotionFillHalts(again, kLights, at, kinds, 6);
    for (int i = 0; i < kLights; i++) other += (waits[i] > 0) != (again[i] > 0);
    CHECK(other > kLights / 4, "another run meets other lights");
    double place[2] = {500, 700}, wait[2];
    int kind[2] = {LSMotionHaltStopSign, LSMotionHaltGate};
    LSMotionFillHalts(wait, 2, place, kind, 1);
    CHECK(wait[0] >= 1.5 && wait[0] <= 4.5 && wait[1] >= 30 && wait[1] <= 75, "a stop sign %.1f s, a gate %.0f s", wait[0], wait[1]);
}

static void testTraffic(void) {
    Path path = makeLine(8000, 10);
    double at[] = {2000, 5000}, waits[] = {30, 20};
    LSMotionRoute route = {.cumulative = path.cum, .cornerRadius = path.radius, .count = path.count, .haltDistance = at, .haltWait = waits, .haltCount = 2};
    LSMotionParams params = driving(true);
    double waited = 0, free = LSMotionTimeBetween(&route, &params, 0, 8000, 1e6, &waited);
    CHECK(fabs(waited - 50) < 1.1, "waits are told apart from driving (%.1f)", waited);
    double wanted[] = {free * 1.5, free * 2.5, free * 0.9};
    for (int i = 0; i < 3; i++) {
        double scale = LSMotionTrafficScale(&route, &params, 0, 8000, wanted[i], 0.1, 3);
        params.trafficScale = scale;
        double taken = LSMotionTimeBetween(&route, &params, 0, 8000, 1e6, NULL);
        params.trafficScale = 0;
        CHECK(fabs(taken - wanted[i]) < wanted[i] * 0.012, "%.0f s asked, %.0f s driven at %.2f", wanted[i], taken, scale);
    }
    CHECK(LSMotionTrafficScale(&route, &params, 0, 8000, 20, 0.1, 1.2) == 1.2, "a free road is not raced along");
    CHECK(LSMotionTrafficScale(&route, &params, 0, 8000, NAN, 0.1, 3) == 1, "no estimate, no change");
    // Only the second leg is in traffic.
    LSMotionLeg legs[2] = {{.end = 4000, .cruiseSpeed = NAN}, {.end = 8000, .cruiseSpeed = NAN, .trafficScale = 0.5}};
    route.legs = legs; route.legCount = 2; route.haltCount = 0;
    params.smooth = false;
    CHECK(fabs(LSMotionEstimateDuration(&route, &params, 1, 1e6) - (4000 + 2 * (LSMotionTotal(&route) - 4000)) / params.cruiseSpeed) < 0.1, "traffic can be on one leg alone");
    // A leg that follows the limits next to one that does not.
    double ends[] = {8000}, speeds[] = {20};
    route.limitEnd = ends; route.limitSpeed = speeds; route.limitCount = 1;
    legs[1].trafficScale = 0; legs[1].followsLimits = true;
    CHECK(fabs(LSMotionEstimateDuration(&route, &params, 1, 1e6) - 4000 / params.cruiseSpeed - (LSMotionTotal(&route) - 4000) / 20) < 0.1, "limits can be on one leg alone");
    freePath(&path);
}

static void testSpeedSlider(void) {
    for (int miles = 0; miles < 2; miles++) CHECK(fabs(LSSpeedShown(LSSpeedAtPosition(1, miles), miles) - LSSpeedShownMaximum(miles)) < 1e-6, "the right end is the most there is (%.2f)", LSSpeedShown(LSSpeedAtPosition(1, miles), miles));
    bool rising = true, back = true;
    double last = -1;
    for (double kmh = 1; kmh <= 500; kmh += 0.5) {
        double position = LSSpeedPosition(kmh);
        rising = rising && position > last && position >= 0 && position <= 1;
        last = position;
    }
    CHECK(rising && LSSpeedPosition(1) == 0 && LSSpeedPosition(500) == 1 && LSSpeedPosition(9000) == 1 && LSSpeedPosition(NAN) == 0, "the slider runs from 1 to 500 km/h");
    for (int notch = 0; notch < LSSpeedNotchCount; notch++) {
        double kmh = LSSpeedOfNotch(notch), at = LSSpeedPosition(kmh);
        back = back && LSSpeedNotch(kmh) == notch;
        for (int miles = 0; miles < 2; miles++) back = back && LSSpeedAtPosition(at, miles) == kmh && LSSpeedAtPosition(at + 0.008, miles) == kmh && LSSpeedAtPosition(at - 0.008, miles) == kmh;
        if (notch) CHECK(at - LSSpeedPosition(LSSpeedOfNotch(notch - 1)) >= 0.139, "notch %d has room for its name", notch);
    }
    CHECK(back && LSSpeedOfNotch(0) == 5 && LSSpeedOfNotch(1) == 8 && LSSpeedOfNotch(2) == 12 && LSSpeedOfNotch(3) == 15 && LSSpeedOfNotch(4) == 50, "the presets are notches that hold");
    CHECK(isnan(LSSpeedOfNotch(-1)) && isnan(LSSpeedOfNotch(LSSpeedNotchCount)) && LSSpeedNotch(5.1) == -1, "nothing else is a notch");
    for (int miles = 0; miles < 2; miles++) {
        bool steady = true, round_ = true, inside = true;
        double before = 0;
        for (double at = 0; at <= 1.0001; at += 0.0005) {
            double kmh = LSSpeedAtPosition(at, miles), shown = LSSpeedShown(kmh, miles);
            steady = steady && kmh >= before - 1e-9;
            before = kmh;
            inside = inside && kmh >= 1 && kmh <= 500 && shown >= LSSpeedShownMinimum(miles) - 1e-9 && shown <= LSSpeedShownMaximum(miles) + 1e-9;
            double step = shown < 9.9 ? 0.5 : (shown < 20 ? 1 : 5);
            if (LSSpeedNotch(kmh) < 0 && shown < 300) round_ = round_ && fabs(shown / step - round(shown / step)) < 1e-6;
        }
        CHECK(steady && inside, "dragging right never slows down (miles %d)", miles);
        CHECK(round_, "between the notches the values are round (miles %d)", miles);
    }
    // Every round value near the notches can be reached, also the ones right beside them.
    double metric[] = {4.5, 5.5, 7.5, 9, 11, 13, 14, 16, 30, 45, 55, 60, 90, 120, 130}, imperial[] = {3, 5.5, 7, 8, 9, 10, 25, 30, 35, 55, 65, 70};
    for (int miles = 0; miles < 2; miles++) {
        double *wanted = miles ? imperial : metric;
        int count = miles ? sizeof imperial / sizeof *imperial : sizeof metric / sizeof *metric;
        for (int i = 0; i < count; i++) {
            int hits = 0;
            for (double at = 0; at <= 1; at += 0.001) if (fabs(LSSpeedShown(LSSpeedAtPosition(at, miles), miles) - wanted[i]) < 1e-6) hits++;
            CHECK(hits >= 3, "%.1f %s can be dragged to (%d)", wanted[i], miles ? "mph" : "km/h", hits);
        }
    }
    CHECK(LSSpeedMeetsNotch(7.5, 8) && LSSpeedMeetsNotch(7.5, 9) && LSSpeedMeetsNotch(60, 45) && LSSpeedMeetsNotch(5, 8), "a tick on a notch and past one");
    CHECK(!LSSpeedMeetsNotch(8, 8) && !LSSpeedMeetsNotch(8, 9) && !LSSpeedMeetsNotch(9, 10) && !LSSpeedMeetsNotch(NAN, 8), "no tick when leaving one or between two");
}

static LSRouteCoordinate at(double east, double north) { // Meters from a corner in Munich.
    return (LSRouteCoordinate){48.0 + north / 111194.93, 11.0 + east / (111194.93 * cos(48.0 * 3.14159265358979323846 / 180.0))};
}

static void testStopOnTheWay(void) {
    LSRouteCoordinate line[] = {at(0, 0), at(1000, 0), at(1000, 1000)};
    size_t part = 9;
    CHECK(fabs(LSRouteMetersToLine(line, 3, at(400, 30), &part) - 30) < 0.5 && part == 0, "off the first street");
    CHECK(fabs(LSRouteMetersToLine(line, 3, at(1040, 600), &part) - 40) < 0.5 && part == 1, "off the second street");
    CHECK(fabs(LSRouteMetersToLine(line, 3, at(-30, -40), &part) - 50) < 0.5 && part == 0, "before the start");
    CHECK(isinf(LSRouteMetersToLine(line, 1, at(0, 0), NULL)) && isinf(LSRouteMetersToLine(line, 3, (LSRouteCoordinate){NAN, 0}, NULL)), "no line, no distance");
    // From, two stops and To, one after another to the east.
    LSRouteCoordinate row[] = {at(0, 0), at(1000, 0), at(2000, 0), at(3000, 0)};
    CHECK(LSRouteLegForStop(row, 4, NULL, 60, at(500, 200)) == 0 && LSRouteLegForStop(row, 4, NULL, 60, at(1500, -200)) == 1 && LSRouteLegForStop(row, 4, NULL, 60, at(2600, 50)) == 2, "a stop goes between its neighbours");
    CHECK(LSRouteLegForStop(row, 4, NULL, 60, at(4000, 0)) == 2 && LSRouteLegForStop(row, 4, NULL, 60, at(-900, 0)) == 0, "past an end it joins the leg there");
    CHECK(LSRouteLegForStop(row, 2, NULL, 60, at(9000, 9000)) == 0 && LSRouteLegForStop(row, 1, NULL, 60, at(0, 0)) == 0, "one leg takes every stop");
    // The first leg goes the long way round, past a spot that is nearer to the second by air.
    double off[] = {5, 900, 1800};
    CHECK(LSRouteLegForStop(row, 4, off, 60, at(1500, 700)) == 0, "a stop on the line belongs to the leg that passes it");
    double far[] = {200, 900, 1800};
    CHECK(LSRouteLegForStop(row, 4, far, 60, at(1500, 700)) == 1, "away from the line the detour decides");
    // Out and back along one street.
    LSRouteCoordinate back[] = {at(0, 0), at(1000, 0), at(-500, 0)};
    double both[] = {3, 4};
    CHECK(LSRouteLegForStop(back, 3, both, 60, at(400, 3)) == 0 && LSRouteLegForStop(back, 3, both, 60, at(-300, 3)) == 1, "on a street passed twice the detour decides");
    LSRouteCoordinate date[] = {{10, 179.9}, {10, -179.9}, {10, -179.5}};
    CHECK(LSRouteLegForStop(date, 3, NULL, 60, (LSRouteCoordinate){10, 180}) == 0 && LSRouteLegForStop(date, 3, NULL, 60, (LSRouteCoordinate){10, -179.7}) == 1, "across the date line");
}

static void testLineArrows(void) {
    CHECK(LSArrowGap(1000, 90, 34) == 1000.0 / 11 && LSArrowGap(100, 90, 34) == 100 && LSArrowGap(33, 90, 34) == 0 && LSArrowGap(NAN, 90, 34) == 0, "arrows are spread evenly");
    // An L, 500 to the right and 500 down, with a point every 10.
    LSLinePoint points[101];
    double along[101];
    for (int i = 0; i <= 100; i++) {
        points[i] = (LSLinePoint){i <= 50 ? i * 10 : 500, i <= 50 ? 0 : (i - 50) * 10};
        along[i] = i * 10;
    }
    LSLineArrow arrows[64];
    LSLineRect all = {-50, -50, 700, 700};
    size_t count = LSArrowsInRect(points, along, 101, 100, 6, all, arrows, 64);
    bool right = count == 10;
    for (size_t i = 0; i < count; i++) {
        bool first = i < 5;
        right = right && fabs(arrows[i].dx - (first ? 1 : 0)) < 1e-9 && fabs(arrows[i].dy - (first ? 0 : 1)) < 1e-9;
        right = right && fabs(arrows[i].x - (first ? 50 + i * 100.0 : 500)) < 1e-6 && fabs(arrows[i].y - (first ? 0 : 50 + (i - 5) * 100.0)) < 1e-6;
    }
    CHECK(right, "they point the way the line goes (%zu)", count);
    // Tiles side by side: every arrow is drawn whole, whichever tiles it touches.
    size_t left = LSArrowsInRect(points, along, 101, 100, 6, (LSLineRect){-10, -10, 245, 20}, arrows, 64);
    CHECK(left == 2 && LSArrowsInRect(points, along, 101, 100, 6, (LSLineRect){235, -10, 20, 20}, arrows, 64) == 1 && fabs(arrows[0].x - 250) < 1e-6, "a tile gets the arrows in it");
    CHECK(LSArrowsInRect(points, along, 101, 100, 6, (LSLineRect){0, 200, 100, 100}, arrows, 64) == 0, "none away from the line");
    CHECK(LSArrowsInRect(points, along, 101, 200, 6, all, arrows, 64) == 4 && LSArrowsInRect(points, along, 101, 1000, 6, all, arrows, 64) == 0, "none in the middle of a corner");
    CHECK(LSArrowsInRect(points, along, 101, 1, 0.4, all, arrows, 64) == 64 && LSArrowsInRect(points, along, 101, 0, 6, all, arrows, 64) == 0, "never more than asked for");
    // One long straight piece, seen up close: only what is in sight is looked at.
    LSLinePoint ends[] = {{0, 0}, {1e9, 0}};
    double length[] = {0, 1e9};
    count = LSArrowsInRect(ends, length, 2, LSArrowGap(1e9, 90, 34), 6, (LSLineRect){5e8, -10, 900, 20}, arrows, 64);
    CHECK((count == 10 || count == 11) && arrows[0].x > 5e8 - 1e-3 && arrows[count - 1].x < 5e8 + 900 + 1e-3, "far along a long line (%zu)", count);
}

// Stops closer together than one step: those without a wait are passed, and the next still counts.
static void testCloseStops(void) {
    Path path = makeLine(400, 5);
    double stops[] = {100, 100.5, 101}, dwell[] = {-1, -1, -1}, waits[] = {0, 0, 20};
    LSMotionRoute route = {.cumulative = path.cum, .cornerRadius = path.radius, .count = path.count, .stopDistance = stops, .stopDwell = dwell, .stopCount = 3, .stopWait = waits};
    for (int smooth = 0; smooth < 2; smooth++) {
        LSMotionParams params = driving(smooth);
        LSMotionState state;
        LSMotionReset(&state);
        double waited = 0, at = NAN, last = 0;
        bool back = false;
        for (int i = 0; i < 4000 && !state.finished; i++) {
            LSMotionStep(&route, &params, &state, 0.25);
            back = back || state.covered < last - 1e-9;
            last = state.covered;
            if (state.dwelling) { waited += 0.25; at = state.covered; }
        }
        CHECK(state.finished && !back && fabs(at - 101) < 1e-6 && fabs(waited - 20) < 0.6, "waits at the third of three close stops (%.2f m, %.2f s)", at, waited);
    }
    freePath(&path);
}

int main(void) {
    testRoadLimits();
    testHalts();
    testHaltWaits();
    testTraffic();
    testRunning();
    testVariation();
    testOwnWaits();
    testSpeedUnits();
    testSpeedSlider();
    testStopOnTheWay();
    testLineArrows();
    testCornerRadii();
    testConstantSpeed();
    testSmoothMotion();
    testStops();
    testCloseStops();
    testRecordedPace();
    testSeekAndGuards();
    testLegFill();
    testLegSpeedsSteady();
    testLegHaltsSmooth();
    printf("motion: %d checks, %d failures\n", checks, failures);
    return failures ? 1 : 0;
}
