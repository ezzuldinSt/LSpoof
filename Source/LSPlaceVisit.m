#import "LSPlaceVisit.h"
#include <math.h>

static const NSUInteger kLSMostOutlinePoints = 400;
// How far around a place its building and its lane are looked for, in meters. The map measures to
// the walls, and the middle of a big garage is well inside of them.
static const double kLSBuildingReach = 80, kLSLaneReach = 90, kLSNearBuilding = 40;

static NSString *LSVisitName(int kind) {
    switch (kind) {
        case LSVisitGarage: return @"garage";
        case LSVisitDriveThru: return @"drive-thru";
        case LSVisitGate: return @"gate";
        default: return nil;
    }
}

static id LSVisitNumber(id value) {
    return [value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]) ? value : nil;
}

static NSArray *LSCoordinateList(NSData *points) {
    NSUInteger count = points.length / sizeof(LSRouteCoordinate);
    const LSRouteCoordinate *values = points.bytes;
    NSMutableArray *list = [NSMutableArray arrayWithCapacity:2 * count];
    // A centimeter is close enough.
    for (NSUInteger index = 0; index < count; index++) {
        [list addObject:@(round(values[index].latitude * 1e7) / 1e7)];
        [list addObject:@(round(values[index].longitude * 1e7) / 1e7)];
    }
    return list;
}
static NSData *LSCoordinatesFromList(id list, NSUInteger least) {
    if (![list isKindOfClass:NSArray.class] || [list count] % 2 || [list count] < 2 * least || [list count] > 2 * kLSMostOutlinePoints) return nil;
    NSMutableData *points = [NSMutableData dataWithLength:[list count] / 2 * sizeof(LSRouteCoordinate)];
    LSRouteCoordinate *values = points.mutableBytes;
    for (NSUInteger index = 0; index < [list count] / 2; index++) {
        id latitude = LSVisitNumber([list objectAtIndex:2 * index]), longitude = LSVisitNumber([list objectAtIndex:2 * index + 1]);
        if (!latitude || !longitude) return nil;
        values[index] = (LSRouteCoordinate){[latitude doubleValue], [longitude doubleValue]};
        if (!LSRouteCoordinateIsValid(values[index])) return nil;
    }
    return points;
}

@interface LSPlaceVisit (LSShapes)
- (void)dropUselessShapes;
- (LSPlaceVisit *)visitNear:(LSRouteCoordinate)place;
@end

@implementation LSPlaceVisit
+ (instancetype)visitWithKind:(int)kind floors:(int)floors clockwise:(BOOL)clockwise {
    if (!LSVisitName(kind)) return nil;
    LSPlaceVisit *visit = [[self alloc] init];
    visit->_kind = kind;
    visit->_floors = kind == LSVisitGarage ? MAX(1, MIN(LSGarageMostFloors, floors)) : 1;
    visit->_clockwise = kind != LSVisitGate && clockwise;
    return visit;
}
- (id)copyWithZone:(NSZone *)zone { (void)zone; return self; }
- (int)kind { return _kind; }
- (int)floors { return _floors; }
- (BOOL)isClockwise { return _clockwise; }
- (BOOL)hasPath { return _kind == LSVisitGarage || _kind == LSVisitDriveThru; }
- (NSData *)outline { return _outline; }
- (NSData *)lane { return _lane; }
- (BOOL)laneIsOneWay { return _laneIsOneWay; }
- (BOOL)isShapeKnown { return _shapeKnown; }
- (instancetype)visitWithShapeOf:(LSPlaceVisit *)other {
    LSPlaceVisit *visit = [LSPlaceVisit visitWithKind:_kind floors:_floors clockwise:_clockwise];
    if (!other || other->_kind != _kind) return visit;
    visit->_shapeKnown = other->_shapeKnown;
    visit->_outline = other->_outline;
    visit->_lane = other->_lane;
    visit->_laneIsOneWay = other->_laneIsOneWay;
    return visit;
}

- (NSDictionary *)dictionaryRepresentation {
    NSMutableDictionary *dictionary = [NSMutableDictionary dictionary];
    [dictionary setObject:LSVisitName(_kind) forKey:@"kind"];
    if (_kind == LSVisitGarage) [dictionary setObject:@(_floors) forKey:@"floors"];
    if (_clockwise) [dictionary setObject:[NSNumber numberWithBool:YES] forKey:@"clockwise"];
    if (_shapeKnown) [dictionary setObject:[NSNumber numberWithBool:YES] forKey:@"shape"];
    if (_outline) [dictionary setObject:LSCoordinateList(_outline) forKey:@"outline"];
    if (_lane) [dictionary setObject:LSCoordinateList(_lane) forKey:@"lane"];
    if (_lane && _laneIsOneWay) [dictionary setObject:[NSNumber numberWithBool:YES] forKey:@"oneWay"];
    return dictionary;
}
+ (instancetype)visitFromDictionary:(id)dictionary {
    if (![dictionary isKindOfClass:NSDictionary.class]) return nil;
    id name = [dictionary objectForKey:@"kind"];
    int kind = LSVisitPlain;
    for (int each = LSVisitGarage; each <= LSVisitGate; each++) if ([LSVisitName(each) isEqual:name]) kind = each;
    id floors = LSVisitNumber([dictionary objectForKey:@"floors"]);
    double floor = floors ? MAX(1, MIN((double)LSGarageMostFloors, [floors doubleValue])) : 1;
    LSPlaceVisit *visit = [self visitWithKind:kind floors:(int)floor clockwise:[LSVisitNumber([dictionary objectForKey:@"clockwise"]) boolValue]];
    if (!visit.hasPath) return visit;
    visit->_shapeKnown = [LSVisitNumber([dictionary objectForKey:@"shape"]) boolValue];
    visit->_outline = LSCoordinatesFromList([dictionary objectForKey:@"outline"], 3);
    visit->_lane = kind == LSVisitDriveThru ? LSCoordinatesFromList([dictionary objectForKey:@"lane"], 2) : nil;
    visit->_laneIsOneWay = visit->_lane && [LSVisitNumber([dictionary objectForKey:@"oneWay"]) boolValue];
    [visit dropUselessShapes];
    return visit;
}

#pragma mark - The real building

- (NSString *)shapeQueryAtLatitude:(double)latitude longitude:(double)longitude {
    if (!self.hasPath) return nil;
    NSString *at = [NSString stringWithFormat:@"%.6f,%.6f", latitude, longitude];
    NSMutableString *query = [NSMutableString stringWithFormat:@"[out:json][timeout:20];(way(around:%.0f,%@)[building];", kLSBuildingReach, at];
    if (_kind == LSVisitGarage) [query appendFormat:@"way(around:%.0f,%@)[amenity=parking][parking~\"multi-storey|underground\"];", kLSBuildingReach, at];
    else [query appendFormat:@"way(around:%.0f,%@)[highway=service][service=\"drive-through\"];", kLSLaneReach, at];
    [query appendString:@");out geom 120;"];
    return query;
}

// The points of a way, or nil.
static NSData *LSWayPoints(NSDictionary *way) {
    id geometry = [way objectForKey:@"geometry"];
    if (![geometry isKindOfClass:NSArray.class] || [geometry count] < 2 || [geometry count] > kLSMostOutlinePoints) return nil;
    NSMutableData *points = [NSMutableData data];
    for (id entry in geometry) {
        if (![entry isKindOfClass:NSDictionary.class]) return nil;
        id latitude = LSVisitNumber([entry objectForKey:@"lat"]), longitude = LSVisitNumber([entry objectForKey:@"lon"]);
        LSRouteCoordinate point = {[latitude doubleValue], [longitude doubleValue]};
        if (!latitude || !longitude || !LSRouteCoordinateIsValid(point)) return nil;
        [points appendBytes:&point length:sizeof point];
    }
    return points;
}
static NSString *LSTag(NSDictionary *way, NSString *key) {
    id tags = [way objectForKey:@"tags"], value = [tags isKindOfClass:NSDictionary.class] ? [tags objectForKey:key] : nil;
    return [value isKindOfClass:NSString.class] ? value : nil;
}
static NSData *LSTurnedAround(NSData *points) {
    NSUInteger count = points.length / sizeof(LSRouteCoordinate);
    NSMutableData *turned = [NSMutableData dataWithLength:points.length];
    const LSRouteCoordinate *from = points.bytes;
    LSRouteCoordinate *to = turned.mutableBytes;
    for (NSUInteger index = 0; index < count; index++) to[index] = from[count - 1 - index];
    return turned;
}
static BOOL LSSameSpot(LSRouteCoordinate a, LSRouteCoordinate b) {
    return fabs(a.latitude - b.latitude) < 5e-7 && fabs(a.longitude - b.longitude) < 5e-7;
}

- (instancetype)visitByReadingShape:(id)json latitude:(double)latitude longitude:(double)longitude {
    id elements = [json isKindOfClass:NSDictionary.class] ? [json objectForKey:@"elements"] : nil;
    // A server that gave up half-way says so in a remark.
    if (![elements isKindOfClass:NSArray.class] || [json objectForKey:@"remark"]) return nil;
    LSRouteCoordinate place = {latitude, longitude};
    LSPlaceVisit *visit = [LSPlaceVisit visitWithKind:_kind floors:_floors clockwise:_clockwise];
    visit->_shapeKnown = YES;
    double best = INFINITY;
    NSMutableArray *lanes = [NSMutableArray array];
    for (id way in elements) {
        if (![way isKindOfClass:NSDictionary.class]) continue;
        NSData *points = LSWayPoints(way);
        NSUInteger count = points.length / sizeof(LSRouteCoordinate);
        const LSRouteCoordinate *values = points.bytes;
        if (!points) continue;
        if ([LSTag(way, @"service") isEqual:@"drive-through"]) {
            NSString *oneWay = LSTag(way, @"oneway");
            BOOL against = [oneWay isEqual:@"-1"];
            NSMutableDictionary *lane = [NSMutableDictionary dictionary];
            [lane setObject:against ? LSTurnedAround(points) : points forKey:@"points"];
            [lane setObject:[NSNumber numberWithBool:against || [oneWay isEqual:@"yes"]] forKey:@"oneWay"];
            [lanes addObject:lane];
            continue;
        }
        if (count < 4 || !LSSameSpot(values[0], values[count - 1])) continue;
        BOOL parking = [LSTag(way, @"amenity") isEqual:@"parking"] || [LSTag(way, @"building") isEqual:@"parking"];
        double away = LSOutlineContains(values, count - 1, place) ? 0 : LSOutlineDistance(values, count - 1, place);
        // A pin at the entrance belongs to the garage beside it rather than to the shop it touches.
        double score = away + (_kind == LSVisitGarage && !parking ? 25 : 0) + (away > 0 ? 5 : 0);
        if (away > kLSNearBuilding || !(score < best)) continue;
        best = score;
        // The first point again at the end adds nothing.
        visit->_outline = [points subdataWithRange:NSMakeRange(0, (count - 1) * sizeof *values)];
    }
    if (_kind == LSVisitDriveThru && lanes.count) [visit takeLaneFrom:lanes near:place];
    [visit dropUselessShapes];
    return visit;
}

// What would not be driven around is not kept, so the menu never claims it.
- (void)dropUselessShapes {
    if (_lane && !LSLaneIsUsable(_lane.bytes, _lane.length / sizeof(LSRouteCoordinate))) { _lane = nil; _laneIsOneWay = NO; }
    if (_kind == LSVisitDriveThru && _outline && !LSOutlineIsSmall(_outline.bytes, _outline.length / sizeof(LSRouteCoordinate))) _outline = nil;
}

// The same visit without a shape that belongs to somewhere else, as a file changed by hand can have.
- (LSPlaceVisit *)visitNear:(LSRouteCoordinate)place {
    for (NSData *shape in [NSArray arrayWithObjects:_outline ?: _lane, _lane, nil]) {
        const LSRouteCoordinate *points = shape.bytes;
        NSUInteger count = shape.length / sizeof *points;
        if (!LSOutlineContains(points, count, place) && LSOutlineDistance(points, count, place) > 2 * kLSBuildingReach) return [self visitWithShapeOf:nil];
    }
    return self;
}

// The lane nearest to the place, with the pieces the map cut it into put together again.
- (void)takeLaneFrom:(NSMutableArray *)lanes near:(LSRouteCoordinate)place {
    NSUInteger nearest = NSNotFound;
    double best = kLSNearBuilding * 1.5;
    for (NSUInteger index = 0; index < lanes.count; index++) {
        NSData *points = [[lanes objectAtIndex:index] objectForKey:@"points"];
        const LSRouteCoordinate *values = points.bytes;
        for (NSUInteger point = 1; point < points.length / sizeof *values; point++) {
            double away = LSOutlineDistance(values + point - 1, 2, place);
            if (away < best) { best = away; nearest = index; }
        }
    }
    if (nearest == NSNotFound) return;
    NSMutableData *lane = [[[lanes objectAtIndex:nearest] objectForKey:@"points"] mutableCopy];
    BOOL oneWay = [[[lanes objectAtIndex:nearest] objectForKey:@"oneWay"] boolValue];
    [lanes removeObjectAtIndex:nearest];
    for (BOOL grew = YES; grew;) {
        grew = NO;
        for (NSUInteger index = 0; index < lanes.count && !grew; index++) {
            NSDictionary *piece = [lanes objectAtIndex:index];
            NSData *points = [piece objectForKey:@"points"];
            BOOL pieceOneWay = [[piece objectForKey:@"oneWay"] boolValue];
            for (int turned = 0; turned < (pieceOneWay && oneWay ? 1 : 2) && !grew; turned++) {
                NSData *next = turned ? LSTurnedAround(points) : points;
                const LSRouteCoordinate *values = next.bytes, *have = lane.bytes;
                NSUInteger count = next.length / sizeof *values, last = lane.length / sizeof *have - 1;
                if (LSSameSpot(have[last], values[0])) {
                    [lane appendBytes:values + 1 length:(count - 1) * sizeof *values];
                    grew = YES;
                } else if (LSSameSpot(have[0], values[count - 1])) {
                    NSMutableData *longer = [NSMutableData dataWithBytes:values length:(count - 1) * sizeof *values];
                    [longer appendData:lane];
                    lane = longer;
                    grew = YES;
                }
                // Pieces without a direction follow the ones that have one.
                if (grew && pieceOneWay && !oneWay) { oneWay = YES; }
            }
            if (grew) [lanes removeObjectAtIndex:index];
        }
    }
    if (lane.length / sizeof(LSRouteCoordinate) > kLSMostOutlinePoints) return;
    _lane = lane;
    _laneIsOneWay = oneWay;
}
@end

#pragma mark - The path of a route with visits

// A part before its distances are known: numbers into LSVisitedPath.marks.
typedef struct {
    int place, kind;
    NSUInteger start, end, climbStart, climbEnd, speaker, window;
    double heightStart, heightEnd;
} LSVisitPart;

@implementation LSVisitedPath
- (NSUInteger)mark {
    [_marks addObject:@(_points.length / sizeof(LSRouteCoordinate) - 1)];
    return _marks.count - 1;
}
- (NSUInteger)markPoint:(NSUInteger)point {
    [_marks addObject:@(point)];
    return _marks.count - 1;
}
- (void)addPart:(LSVisitPart)part { [_parts appendBytes:&part length:sizeof part]; }

+ (instancetype)pathWithStreets:(NSArray *)streets places:(NSData *)placeData visits:(NSArray *)visits goesOn:(NSArray *)goesOn {
    NSUInteger legs = streets.count;
    if (!legs || placeData.length != (legs + 1) * sizeof(LSRouteCoordinate) || visits.count != legs + 1 || goesOn.count != legs + 1) return nil;
    const LSRouteCoordinate *places = placeData.bytes;
    NSMutableArray *near = [NSMutableArray arrayWithCapacity:visits.count];
    for (NSUInteger index = 0; index < visits.count; index++) {
        id visit = [visits objectAtIndex:index];
        [near addObject:[visit isKindOfClass:LSPlaceVisit.class] ? [visit visitNear:places[index]] : visit];
    }
    visits = near;
    LSVisitedPath *path = [[self alloc] init];
    path->_points = [NSMutableData data];
    path->_legEnds = [NSMutableArray array];
    path->_marks = [NSMutableArray array];
    path->_parts = [NSMutableData data];
    NSData *down = nil;     // The way down from where the last leg ended.
    int downFloors = 1;
    BOOL leaves = NO;       // Off the streets, so the next leg starts with the way back to them.
    int leftKind = LSVisitPlain;
    double leftHeight = 0;
    // Set out from a garage as if it had been driven into.
    LSPlaceVisit *first = [[visits objectAtIndex:0] isKindOfClass:LSPlaceVisit.class] ? [visits objectAtIndex:0] : nil;
    for (NSUInteger leg = 0; leg < legs; leg++) {
        NSData *street = [streets objectAtIndex:leg];
        NSUInteger count = street.length / sizeof(LSRouteCoordinate);
        const LSRouteCoordinate *points = street.bytes;
        if (count < 2) return nil;
        if (leg == 0 && first.kind == LSVisitGarage && [[goesOn objectAtIndex:0] boolValue]) {
            down = LSTurnedAround([self spiralFor:first place:places[0] entry:points[0]]);
            downFloors = first.floors;
        }
        if (down.length) {
            NSUInteger steps = down.length / sizeof(LSRouteCoordinate), each = (steps - 1) / (NSUInteger)downFloors, base = path->_points.length / sizeof(LSRouteCoordinate);
            [path->_points appendData:down];
            [path->_points appendBytes:points length:street.length];
            // From the parked car to the street; the last floor's turn is on the ground.
            [path addPart:(LSVisitPart){.place = (int)leg, .kind = LSVisitGarage, .start = [path markPoint:base ? base - 1 : 0], .end = [path markPoint:base + steps],
                                        .climbStart = [path markPoint:base], .climbEnd = [path markPoint:base + steps - 1 - each],
                                        .speaker = NSNotFound, .window = NSNotFound, .heightStart = LSGarageHeight(downFloors)}];
        } else if (leaves) {
            NSUInteger base = path->_points.length / sizeof(LSRouteCoordinate);
            [path->_points appendBytes:points length:street.length];
            NSUInteger start = [path markPoint:base - 1], end = [path markPoint:base];
            [path addPart:(LSVisitPart){.place = (int)leg, .kind = leftKind, .start = start, .end = end, .climbStart = start, .climbEnd = end,
                                        .speaker = NSNotFound, .window = NSNotFound, .heightStart = leftHeight}];
        } else {
            [path->_points appendBytes:points length:street.length];
        }
        down = nil;
        leaves = NO;
        leftHeight = 0;
        leftKind = LSVisitPlain;
        id arrival = [visits objectAtIndex:leg + 1];
        LSPlaceVisit *visit = [arrival isKindOfClass:LSPlaceVisit.class] ? arrival : nil;
        LSRouteCoordinate place = places[leg + 1], entry = points[count - 1];
        if (visit.kind == LSVisitGarage) {
            NSData *up = [self spiralFor:visit place:place entry:entry];
            NSUInteger steps = up.length / sizeof(LSRouteCoordinate), each = steps ? (steps - 1) / (NSUInteger)visit.floors : 0;
            if (steps) {
                NSUInteger start = [path mark], base = path->_points.length / sizeof(LSRouteCoordinate);
                [path->_points appendData:up];
                NSUInteger end = [path mark];
                [path addPart:(LSVisitPart){.place = (int)leg + 1, .kind = LSVisitGarage, .start = start, .end = end,
                                            .climbStart = [path markPoint:base + each], .climbEnd = end,
                                            .speaker = NSNotFound, .window = NSNotFound, .heightEnd = LSGarageHeight(visit.floors)}];
                leaves = YES;
                leftHeight = LSGarageHeight(visit.floors);
                if ([[goesOn objectAtIndex:leg + 1] boolValue]) { down = LSTurnedAround(up); downFloors = visit.floors; }
            }
        } else if (visit.kind == LSVisitDriveThru) {
            const LSRouteCoordinate *lane = visit.lane.bytes, *outline = visit.outline.bytes;
            size_t laneCount = visit.lane.length / sizeof *lane, outlineCount = visit.outline.length / sizeof *outline, speaker = 0, window = 0;
            size_t steps = LSDriveThruLane(place, lane, laneCount, visit.laneIsOneWay, outline, outlineCount, entry, visit.isClockwise, NULL, 0, NULL, NULL);
            NSMutableData *around = [NSMutableData dataWithLength:steps * sizeof(LSRouteCoordinate)];
            steps = steps ? LSDriveThruLane(place, lane, laneCount, visit.laneIsOneWay, outline, outlineCount, entry, visit.isClockwise,
                                            around.mutableBytes, steps, &speaker, &window) : 0;
            if (steps) {
                NSUInteger start = [path mark], base = path->_points.length / sizeof(LSRouteCoordinate);
                [path->_points appendData:around];
                NSUInteger end = [path mark];
                [path addPart:(LSVisitPart){.place = (int)leg + 1, .kind = LSVisitDriveThru, .start = start, .end = end, .climbStart = start, .climbEnd = end,
                                            .speaker = [path markPoint:base + speaker], .window = [path markPoint:base + window]}];
                leaves = YES;
                // Still creeping, until it is on the street again.
                leftKind = LSVisitDriveThru;
            }
        }
        if (leg + 1 < legs) [path->_legEnds addObject:@(path->_points.length / sizeof(LSRouteCoordinate) - 1)];
    }
    return path;
}

+ (NSData *)spiralFor:(LSPlaceVisit *)visit place:(LSRouteCoordinate)place entry:(LSRouteCoordinate)entry {
    const LSRouteCoordinate *outline = visit.outline.bytes;
    size_t count = visit.outline.length / sizeof *outline;
    size_t steps = LSGarageSpiral(place, outline, count, entry, visit.floors, visit.isClockwise, NULL, 0);
    NSMutableData *points = [NSMutableData dataWithLength:steps * sizeof(LSRouteCoordinate)];
    return steps && LSGarageSpiral(place, outline, count, entry, visit.floors, visit.isClockwise, points.mutableBytes, steps) ? points : nil;
}

- (NSData *)points { return _points; }
- (NSArray *)legEnds { return _legEnds; }
- (NSArray *)marks { return _marks; }

- (NSData *)manoeuvresWithDistances:(NSArray *)distances {
    NSUInteger count = _parts.length / sizeof(LSVisitPart);
    if (!count || distances.count != _marks.count) return nil;
    const LSVisitPart *parts = _parts.bytes;
    double (^at)(NSUInteger) = ^double(NSUInteger mark) { return mark == NSNotFound ? NAN : [[distances objectAtIndex:mark] doubleValue]; };
    NSMutableData *result = [NSMutableData data];
    for (NSUInteger index = 0; index < count; index++) {
        LSManoeuvre part = {parts[index].place, parts[index].kind, at(parts[index].start), at(parts[index].end), at(parts[index].climbStart), at(parts[index].climbEnd),
                            parts[index].heightStart, parts[index].heightEnd, at(parts[index].speaker), at(parts[index].window)};
        // The street can begin right where the car stands.
        if (part.end > part.start) [result appendBytes:&part length:sizeof part];
    }
    return result.length ? result : nil;
}
@end

#pragma mark - Storage

NSArray *LSManoeuvreList(NSData *manoeuvres) {
    const LSManoeuvre *parts = manoeuvres.bytes;
    NSMutableArray *list = [NSMutableArray array];
    for (NSUInteger index = 0; index < manoeuvres.length / sizeof *parts; index++) {
        const LSManoeuvre *part = &parts[index];
        NSMutableArray *entry = [NSMutableArray arrayWithObjects:@(part->place), @(part->kind), @(part->start), @(part->end), @(part->climbStart), @(part->climbEnd),
                                 @(part->heightStart), @(part->heightEnd), nil];
        if (isfinite(part->speaker) && isfinite(part->window)) {
            [entry addObject:@(part->speaker)];
            [entry addObject:@(part->window)];
        }
        [list addObject:entry];
    }
    return list;
}

NSData *LSManoeuvresFromList(id list, double total) {
    if (![list isKindOfClass:NSArray.class] || [list count] > 100) return nil;
    NSMutableData *result = [NSMutableData data];
    double reached = 0;
    for (id entry in list) {
        if (![entry isKindOfClass:NSArray.class] || ([entry count] != 8 && [entry count] != 10)) return nil;
        double values[10];
        values[8] = values[9] = NAN;
        for (NSUInteger index = 0; index < [entry count]; index++) {
            id number = LSVisitNumber([entry objectAtIndex:index]);
            if (!number) return nil;
            values[index] = [number doubleValue];
        }
        BOOL known = values[0] >= 0 && values[0] < 100 && (values[1] == LSVisitPlain || values[1] == LSVisitGarage || values[1] == LSVisitDriveThru);
        BOOL ordered = values[2] >= reached - 1e-3 && values[3] >= values[2] && values[3] <= total + 1e-3;
        BOOL inside = values[4] >= values[2] - 1e-3 && values[5] <= values[3] + 1e-3 && values[5] >= values[4];
        BOOL sane = fabs(values[6]) < 200 && fabs(values[7]) < 200;
        BOOL stops = [entry count] == 8 || (values[8] >= values[2] && values[9] >= values[8] && values[9] <= values[3]);
        if (!known || !ordered || !inside || !sane || !stops) return nil;
        LSManoeuvre part = {(int)values[0], (int)values[1], values[2], MIN(total, values[3]), values[4], values[5], values[6], values[7], values[8], values[9]};
        [result appendBytes:&part length:sizeof part];
        reached = values[3];
    }
    return result.length ? result : nil;
}
