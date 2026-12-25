// Host tests for laying OpenStreetMap's limits, lights, signs and tunnels along a route.
// Build with Tests/run.sh.
#import <Foundation/Foundation.h>
#import "../Source/LSRoadData.h"
#include <math.h>
#include <string.h>

static int failures = 0, checks = 0;
#define CHECK(cond, ...) do { checks++; if (!(cond)) { failures++; fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__); fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); } } while (0)
#define NEAR(a, b, eps) (fabs((a) - (b)) <= (eps))

static const double kLat = 48.0, kPerDegree = 111194.9;
static double East(double meters) { return 11.0 + meters / (kPerDegree * cos(kLat * M_PI / 180.0)); }
static double North(double meters) { return kLat + meters / kPerDegree; }
static id ThroughJSON(id object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
    return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
}

static void TestPolyline(void) {
    // Google's own example, with one more digit.
    double lat[] = {38.5, 40.7, 43.252}, lon[] = {-120.2, -120.95, -126.453};
    char text[100];
    size_t length = LSRoadEncodePolyline(lat, lon, 3, text, sizeof text);
    CHECK(length == strlen(text) && !strcmp(text, "_izlhA~rlgdF_{geC~ywl@_kwzCn`{nI"), "six digit polyline: %s", text);
    CHECK(LSRoadEncodePolyline(lat, lon, 3, text, 20) == 0, "no room, no text");
}

static void TestSampling(void) {
    double lat[] = {0, 0, 0}, lon[] = {179.999, -179.999, -179.998}, along[] = {0, 222.4, 333.6};
    double at[20], outLat[20], outLon[20];
    size_t count = LSRoadSamplePath(lat, lon, along, 3, 0, 333.6, 40, NULL, NULL, NULL);
    CHECK(count == 10, "a point at least every 40 m (%zu)", count);
    LSRoadSamplePath(lat, lon, along, 3, 0, 333.6, 40, at, outLat, outLon);
    CHECK(at[0] == 0 && NEAR(at[9], 333.6, 1e-9) && NEAR(outLon[9], -179.998, 1e-9), "from the first point to the last");
    BOOL near = YES;
    for (size_t i = 0; i < count; i++) near = near && fabs(outLon[i]) > 179.99;
    CHECK(near, "the date line is crossed, not gone around");
    CHECK(LSRoadSamplePath(lat, lon, along, 3, 100, 100, 40, NULL, NULL, NULL) == 0, "nothing in an empty part");
}

static void TestEdges(void) {
    LSRoadEdge edges[4] = {{100, 50, 40, NO, NO}, {50, 50, 40, NO, YES}, {150, 30, 25, YES, NO}, {100, NAN, 60, NO, NO}};
    // 0 to 400 m, a point every 80 m.
    LSRoadSample samples[6] = {{0, 0, 0}, {80, 0, 0.8}, {160, 2, 1.0 / 15}, {240, 2, 0.6}, {320, 3, 0.2}, {400, 3, 1}};
    double starts[4], ends[4];
    LSRoadPlaceEdges(samples, 6, edges, 4, starts, ends);
    CHECK(NEAR(starts[0], 0, 1e-9) && NEAR(ends[0], 100, 0.01) && NEAR(ends[1], 150, 0.01) && NEAR(ends[2], 300, 0.01) && NEAR(ends[3], 400, 0.01),
          "edges land between the points (%.1f %.1f %.1f %.1f)", ends[0], ends[1], ends[2], ends[3]);
    CHECK(starts[1] == ends[0] && starts[2] == ends[1] && starts[3] == ends[2], "without gaps");
    LSRoadLimit limits[4];
    size_t count = LSRoadLimits(edges, starts, ends, 4, limits);
    CHECK(count == 3 && limits[0].kmh == 50 && NEAR(limits[0].end, 150, 0.01) && limits[1].kmh == 30 && limits[2].kmh == 60 && !limits[2].posted && limits[1].posted,
          "equal limits join, an unposted road plays at its usual speed (%zu)", count);
    LSRoadTunnel tunnels[4];
    CHECK(LSRoadTunnels(edges, starts, ends, 4, tunnels) == 1 && NEAR(tunnels[0].start, 150, 0.01), "a tunnel");
    LSRoadMark marks[4];
    CHECK(LSRoadLights(edges, starts, ends, 4, marks) == 1 && NEAR(marks[0].at, 138, 0.01), "lights at an edge's end are waited for before it");
    // The map loses the road for a while.
    samples[2].edge = -1; samples[3].edge = -1;
    LSRoadPlaceEdges(samples, 6, edges, 4, starts, ends);
    CHECK(NEAR(ends[0], 80, 0.01) && isnan(starts[1]) && isnan(starts[2]) && NEAR(starts[3], 320, 0.01), "nothing is made up where the map has no street");
    CHECK(LSRoadLimits(edges, starts, ends, 4, limits) == 2, "and its limits are unknown");
}

static void TestShortSections(void) {
    LSRoadEdge edges[5] = {{200, 50, 50, NO, NO}, {20, 100, 90, NO, NO}, {200, 50, 50, NO, NO}, {20, NAN, 15, NO, NO}, {200, 50, 50, NO, NO}};
    double starts[5] = {0, 200, 220, 420, 440}, ends[5] = {200, 220, 420, 440, 640};
    LSRoadLimit limits[5];
    size_t count = LSRoadLimits(edges, starts, ends, 5, limits);
    CHECK(count == 1 && limits[0].kmh == 50 && NEAR(limits[0].end, 640, 1e-9), "20 m of another road change nothing (%zu)", count);
    edges[3].limit = 15;
    count = LSRoadLimits(edges, starts, ends, 5, limits);
    CHECK(count == 3 && limits[1].kmh == 15, "unless a sign says to slow down (%zu)", count);
    edges[3].limit = 1000;
    edges[3].length = 300; ends[3] = 720; starts[4] = 720; ends[4] = 920;
    count = LSRoadLimits(edges, starts, ends, 5, limits);
    CHECK(count == 3 && limits[1].kmh == 130, "no limit is driven at 130 km/h (%.0f)", limits[1].kmh);
}

static void TestNodes(void) {
    // East for 500 m, a point every 50 m, with junctions at 100, 300 and 500 m.
    double lat[11], lon[11], along[11];
    for (int i = 0; i < 11; i++) { lat[i] = kLat; lon[i] = East(i * 50); along[i] = i * 50; }
    double junctions[] = {100, 300, 500};
    LSRoadNode nodes[] = {
        {kLat, East(100), LSMotionHaltLight, NO},            // On a junction.
        {North(4), East(290), LSMotionHaltStopSign, YES},    // Just before one: ours.
        {North(-4), East(310), LSMotionHaltStopSign, YES},   // Just past it: for those coming.
        {kLat, East(400), LSMotionHaltGate, NO},
        {North(40), East(200), LSMotionHaltLight, NO},       // Another street.
    };
    LSRoadMark marks[20];
    size_t count = LSRoadPlaceNodes(nodes, 5, lat, lon, along, 11, 0, 500, junctions, 3, marks, 20);
    count = LSRoadTidyMarks(marks, count, 500);
    CHECK(count == 3, "three of five count (%zu)", count);
    CHECK(marks[0].kind == LSMotionHaltLight && NEAR(marks[0].at, 88, 0.5), "the light's line is before the junction (%.1f)", marks[0].at);
    CHECK(marks[1].kind == LSMotionHaltStopSign && NEAR(marks[1].at, 289, 0.5), "our stop sign where it stands (%.1f)", marks[1].at);
    CHECK(marks[2].kind == LSMotionHaltGate && NEAR(marks[2].at, 397, 0.5), "the gate (%.1f)", marks[2].at);
    CHECK(LSRoadPlaceNodes(nodes, 5, lat, lon, along, 11, 200, 350, junctions, 3, marks, 20) == 1, "only on the part asked for");
    // Out and back: the light is met twice.
    double backLon[21], backLat[21], backAlong[21];
    for (int i = 0; i < 21; i++) { backLat[i] = kLat; backLon[i] = East(i <= 10 ? i * 50 : (20 - i) * 50); backAlong[i] = i * 50; }
    CHECK(LSRoadPlaceNodes(nodes, 1, backLat, backLon, backAlong, 21, 0, 1000, NULL, 0, marks, 20) == 2, "a light passed twice counts twice");

    LSRoadMark many[] = {{900, LSMotionHaltLight}, {100, LSMotionHaltLight}, {130, LSMotionHaltLight}, {158, LSMotionHaltLight}, {200, LSMotionHaltLight},
                         {190, LSMotionHaltStopSign}, {400, LSMotionHaltStopSign}, {410, LSMotionHaltStopSign}, {2, LSMotionHaltLight}, {995, LSMotionHaltStopSign}, {600, 7}};
    count = LSRoadTidyMarks(many, 11, 1000);
    CHECK(count == 4 && many[0].at == 100 && many[1].at == 200 && many[2].at == 400 && many[3].at == 900, "one per junction, in order, none at the ends (%zu)", count);
}

// Two streets answered the way Valhalla and Overpass answer.
static void TestPiece(void) {
    double line[] = {kLat, East(0), kLat, East(400), kLat, East(799)};
    NSData *coordinates = [NSData dataWithBytes:line length:sizeof line];
    NSArray *pieces = [LSRoadPiece piecesForCoordinates:coordinates];
    CHECK(pieces.count == 1 && NEAR([(LSRoadPiece *)[pieces objectAtIndex:0] length], 800, 2), "a short drive is one piece");
    LSRoadPiece *piece = [pieces objectAtIndex:0];
    NSDictionary *body = [NSJSONSerialization JSONObjectWithData:[piece matchBody] options:0 error:NULL];
    CHECK([[body objectForKey:@"costing"] isEqual:@"auto"] && [[body objectForKey:@"encoded_polyline"] length] > 40 && body.count == 4, "the question holds the line and nothing else");
    NSDictionary *empty = @{ @"edges": @[], @"matched_points": @[] };
    CHECK(![piece readMatch:nil] && ![piece readMatch:@{ @"error": @"x" }] && ![piece readMatch:empty], "an error is no answer");
    CHECK([piece nodeQuery] == nil, "nothing to ask before the streets are known");
    NSMutableArray *points = [NSMutableArray array];
    for (int i = 0; i <= 20; i++) {
        double at = i * 40;
        [points addObject:@{ @"type": @"matched", @"edge_index": @(at < 400 ? 0 : 1), @"distance_along_edge": @(at < 400 ? at / 400 : (at - 400) / 400) }];
    }
    NSArray *edges = @[ @{ @"length": @0.4, @"speed": @35, @"speed_limit": @50, @"tunnel": @0, @"way_id": @11, @"traffic_signal": @0, @"end_node": @{ @"traffic_signal": @1 } },
                        @{ @"length": @0.4, @"speed": @70, @"speed_limit": @"unlimited", @"tunnel": @1, @"way_id": @12 } ];
    NSDictionary *few = @{ @"edges": edges, @"matched_points": [points subarrayWithRange:NSMakeRange(0, 5)] };
    NSDictionary *full = @{ @"units": @"kilometers", @"edges": edges, @"matched_points": points };
    CHECK(![piece readMatch:few], "too few points are no answer");
    CHECK([piece readMatch:ThroughJSON(full)], "a full answer is");
    LSRoadData *road = [piece roadData];
    const LSRoadLimit *limits = [road limits].bytes;
    CHECK([road limits].length == 2 * sizeof(LSRoadLimit) && limits[0].kmh == 50 && NEAR(limits[0].end, 400, 2) && limits[1].kmh == 130, "limits along the leg");
    CHECK(road.tunnelCount == 1 && [road countOfKind:LSMotionHaltLight] == 1 && ![road hasSigns], "a tunnel, and lights without the second server");
    CHECK([[piece nodeQuery] rangeOfString:@"way(id:11,12)"].location != NSNotFound, "asks for those streets: %s", [piece nodeQuery].UTF8String);
    NSDictionary *late = @{ @"remark": @"runtime error: timed out", @"elements": @[] };
    CHECK(![piece readNodes:late], "a server out of time is no answer");
    NSArray *nodes = @[ @{ @"type": @"node", @"lat": @(kLat), @"lon": @(East(400)), @"tags": @{ @"highway": @"traffic_signals" } },
                        @{ @"type": @"node", @"lat": @(kLat), @"lon": @(East(200)), @"tags": @{ @"highway": @"traffic_signals", @"traffic_signals": @"ramp_meter" } },
                        @{ @"type": @"node", @"lat": @(kLat), @"lon": @(East(150)), @"tags": @{ @"highway": @"stop", @"stop": @"minor" } },
                        @{ @"type": @"node", @"lat": @(kLat), @"lon": @(East(650)), @"tags": @{ @"highway": @"stop", @"direction": @"forward" } },
                        @{ @"type": @"node", @"lat": @(kLat), @"lon": @(East(600)), @"tags": @{ @"barrier": @"gate", @"open": @"yes" } },
                        @{ @"type": @"node", @"lat": @(kLat), @"lon": @(East(700)), @"tags": @{ @"barrier": @"lift_gate" } },
                        @{ @"type": @"node", @"lat": @"x" }, @5 ];
    CHECK([piece readNodes:ThroughJSON(@{ @"elements": nodes })], "nodes are read");
    road = [piece roadData];
    CHECK([road hasSigns] && [road countOfKind:LSMotionHaltLight] == 1 && [road countOfKind:LSMotionHaltStopSign] == 1 && [road countOfKind:LSMotionHaltGate] == 1,
          "one light, one stop sign, one gate (%lu %lu %lu)", (unsigned long)[road countOfKind:0], (unsigned long)[road countOfKind:1], (unsigned long)[road countOfKind:2]);
    CHECK(NEAR([road postedDistance], 800, 3) && NEAR([road knownDistance], 800, 3), "how much is known");
    CHECK([LSRoadPiece piecesForCoordinates:[NSData data]].count == 0, "no line, no pieces");
    double far[] = {48, 11, 50, 11};
    CHECK([LSRoadPiece piecesForCoordinates:[NSData dataWithBytes:far length:sizeof far]].count == 3, "222 km are three pieces");
}

static void TestStorage(void) {
    LSRoadLimit limits[] = {{0, 500.04, 50, YES}, {500.04, 900, 31.07, NO}};
    LSRoadMark marks[] = {{120, LSMotionHaltLight}, {480, LSMotionHaltStopSign}};
    LSRoadTunnel tunnels[] = {{600, 800}};
    LSRoadData *road = [LSRoadData dataWithLimits:[NSData dataWithBytes:limits length:sizeof limits] marks:[NSData dataWithBytes:marks length:sizeof marks]
                                          tunnels:[NSData dataWithBytes:tunnels length:sizeof tunnels] signs:YES date:[NSDate dateWithTimeIntervalSince1970:1.8e9]];
    LSRoadData *back = [LSRoadData dataFromDictionary:ThroughJSON([road dictionaryRepresentation])];
    const LSRoadLimit *read = [back limits].bytes;
    CHECK([back limits].length == sizeof limits && NEAR(read[0].end, 500, 0.06) && read[0].posted && NEAR(read[1].kmh, 31.1, 0.05) && !read[1].posted, "limits survive the file");
    CHECK([[back marks] isEqualToData:[road marks]] && [[back tunnels] isEqualToData:[road tunnels]] && [back hasSigns], "so do marks and tunnels");
    CHECK(NEAR([[back date] timeIntervalSince1970], 1.8e9, 0.01), "and the day");
    CHECK([[back limits] isEqualToData:[road limits]], "bit for bit, or a resumed route would meet its lights elsewhere");
    double odd = 1234.4567;
    LSRoadMark light = {odd, LSMotionHaltLight};
    LSRoadData *one = [LSRoadData dataWithLimits:[NSData data] marks:[NSData dataWithBytes:&light length:sizeof light] tunnels:[NSData data] signs:YES date:nil];
    LSRoadData *moved = [LSRoadData dataByJoining:@[ one ] offsets:@[ @333.3333 ]];
    CHECK([[[LSRoadData dataFromDictionary:ThroughJSON([moved dictionaryRepresentation])] marks] isEqualToData:[moved marks]], "also after legs were joined");
    CHECK([one isComplete] && ![one isPartial] && ![[one partialData] isComplete], "a gap is known");
    LSRoadData *gap = [LSRoadData dataByJoining:@[ one, [one partialData] ] offsets:@[ @0, @2000 ]];
    CHECK([gap isPartial] && [[LSRoadData dataFromDictionary:ThroughJSON([gap dictionaryRepresentation])] isPartial], "and stays known");
    CHECK([LSRoadData dataFromDictionary:@"x"] == nil, "text is no road data");
    NSDictionary *bad = @{ @"limits": @[ @[ @0, @100, @50, @1 ], @[ @50, @200, @50, @1 ], @[ @100, @90, @50, @1 ], @[ @100, @200, @900, @1 ], @[ @100, @"b", @50, @1 ], @[ @100, @300, @70, @0 ] ],
                           @"marks": @[ @[ @50, @0 ], @[ @40, @0 ], @[ @60, @9 ], @[ @70, @2 ] ], @"tunnels": @[ @[ @10, @5 ], @[ @10, @50 ] ] };
    back = [LSRoadData dataFromDictionary:bad];
    CHECK([back limits].length == 2 * sizeof(LSRoadLimit) && [back marks].length == 2 * sizeof(LSRoadMark) && back.tunnelCount == 1, "damaged entries are left out");
    LSRoadData *both = [LSRoadData dataByJoining:@[ road, back ] offsets:@[ @0, @900 ]];
    read = [both limits].bytes;
    CHECK([both limits].length == 4 * sizeof(LSRoadLimit) && read[2].start == 900 && ![both hasSigns], "legs join, each moved along");
    CHECK([LSRoadData dataByJoining:@[] offsets:@[]] == nil, "nothing joined is nothing");
}

int main(void) {
    @autoreleasepool {
        TestPolyline();
        TestSampling();
        TestEdges();
        TestShortSections();
        TestNodes();
        TestPiece();
        TestStorage();
        printf("road_tests: %d checks, %d failures\n", checks, failures);
    }
    return failures ? 1 : 0;
}
