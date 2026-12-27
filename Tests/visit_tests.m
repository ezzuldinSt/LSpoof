// Host tests for garages, drive-thrus and gates as parts of a route, and for steering by hand.
// Build with Tests/run.sh.
#import <Foundation/Foundation.h>
#import "../Source/LSPlaceVisit.h"
#include "../Source/LSStick.h"
#include "../Source/RouteMotion.h"
#include <math.h>
#include <string.h>

static int failures = 0, checks = 0;
#define CHECK(cond, ...) do { checks++; if (!(cond)) { failures++; fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__); fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); } } while (0)
#define NEAR(a, b, eps) (fabs((a) - (b)) <= (eps))

static const double kPerDegree = 111194.9;
static const LSRouteCoordinate kPlace = {42.36, -71.06};
static LSRouteCoordinate At(double east, double north) {
    return (LSRouteCoordinate){kPlace.latitude + north / kPerDegree, kPlace.longitude + east / (kPerDegree * cos(kPlace.latitude * M_PI / 180.0))};
}
static double Meters(LSRouteCoordinate a, LSRouteCoordinate b) {
    return hypot((a.latitude - b.latitude) * kPerDegree, (a.longitude - b.longitude) * kPerDegree * cos(kPlace.latitude * M_PI / 180.0));
}
// How often the points go around the place, counterclockwise.
static double Turns(const LSRouteCoordinate *points, size_t count, LSRouteCoordinate middle) {
    double sum = 0, before = 0;
    for (size_t i = 0; i < count; i++) {
        double angle = atan2(points[i].latitude - middle.latitude, (points[i].longitude - middle.longitude) * cos(kPlace.latitude * M_PI / 180.0));
        if (i) sum += remainder(angle - before, 2 * M_PI);
        before = angle;
    }
    return sum / (2 * M_PI);
}
static id ThroughJSON(id object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
    return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
}

static void TestGarage(void) {
    static LSRouteCoordinate points[4000];
    LSRouteCoordinate entry = At(0, -45);
    for (int floors = 1; floors <= 10; floors += 3) {
        size_t count = LSGarageSpiral(kPlace, NULL, 0, entry, floors, false, NULL, 0);
        CHECK(count > 0 && count == LSGarageSpiral(kPlace, NULL, 0, entry, floors, false, points, 4000), "as many points as announced");
        CHECK(NEAR(Turns(points, count, kPlace), floors, 0.02), "once around per floor (%.2f for %d)", Turns(points, count, kPlace), floors);
        double longest = 0, farthest = 0, nearest = INFINITY;
        for (size_t i = 0; i < count; i++) {
            if (i) longest = fmax(longest, Meters(points[i - 1], points[i]));
            farthest = fmax(farthest, Meters(points[i], kPlace));
            nearest = fmin(nearest, Meters(points[i], kPlace));
        }
        CHECK(longest < 3.6 && farthest < 32 && nearest > 7, "a smooth ring inside the building (%.1f, %.1f to %.1f m)", longest, nearest, farthest);
        CHECK(Meters(points[0], entry) < 34, "it begins on the side of the street (%.1f m)", Meters(points[0], entry));
    }
    size_t count = LSGarageSpiral(kPlace, NULL, 0, entry, 5, true, points, 4000);
    CHECK(NEAR(Turns(points, count, kPlace), -5, 0.02), "clockwise the other way around");
    CHECK(LSGarageSpiral(kPlace, NULL, 0, entry, 99, false, NULL, 0) == LSGarageSpiral(kPlace, NULL, 0, entry, 10, false, NULL, 0), "ten floors at most");
    CHECK(LSGarageSpiral(kPlace, NULL, 0, entry, 5, false, points, 10) == 0, "no room, no points");
    // A building of 80 by 50 m whose middle is off the pin, turned by 30 degrees.
    LSRouteCoordinate outline[4], middle = At(10, 5);
    double corners[4][2] = {{-40, -25}, {40, -25}, {40, 25}, {-40, 25}}, turn = M_PI / 6;
    for (int i = 0; i < 4; i++) outline[i] = At(10 + corners[i][0] * cos(turn) - corners[i][1] * sin(turn), 5 + corners[i][0] * sin(turn) + corners[i][1] * cos(turn));
    count = LSGarageSpiral(kPlace, outline, 4, entry, 3, false, points, 4000);
    bool inside = true;
    double wall = INFINITY;
    for (size_t i = 0; i < count; i++) { inside = inside && LSOutlineContains(outline, 4, points[i]); wall = fmin(wall, LSOutlineDistance(outline, 4, points[i])); }
    CHECK(count && inside && wall > 6.5 && wall < 7.5, "in the real building it keeps to the aisle along the walls (%.1f m)", wall);
    CHECK(NEAR(Turns(points, count, middle), 3, 0.02), "around its middle, not the pin");
    // An L: 100 by 70 m with a quarter of it missing.
    LSRouteCoordinate bent[6] = {At(-50, -35), At(50, -35), At(50, 0), At(0, 0), At(0, 35), At(-50, 35)};
    count = LSGarageSpiral(kPlace, bent, 6, At(-20, -45), 4, false, points, 4000);
    inside = count > 0;
    double east = 0, north = 0;
    for (size_t i = 0; i < count; i++) {
        inside = inside && LSOutlineContains(bent, 6, points[i]);
        east = fmax(east, Meters((LSRouteCoordinate){points[0].latitude, points[i].longitude}, points[0]));
        north = fmax(north, Meters((LSRouteCoordinate){points[i].latitude, points[0].longitude}, points[0]));
    }
    CHECK(inside && east > 25 && north > 15, "a corner cut out of the building is not driven through (%.0f by %.0f m)", east, north);
    LSRouteCoordinate kiosk[4] = {At(-3, -3), At(3, -3), At(3, 3), At(-3, 3)};
    CHECK(NEAR(Turns(points, LSGarageSpiral(kPlace, kiosk, 4, entry, 2, false, points, 4000), kPlace), 2, 0.05), "a building too small for it still gets its turns");
}

static void TestDriveThru(void) {
    static LSRouteCoordinate points[1000];
    size_t speaker = 0, window = 0;
    LSRouteCoordinate entry = At(0, -40), outline[4] = {At(-12, -8), At(12, -8), At(12, 8), At(-12, 8)};
    size_t count = LSDriveThruLane(kPlace, NULL, 0, false, outline, 4, entry, false, points, 1000, &speaker, &window);
    CHECK(count > 20 && speaker > 3 && window > speaker + 3 && window < count - 3, "a lane with a speaker and, further on, a window (%zu %zu of %zu)", speaker, window, count);
    double nearest = INFINITY, farthest = 0;
    bool outside = true;
    for (size_t i = 0; i < count; i++) {
        double wall = LSOutlineDistance(outline, 4, points[i]);
        outside = outside && !LSOutlineContains(outline, 4, points[i]);
        nearest = fmin(nearest, wall); farthest = fmax(farthest, wall);
    }
    CHECK(outside && nearest > 3 && farthest < 7, "along the walls outside (%.1f to %.1f m)", nearest, farthest);
    double turns = Turns(points, count, kPlace);
    CHECK(turns > 0.7 && turns < 0.95, "around the building with it on the left, then away (%.2f)", turns);
    LSDriveThruLane(kPlace, NULL, 0, false, outline, 4, entry, true, points, 1000, NULL, NULL);
    CHECK(Turns(points, count, kPlace) < -0.7, "or on the right");
    // The lane as the map has it.
    LSRouteCoordinate lane[3] = {At(20, -30), At(20, 20), At(-20, 20)};
    count = LSDriveThruLane(kPlace, lane, 3, true, outline, 4, At(-22, 22), false, points, 1000, &speaker, &window);
    CHECK(count && Meters(points[0], lane[0]) < 0.1 && Meters(points[count - 1], lane[2]) < 0.1, "a one-way lane is driven as it says, wherever the street is");
    CHECK(NEAR(Meters(points[speaker], lane[0]), 0.45 * 90, 3.1), "the speaker is on it");
    count = LSDriveThruLane(kPlace, lane, 3, false, outline, 4, At(-22, 22), false, points, 1000, NULL, NULL);
    CHECK(Meters(points[0], lane[2]) < 0.1 && Meters(points[count - 1], lane[0]) < 0.1, "without a direction it is entered from the street");
    LSRouteCoordinate stub[2] = {At(20, 0), At(20, 5)};
    count = LSDriveThruLane(kPlace, stub, 2, true, outline, 4, entry, false, points, 1000, NULL, NULL);
    CHECK(count > 20 && Turns(points, count, kPlace) > 0.7, "five meters of lane are not the whole of it");
}

static NSData *Coordinates(const LSRouteCoordinate *points, NSUInteger count) { return [NSData dataWithBytes:points length:count * sizeof *points]; }
static NSArray *DistancesOf(LSVisitedPath *path, double *total) {
    const LSRouteCoordinate *points = path.points.bytes;
    NSUInteger count = path.points.length / sizeof *points;
    NSMutableArray *along = [NSMutableArray array], *result = [NSMutableArray array];
    double sum = 0;
    for (NSUInteger i = 0; i < count; i++) { if (i) sum += Meters(points[i - 1], points[i]); [along addObject:@(sum)]; }
    for (NSNumber *mark in path.marks) [result addObject:[along objectAtIndex:mark.unsignedIntegerValue]];
    *total = sum;
    return result;
}

static void TestPath(void) {
    LSRouteCoordinate a[2] = {At(-500, -50), At(0, -50)}, b[2] = {At(5, -50), At(600, -50)};
    LSRouteCoordinate places[3] = {a[0], kPlace, b[1]};
    LSPlaceVisit *garage = [LSPlaceVisit visitWithKind:LSVisitGarage floors:4 clockwise:NO];
    NSArray *streets = [NSArray arrayWithObjects:Coordinates(a, 2), Coordinates(b, 2), nil];
    NSArray *none = [NSArray arrayWithObjects:NSNull.null, NSNull.null, NSNull.null, nil], *stop = [NSArray arrayWithObjects:NSNull.null, garage, NSNull.null, nil];
    NSArray *same = [NSArray arrayWithObjects:@1, @1, @0, nil], *walks = [NSArray arrayWithObjects:@1, @0, @0, nil];
    double total = 0;

    LSVisitedPath *plain = [LSVisitedPath pathWithStreets:streets places:Coordinates(places, 3) visits:none goesOn:same];
    CHECK(plain.points.length == 4 * sizeof *a && [plain.legEnds isEqual:[NSArray arrayWithObject:@1]] && !plain.marks.count, "without visits it is the streets, one after the other");
    CHECK(![plain manoeuvresWithDistances:[NSArray array]], "and has no parts");

    LSVisitedPath *path = [LSVisitedPath pathWithStreets:streets places:Coordinates(places, 3) visits:stop goesOn:same];
    NSData *data = [path manoeuvresWithDistances:DistancesOf(path, &total)];
    const LSManoeuvre *parts = data.bytes;
    CHECK(data.length == 2 * sizeof *parts, "up and down again");
    CHECK(NEAR(parts[0].start, 500, 0.5) && parts[0].end == parts[1].start && NEAR(total - parts[1].end, 595, 0.5), "between the streets (%.1f %.1f %.1f)", parts[0].start, parts[0].end, parts[1].end);
    CHECK(LSManoeuvreHeight(parts, 2, 100) == 0 && LSManoeuvreHeight(parts, 2, parts[0].start) == 0 && NEAR(LSManoeuvreHeight(parts, 2, parts[0].end), 9, 1e-9) &&
          LSManoeuvreHeight(parts, 2, parts[1].end) == 0 && LSManoeuvreHeight(parts, 2, total) == 0, "9 m up on the fourth floor, and 0 on the street");
    double turn = (parts[0].end - parts[0].climbStart) / 3;
    CHECK(LSGarageFloor(LSManoeuvreHeight(parts, 2, parts[0].climbStart - 1)) == 1 && LSGarageFloor(LSManoeuvreHeight(parts, 2, parts[0].climbStart + turn)) == 2, "the first turn is on the ground");
    const LSRouteCoordinate *points = path.points.bytes;
    NSUInteger parked = [[path.legEnds objectAtIndex:0] unsignedIntegerValue];
    CHECK(NEAR(Turns(points + 2, parked - 1, kPlace), 4, 0.02) && NEAR(Turns(points + parked, path.points.length / sizeof *points - 2 - parked, kPlace), -4, 0.05), "around four times up and four times down");

    path = [LSVisitedPath pathWithStreets:streets places:Coordinates(places, 3) visits:stop goesOn:walks];
    data = [path manoeuvresWithDistances:DistancesOf(path, &total)];
    parts = data.bytes;
    CHECK(data.length == 2 * sizeof *parts && parts[1].kind == LSVisitPlain && isinf(LSManoeuvreSpeed(parts[1].kind)) && parts[1].end - parts[1].start < 60 &&
          NEAR(LSManoeuvreHeight(parts, 2, (parts[1].start + parts[1].end) / 2), 4.5, 1e-6), "on foot straight out, and down by the stairs");

    LSVisitedPath *last = [LSVisitedPath pathWithStreets:[NSArray arrayWithObject:Coordinates(a, 2)] places:Coordinates(places, 2)
                                                  visits:[NSArray arrayWithObjects:NSNull.null, garage, nil] goesOn:[NSArray arrayWithObjects:@1, @0, nil]];
    data = [last manoeuvresWithDistances:DistancesOf(last, &total)];
    parts = data.bytes;
    CHECK(data.length == sizeof *parts && NEAR(parts[0].end, total, 1e-6) && NEAR(LSManoeuvreHeight(parts, 1, total), 9, 1e-9), "at To it stays up");

    LSRouteCoordinate out[2] = {places[1], places[2]};
    LSVisitedPath *from = [LSVisitedPath pathWithStreets:[NSArray arrayWithObject:Coordinates(b, 2)] places:Coordinates(out, 2)
                                                  visits:[NSArray arrayWithObjects:garage, NSNull.null, nil] goesOn:[NSArray arrayWithObjects:@1, @0, nil]];
    data = [from manoeuvresWithDistances:DistancesOf(from, &total)];
    parts = data.bytes;
    CHECK(data.length == sizeof *parts && parts[0].start == 0 && NEAR(LSManoeuvreHeight(parts, 1, 0), 9, 1e-9) && LSManoeuvreHeight(parts, 1, parts[0].end) == 0, "From a garage it starts at the top");

    LSPlaceVisit *lane = [LSPlaceVisit visitWithKind:LSVisitDriveThru floors:1 clockwise:NO];
    path = [LSVisitedPath pathWithStreets:streets places:Coordinates(places, 3) visits:[NSArray arrayWithObjects:NSNull.null, lane, NSNull.null, nil] goesOn:same];
    data = [path manoeuvresWithDistances:DistancesOf(path, &total)];
    parts = data.bytes;
    CHECK(data.length == 2 * sizeof *parts && parts[0].speaker > parts[0].start && parts[0].window > parts[0].speaker && parts[0].window < parts[0].end && isnan(parts[1].speaker) &&
          parts[1].kind == LSVisitDriveThru && NEAR(total - parts[1].end, 595, 0.5), "a drive-thru has two stops and leads back to the street");

    // A shape from somewhere else, as in a file changed by hand.
    LSRouteCoordinate far[4] = {At(3000, 0), At(3040, 0), At(3040, 30), At(3000, 30)};
    NSMutableDictionary *stored = [[garage dictionaryRepresentation] mutableCopy];
    NSMutableArray *list = [NSMutableArray array];
    for (int i = 0; i < 4; i++) { [list addObject:@(far[i].latitude)]; [list addObject:@(far[i].longitude)]; }
    [stored setObject:list forKey:@"outline"];
    LSPlaceVisit *lost = [LSPlaceVisit visitFromDictionary:stored];
    LSVisitedPath *near = [LSVisitedPath pathWithStreets:streets places:Coordinates(places, 3) visits:[NSArray arrayWithObjects:NSNull.null, lost, NSNull.null, nil] goesOn:same];
    double length = 0;
    (void)DistancesOf(near, &length);
    CHECK(lost.outline && length < 3000, "an outline from somewhere else is not driven to (%.0f m)", length);

    data = [path manoeuvresWithDistances:DistancesOf(path, &total)];
    NSData *back = LSManoeuvresFromList(ThroughJSON(LSManoeuvreList(data)), total);
    CHECK([back isEqual:data] || (back.length == data.length && NEAR(((const LSManoeuvre *)back.bytes)[0].window, parts[0].window, 1e-6)), "stored and read back");
    CHECK(!LSManoeuvresFromList(LSManoeuvreList(data), 300) && !LSManoeuvresFromList(@"no", 1000) && !LSManoeuvresFromList([NSArray arrayWithObject:[NSArray arrayWithObject:@1]], 1000), "but not onto a shorter route, nor from nonsense");
}

static void TestVisit(void) {
    CHECK(![LSPlaceVisit visitWithKind:LSVisitPlain floors:1 clockwise:NO] && ![LSPlaceVisit visitWithKind:9 floors:1 clockwise:NO], "an ordinary place has none");
    LSPlaceVisit *garage = [LSPlaceVisit visitWithKind:LSVisitGarage floors:14 clockwise:YES], *gate = [LSPlaceVisit visitWithKind:LSVisitGate floors:3 clockwise:YES];
    CHECK(garage.floors == 10 && garage.isClockwise && garage.hasPath && gate.floors == 1 && !gate.isClockwise && !gate.hasPath, "values are kept in range");
    LSPlaceVisit *read = [LSPlaceVisit visitFromDictionary:ThroughJSON([garage dictionaryRepresentation])];
    CHECK(read.kind == LSVisitGarage && read.floors == 10 && read.isClockwise && !read.isShapeKnown, "round trip");
    CHECK(![LSPlaceVisit visitFromDictionary:@{ @"kind": @"ferry" }] && ![LSPlaceVisit visitFromDictionary:@"garage"], "unknown kinds are ordinary places");
    CHECK(![gate shapeQueryAtLatitude:1 longitude:2] && [[garage shapeQueryAtLatitude:42.36 longitude:-71.06] rangeOfString:@"around:80,42.360000,-71.060000)[building]"].length, "only what has a path asks for a building");
    LSPlaceVisit *lane = [LSPlaceVisit visitWithKind:LSVisitDriveThru floors:1 clockwise:NO];
    CHECK([[lane shapeQueryAtLatitude:1 longitude:2] rangeOfString:@"[service=\"drive-through\"]"].length, "a value with a hyphen needs its quotes, or the server refuses the question");
}

static NSDictionary *Way(const LSRouteCoordinate *points, NSUInteger count, NSDictionary *tags) {
    NSMutableArray *geometry = [NSMutableArray array];
    for (NSUInteger i = 0; i < count; i++) {
        NSMutableDictionary *point = [NSMutableDictionary dictionary];
        [point setObject:@(points[i].latitude) forKey:@"lat"];
        [point setObject:@(points[i].longitude) forKey:@"lon"];
        [geometry addObject:point];
    }
    NSMutableDictionary *way = [NSMutableDictionary dictionary];
    [way setObject:@"way" forKey:@"type"];
    [way setObject:geometry forKey:@"geometry"];
    [way setObject:tags forKey:@"tags"];
    return way;
}
static NSDictionary *Answer(NSArray *elements) { return [NSDictionary dictionaryWithObject:elements forKey:@"elements"]; }

static void TestShape(void) {
    LSRouteCoordinate shop[5] = {At(-10, -10), At(10, -10), At(10, 10), At(-10, 10), At(-10, -10)}, parking[5] = {At(12, -30), At(90, -30), At(90, 30), At(12, 30), At(12, -30)};
    LSRouteCoordinate open[3] = {At(-10, -10), At(10, -10), At(10, 10)}, one[2] = {At(20, -30), At(20, 20)}, two[2] = {At(20, 20), At(-20, 20)}, other[2] = {At(-85, 0), At(-85, 50)};
    NSDictionary *yes = @{ @"building": @"yes" }, *deck = @{ @"building": @"parking" };
    LSPlaceVisit *garage = [LSPlaceVisit visitWithKind:LSVisitGarage floors:5 clockwise:NO], *drive = [LSPlaceVisit visitWithKind:LSVisitDriveThru floors:1 clockwise:NO];
    NSDictionary *answer = Answer([NSArray arrayWithObjects:Way(shop, 5, yes), Way(parking, 5, deck), Way(open, 3, yes), nil]);
    LSPlaceVisit *found = [garage visitByReadingShape:ThroughJSON(answer) latitude:kPlace.latitude longitude:kPlace.longitude];
    CHECK(found.isShapeKnown && found.floors == 5 && found.outline.length == 4 * sizeof *shop && NEAR(((const LSRouteCoordinate *)found.outline.bytes)[1].longitude, parking[1].longitude, 1e-9), "the garage beside the pin, not the shop under it");
    CHECK(NEAR(((const LSRouteCoordinate *)[drive visitByReadingShape:answer latitude:kPlace.latitude longitude:kPlace.longitude].outline.bytes)[1].longitude, shop[1].longitude, 1e-9), "the shop for its drive-thru");
    found = [garage visitByReadingShape:Answer([NSArray array]) latitude:0 longitude:0];
    CHECK(found.isShapeKnown && !found.outline, "nothing there is an answer too");
    NSDictionary *late = @{ @"elements": [NSArray array], @"remark": @"timed out" };
    CHECK(![garage visitByReadingShape:nil latitude:0 longitude:0] && ![garage visitByReadingShape:late latitude:0 longitude:0], "a failed question is none");
    NSDictionary *service = @{ @"highway": @"service", @"service": @"drive-through", @"oneway": @"yes" };
    NSDictionary *plain = @{ @"highway": @"service", @"service": @"drive-through" };
    found = [drive visitByReadingShape:Answer([NSArray arrayWithObjects:Way(two, 2, plain), Way(other, 2, service), Way(one, 2, service), Way(shop, 5, yes), nil]) latitude:kPlace.latitude longitude:kPlace.longitude];
    const LSRouteCoordinate *lane = found.lane.bytes;
    CHECK(found.lane.length == 3 * sizeof *lane && Meters(lane[0], one[0]) < 0.1 && Meters(lane[2], two[1]) < 0.1 && found.laneIsOneWay, "a lane cut in two is put together, the neighbor's left alone (%lu)", (unsigned long)(found.lane.length / sizeof *lane));
    LSPlaceVisit *read = [LSPlaceVisit visitFromDictionary:ThroughJSON([found dictionaryRepresentation])];
    CHECK(read.isShapeKnown && read.lane.length == found.lane.length && read.outline.length == found.outline.length && read.laneIsOneWay && Meters(((const LSRouteCoordinate *)read.lane.bytes)[1], lane[1]) < 0.02, "kept with the place");
    CHECK([garage visitWithShapeOf:found].outline == nil && [drive visitWithShapeOf:found].lane && ![found visitWithShapeOf:nil].isShapeKnown, "a shape goes with its kind");
    LSRouteCoordinate stub[2] = {At(20, 0), At(20, 6)}, mall[5] = {At(-60, -20), At(60, -20), At(60, 20), At(-60, 20), At(-60, -20)};
    LSPlaceVisit *useless = [drive visitByReadingShape:Answer([NSArray arrayWithObjects:Way(stub, 2, plain), Way(mall, 5, yes), nil]) latitude:kPlace.latitude longitude:kPlace.longitude];
    CHECK(useless.isShapeKnown && !useless.lane && !useless.outline, "a stub of a lane and a whole mall are not taken, so nobody is told they are");
    NSMutableDictionary *bad = [[found dictionaryRepresentation] mutableCopy];
    [bad setObject:[NSArray arrayWithObjects:@1, @2, @3, nil] forKey:@"lane"];
    CHECK([LSPlaceVisit visitFromDictionary:bad] && ![LSPlaceVisit visitFromDictionary:bad].lane, "a damaged lane is dropped");
}

static void TestMotion(void) {
    // A straight kilometer with a garage-like crawl from 400 to 600 m and a drive-thru stop at 500 m.
    double along[101], slowStart = 400, slowEnd = 600, slowSpeed = 3, haltAt = 500, wait = 0;
    for (int i = 0; i <= 100; i++) along[i] = i * 10;
    int kind = LSMotionHaltWindow;
    LSMotionFillHalts(&wait, 1, &haltAt, &kind, 7);
    CHECK(wait >= 60 && wait <= 120, "a minute or two at the window (%.1f)", wait);
    LSMotionRoute route = {.cumulative = along, .count = 101, .slowStart = &slowStart, .slowEnd = &slowEnd, .slowSpeed = &slowSpeed, .slowCount = 1};
    LSMotionParams params = {.cruiseSpeed = 14, .substep = 0.1};
    double steady = LSMotionEstimateDuration(&route, &params, 7.3, 1e5);
    CHECK(NEAR(steady, 800.0 / 14 + 200.0 / 3, 0.01), "steady motion changes speed on the spot (%.2f)", steady);
    LSMotionApplyPhysics(&params, LSMotionKindDriving, 1);
    params.smooth = true;
    LSMotionState state;
    LSMotionReset(&state);
    double fastest = 0, after = 0;
    while (!state.finished) {
        LSMotionStep(&route, &params, &state, 0.1);
        if (state.covered > 400.5 && state.covered < 600) fastest = fmax(fastest, state.speed);
        if (state.covered > 700 && state.covered < 800) after = fmax(after, state.speed);
    }
    CHECK(fastest < 3.4 && NEAR(after, 14, 0.01), "braking before it, fast again after it (%.2f, %.2f)", fastest, after);
    params.variation = 0.22; params.variationSeed = 3;
    LSMotionReset(&state);
    double creep = 0, least = INFINITY;
    while (!state.finished) {
        LSMotionStep(&route, &params, &state, 0.1);
        if (state.covered > 401 && state.covered < 600) { creep = fmax(creep, state.speed); least = fmin(least, state.speed); }
    }
    CHECK(creep <= 3 + 1e-9 && least < 2.99 && least > 2.3, "a varying speed varies below the most to go there (%.2f to %.2f)", least, creep);
    params.variation = 0;
    params.cruiseSpeed = 1.4;
    params.smooth = false;
    CHECK(NEAR(LSMotionEstimateDuration(&route, &params, 1, 1e5), 1000 / 1.4, 0.01), "who walks is not made faster");
    params.cruiseSpeed = 14;
    route.haltDistance = &haltAt; route.haltWait = &wait; route.haltCount = 1;
    CHECK(NEAR(LSMotionEstimateDuration(&route, &params, 1, 1e5), steady + wait, 0.01), "the stop comes on top");
}

static void TestStick(void) {
    LSStickParams params = {.fastest = 1.4, .acceleration = 1, .deceleration = 2};
    LSStickState state = {.latitude = 42.36, .longitude = -71.06};
    for (int i = 0; i < 200; i++) LSStickStep(&state, &params, 1, 0, 0.05);
    CHECK(NEAR(LSStickSpeed(&state), 1.4, 1e-9) && NEAR(state.heading, 90, 1e-9), "all the way right is east at full speed");
    CHECK(NEAR((state.longitude + 71.06) * kPerDegree * cos(42.36 * M_PI / 180), state.moved, 1e-3) && state.moved > 12.5 && state.moved < 14 && NEAR(state.latitude, 42.36, 1e-12), "and that many meters (%.2f)", state.moved);
    for (int i = 0; i < 100; i++) LSStickStep(&state, &params, 0, 0, 0.05);
    double held = state.moved;
    LSStickStep(&state, &params, 0, 0, 0.05);
    CHECK(LSStickSpeed(&state) == 0 && state.moved == held && NEAR(state.heading, 90, 1e-9), "let go it stops, and still faces east");
    for (int i = 0; i < 100; i++) LSStickStep(&state, &params, 3, 3, 0.05);
    CHECK(NEAR(LSStickSpeed(&state), 1.4, 1e-9) && NEAR(state.heading, 45, 1e-6), "never faster in a corner of the stick");
    LSStickStep(&state, &params, NAN, 1, 0.05);
    LSStickStep(&state, &params, 1, 1, NAN);
    CHECK(isfinite(state.latitude) && isfinite(state.longitude), "nonsense from a stick moves nothing");
    state = (LSStickState){.latitude = 0, .longitude = 179.9999};
    params.fastest = 50; params.acceleration = 100;
    for (int i = 0; i < 100; i++) LSStickStep(&state, &params, 1, 0, 0.1);
    CHECK(state.longitude < -179.99, "across the date line (%.4f)", state.longitude);
    params.variation = 0.2; params.fastest = 3;
    state = (LSStickState){.latitude = 10};
    double low = INFINITY, high = 0;
    for (int i = 0; i < 4000; i++) { LSStickStep(&state, &params, 0, 1, 0.1); if (i > 20) { low = fmin(low, LSStickSpeed(&state)); high = fmax(high, LSStickSpeed(&state)); } }
    CHECK(high - low > 0.3 && low > 2.3 && high < 3.7, "a pace drifts like a person's (%.2f to %.2f)", low, high);
    double x = 0.1, y = 0.05;
    LSStickShape(&x, &y);
    CHECK(x == 0 && y == 0, "a thumb resting on it is no direction");
    x = 0; y = -0.97;
    LSStickShape(&x, &y);
    CHECK(x == 0 && NEAR(y, -1, 1e-9), "full a little before the rim");
    x = 0.55; y = 0;
    LSStickShape(&x, &y);
    CHECK(NEAR(x, 0.5, 1e-9), "half in between (%.3f)", x);
    bool rim = false;
    CHECK(!LSStickReachesRim(&rim, 0.5) && LSStickReachesRim(&rim, 1) && !LSStickReachesRim(&rim, 1), "the rim is reached once");
    CHECK(!LSStickReachesRim(&rim, 0.95) && !LSStickReachesRim(&rim, 1), "a trembling thumb does not reach it again");
    CHECK(!LSStickReachesRim(&rim, 0.8) && LSStickReachesRim(&rim, 1), "coming back a little and out again does");
    CHECK(!LSStickReachesRim(&rim, 0) && !LSStickReachesRim(&rim, NAN) && !rim, "let go, it starts over");
    rim = false;
    x = 0; y = 0.97;
    LSStickShape(&x, &y);
    CHECK(LSStickReachesRim(&rim, hypot(x, y)), "a real stick that stops short of its rim gets there too");
    LSStickState polar = {.latitude = 87, .longitude = 10};
    LSStickParams walk = {.fastest = 100, .acceleration = 50, .deceleration = 50};
    for (int i = 0; i < 100; i++) LSStickStep(&polar, &walk, 0, 1, 0.1);
    CHECK(NEAR(polar.latitude, 87, 1e-9), "beyond 85 degrees it neither goes on nor jumps back (%.4f)", polar.latitude);
    for (int i = 0; i < 100; i++) LSStickStep(&polar, &walk, 0, -1, 0.1);
    CHECK(polar.latitude < 87 && polar.latitude > 86.9, "but it comes back (%.4f)", polar.latitude);
    CHECK(!strcmp(LSStickDirection(350), "north") && !strcmp(LSStickDirection(46), "northeast") && !strcmp(LSStickDirection(-90), "west") && !strcmp(LSStickDirection(NAN), "north"), "directions by name");
}

int main(void) {
    @autoreleasepool {
        TestGarage();
        TestDriveThru();
        TestPath();
        TestVisit();
        TestShape();
        TestMotion();
        TestStick();
        printf("visit_tests: %d checks, %d failures\n", checks, failures);
    }
    return failures ? 1 : 0;
}
