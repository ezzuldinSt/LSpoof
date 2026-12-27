#import "LSRoute.h"
#import "LSPlaceNames.h"
#import "RouteGeometry.h"

static const double kLSEarthRadius = 6371008.8;
// A timed track that stays within this many meters is standing still.
static const double kLSStationaryMeters = 2.0;
static const NSTimeInterval kLSPauseSeconds = 15.0;

MKPolyline *LSPolyline(const CLLocationCoordinate2D *coordinates, NSUInteger count) {
    BOOL across = NO;
    for (NSUInteger index = 1; index < count && !across; index++) across = fabs(coordinates[index].longitude - coordinates[index - 1].longitude) > 180;
    if (!across) return [MKPolyline polylineWithCoordinates:(CLLocationCoordinate2D *)coordinates count:count];
    NSMutableData *data = [NSMutableData dataWithLength:count * sizeof(MKMapPoint)];
    MKMapPoint *points = data.mutableBytes;
    double world = MKMapSizeWorld.width, shift = 0;
    for (NSUInteger index = 0; index < count; index++) {
        points[index] = MKMapPointForCoordinate(coordinates[index]);
        if (index > 0) {
            double step = coordinates[index].longitude - coordinates[index - 1].longitude;
            if (step > 180) shift -= world;
            else if (step < -180) shift += world;
        }
        points[index].x += shift;
    }
    return [MKPolyline polylineWithPoints:points count:count];
}
static const NSUInteger kLSMaximumPoints = 50000;
const MKDirectionsTransportType LSTransportTypeDirect = 1UL << 16;
// How far from its street a place may be for a path to carry on to it.
static const double kLSReachMinimum = 3.0, kLSReachMaximum = 150.0;
// A gate keeps a car for a minute, unless its stop says otherwise.
static const double kLSGateSeconds = 60.0;

static double LSHaversine(CLLocationCoordinate2D a, CLLocationCoordinate2D b) {
    const double radians = M_PI / 180.0;
    double dLat = (b.latitude - a.latitude) * radians;
    double dLon = remainder(b.longitude - a.longitude, 360.0) * radians;
    double s = sin(dLat / 2) * sin(dLat / 2) + cos(a.latitude * radians) * cos(b.latitude * radians) * sin(dLon / 2) * sin(dLon / 2);
    return 2.0 * kLSEarthRadius * atan2(sqrt(s), sqrt(fmax(0.0, 1.0 - s)));
}

static BOOL LSCoordinateUsable(CLLocationCoordinate2D coordinate) {
    return isfinite(coordinate.latitude) && isfinite(coordinate.longitude) && CLLocationCoordinate2DIsValid(coordinate);
}

NSString *LSArchivePathForTransportType(MKDirectionsTransportType type) {
    if (type == MKDirectionsTransportTypeAutomobile) return @"driving";
    if (type == MKDirectionsTransportTypeTransit) return @"transit";
    if (type == LSTransportTypeDirect) return @"direct";
    return @"walking";
}

MKDirectionsTransportType LSTransportTypeForArchivePath(NSString *path, MKDirectionsTransportType fallback) {
    if ([path isEqual:@"driving"]) return MKDirectionsTransportTypeAutomobile;
    if ([path isEqual:@"walking"]) return MKDirectionsTransportTypeWalking;
    if ([path isEqual:@"transit"]) return MKDirectionsTransportTypeTransit;
    if ([path isEqual:@"direct"]) return LSTransportTypeDirect;
    return fallback;
}

@implementation LSRouteWaypoint
+ (instancetype)waypointWithName:(NSString *)name coordinate:(CLLocationCoordinate2D)coordinate {
    return [self waypointWithName:name coordinate:coordinate wait:NAN];
}
+ (instancetype)waypointWithName:(NSString *)name coordinate:(CLLocationCoordinate2D)coordinate wait:(double)wait {
    return [self waypointWithName:name coordinate:coordinate wait:wait visit:nil];
}
+ (instancetype)waypointWithName:(NSString *)name coordinate:(CLLocationCoordinate2D)coordinate wait:(double)wait visit:(LSPlaceVisit *)visit {
    LSRouteWaypoint *waypoint = [[self alloc] init];
    NSString *trimmed = [name isKindOfClass:NSString.class] ? [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
    if (trimmed.length > 120) trimmed = [trimmed substringToIndex:120];
    waypoint->_name = trimmed.length ? [trimmed copy] : @"Map point";
    waypoint->_coordinate = coordinate;
    waypoint->_wait = isfinite(wait) && wait >= 0 && wait <= 3600 ? wait : NAN;
    waypoint->_visit = [visit isKindOfClass:LSPlaceVisit.class] ? visit : nil;
    return waypoint;
}
- (id)copyWithZone:(NSZone *)zone { (void)zone; return self; }
@end

// A km/h value a leg can play at, or NAN for the route speed.
static double LSLegSpeed(id value) {
    double kmh = [value isKindOfClass:NSNumber.class] ? [value doubleValue] : NAN;
    return isfinite(kmh) && kmh >= 1.0 && kmh <= 500.0 ? kmh : NAN;
}

static BOOL LSTransportUsable(MKDirectionsTransportType type) {
    return type == MKDirectionsTransportTypeAutomobile || type == MKDirectionsTransportTypeWalking || type == MKDirectionsTransportTypeTransit ||
        type == LSTransportTypeDirect;
}

@implementation LSRouteLegPath
+ (instancetype)pathWithRoute:(MKRoute *)route {
    if (![route isKindOfClass:MKRoute.class]) return nil;
    return [self pathWithPolyline:route.polyline expectedTravelTime:route.expectedTravelTime transportType:route.transportType];
}
+ (instancetype)pathWithPolyline:(MKPolyline *)polyline expectedTravelTime:(NSTimeInterval)time transportType:(MKDirectionsTransportType)transportType {
    if (![polyline isKindOfClass:MKPolyline.class] || polyline.pointCount < 2) return nil;
    LSRouteLegPath *path = [[self alloc] init];
    path->_polyline = polyline;
    path->_expectedTravelTime = isfinite(time) && time > 0 ? time : 0;
    path->_transportType = transportType;
    return path;
}
- (LSRouteLegPath *)pathReachingFrom:(CLLocationCoordinate2D)from to:(CLLocationCoordinate2D)to {
    NSUInteger count = self.polyline.pointCount;
    BOOL (^reach)(CLLocationCoordinate2D, CLLocationCoordinate2D) = ^BOOL(CLLocationCoordinate2D place, CLLocationCoordinate2D end) {
        if (!LSCoordinateUsable(place)) return NO;
        double meters = LSHaversine(place, end);
        return meters >= kLSReachMinimum && meters <= kLSReachMaximum;
    };
    NSMutableData *points = [NSMutableData dataWithLength:sizeof(CLLocationCoordinate2D) * (count + 2)];
    CLLocationCoordinate2D *values = points.mutableBytes;
    [self.polyline getCoordinates:values + 1 range:NSMakeRange(0, count)];
    BOOL before = reach(from, values[1]), after = reach(to, values[count]);
    if (!before && !after) return self;
    values[0] = from;
    values[count + 1] = to;
    MKPolyline *line = [MKPolyline polylineWithCoordinates:values + (before ? 0 : 1) count:count + (before ? 1 : 0) + (after ? 1 : 0)];
    return [LSRouteLegPath pathWithPolyline:line expectedTravelTime:self.expectedTravelTime transportType:self.transportType] ?: self;
}
@end

@interface LSRouteLeg ()
+ (instancetype)legWithType:(MKDirectionsTransportType)type speed:(double)kmh start:(double)start end:(double)end eta:(NSTimeInterval)eta;
- (instancetype)legWithSpeed:(double)kmh;
- (instancetype)legWithTraffic:(NSTimeInterval)seconds;
@end

@implementation LSRouteLeg
+ (instancetype)legWithType:(MKDirectionsTransportType)type speed:(double)kmh start:(double)start end:(double)end eta:(NSTimeInterval)eta {
    LSRouteLeg *leg = [[self alloc] init];
    leg->_transportType = type;
    leg->_speedKmh = LSLegSpeed(@(kmh));
    leg->_startDistance = start;
    leg->_endDistance = MAX(start, end);
    leg->_expectedTravelTime = isfinite(eta) && eta > 0 ? eta : 0;
    leg->_trafficTime = NAN;
    return leg;
}
- (BOOL)hasOwnSpeed { return isfinite(self.speedKmh); }
- (instancetype)legWithSpeed:(double)kmh {
    LSRouteLeg *leg = [LSRouteLeg legWithType:self.transportType speed:kmh start:self.startDistance end:self.endDistance eta:self.expectedTravelTime];
    leg->_trafficTime = self.trafficTime;
    return leg;
}
- (instancetype)legWithTraffic:(NSTimeInterval)seconds {
    LSRouteLeg *leg = [self legWithSpeed:self.speedKmh];
    leg->_trafficTime = isfinite(seconds) && seconds > 0 ? seconds : NAN;
    return leg;
}
@end

@interface LSRoute () {
    NSMutableData *_coordinateData;
    NSMutableData *_cumulativeData;
    NSMutableData *_timeData;
    NSMutableData *_pauseData;
    // Distance along the path of each stop marker passed to initWithRaw, in order.
    NSArray<NSNumber *> *_markerDistances;
    // The same for the points passed as marks, which are no stops.
    NSArray<NSNumber *> *_markDistances;
}
@property (nonatomic, readwrite, copy) NSArray<NSNumber *> *stopDistances;
@property (nonatomic, readwrite, copy) NSArray<NSNumber *> *stopDwells;
@property (nonatomic, readwrite, copy) NSArray<LSRouteWaypoint *> *waypoints;
@property (nonatomic, readwrite, copy) NSArray<LSRouteLeg *> *legs;
@property (nonatomic, readwrite) MKDirectionsTransportType transportType;
@property (nonatomic, readwrite, copy) NSString *name;
@property (nonatomic, readwrite) NSTimeInterval expectedTravelTime;
@property (nonatomic, readwrite, nullable) NSDate *recordedStartDate;
@property (nonatomic, readwrite) BOOL fromTrack;
@property (nonatomic, readwrite) MKPolyline *polyline;
@property (nonatomic, readwrite, nullable) LSRoadData *road;
@property (nonatomic, readwrite, nullable) NSData *manoeuvres;
@property (nonatomic, readwrite, nullable) NSDate *trafficDate;
@end

static NSString *LSNameFromPlaces(NSArray<LSRouteWaypoint *> *waypoints) {
    return [NSString stringWithFormat:@"%@ to %@", waypoints.firstObject.name, waypoints.lastObject.name];
}

@implementation LSRoute

- (NSUInteger)pointCount { return _coordinateData.length / sizeof(CLLocationCoordinate2D); }
- (const CLLocationCoordinate2D *)coordinates { return _coordinateData.bytes; }
- (const double *)cumulativeDistances { return _cumulativeData.bytes; }
- (const double *)timeOffsets { return _timeData.bytes; }
- (BOOL)hasTiming { return _timeData != nil; }
- (double)distance { return self.pointCount ? self.cumulativeDistances[self.pointCount - 1] : 0.0; }
- (NSUInteger)plannedStopCount { return self.waypoints.count > 2 ? self.waypoints.count - 2 : 0; }
- (BOOL)hasLegSettings {
    for (LSRouteLeg *leg in self.legs) if (leg.hasOwnSpeed || leg.transportType != self.transportType) return YES;
    return NO;
}
- (NSTimeInterval)recordedDuration {
    if (!_timeData || self.pointCount < 2) return 0.0;
    return self.timeOffsets[self.pointCount - 1] - self.timeOffsets[0];
}

// Builds the processed arrays: drops invalid and duplicate points, turns long
// stationary stretches of a timed track into pauses, and maps stop markers.
- (nullable instancetype)initWithRaw:(const CLLocationCoordinate2D *)raw times:(const double *)rawTimes count:(NSUInteger)count
                       stopMarkers:(NSArray<NSNumber *> *)markers {
    return [self initWithRaw:raw times:rawTimes count:count stopMarkers:markers marks:@[]];
}
- (nullable instancetype)initWithRaw:(const CLLocationCoordinate2D *)raw times:(const double *)rawTimes count:(NSUInteger)count
                       stopMarkers:(NSArray<NSNumber *> *)markers marks:(NSArray<NSNumber *> *)marks {
    self = [super init];
    if (!self || !raw || count < 2) return nil;
    // Thinning keeps every stride-th point plus the last one and each stop marker; leave room
    // for those, or a long path kept a few points over the limit and could not be read back.
    NSUInteger spare = rawTimes ? 2000 : 0; // For the points where a recording stood still.
    NSUInteger budget = kLSMaximumPoints - 1 - MIN(markers.count + marks.count, kLSMaximumPoints / 2) - spare;
    NSUInteger stride = count > kLSMaximumPoints ? (count + budget - 1) / budget : 1;
    BOOL timed = rawTimes != NULL;
    _coordinateData = [NSMutableData data];
    _cumulativeData = [NSMutableData data];
    NSMutableData *times = timed ? [NSMutableData data] : nil;
    NSMutableData *pauses = timed ? [NSMutableData data] : nil;
    NSMutableArray<NSNumber *> *keptForRaw = [NSMutableArray arrayWithCapacity:count];
    CLLocationCoordinate2D last = kCLLocationCoordinate2DInvalid;
    double cumulative = 0.0, lastTime = NAN, stillUntil = NAN;
    NSInteger keptCount = 0;
    NSSet<NSNumber *> *markerSet = [NSSet setWithArray:[markers ?: @[] arrayByAddingObjectsFromArray:marks]];
    for (NSUInteger index = 0; index < count; index++) {
        CLLocationCoordinate2D coordinate = raw[index];
        double time = timed ? rawTimes[index] : NAN;
        BOOL isMarker = [markerSet containsObject:@(index)];
        BOOL isLast = index + 1 == count;
        if (!LSCoordinateUsable(coordinate)) { [keptForRaw addObject:@(keptCount - 1)]; continue; }
        if (timed && (!isfinite(time) || (isfinite(lastTime) && time < lastTime - 1e-6))) { timed = NO; times = nil; pauses = nil; }
        if (keptCount > 0) {
            double step = LSHaversine(last, coordinate);
            double minimum = timed ? kLSStationaryMeters : 0.05;
            BOOL decimated = stride > 1 && index % stride != 0 && !isMarker && !isLast;
            // A stay is the same point twice: without its first one the second is no stay.
            if (decimated && timed && spare > 0 && step >= minimum && LSCoordinateUsable(raw[index + 1]) && LSHaversine(coordinate, raw[index + 1]) < kLSStationaryMeters) {
                decimated = NO;
                spare--;
            }
            if (step < minimum || decimated || !isfinite(step)) {
                if (timed && step < minimum) stillUntil = time;
                [keptForRaw addObject:@(keptCount - 1)];
                continue;
            }
            if (timed) {
                double departed = isfinite(stillUntil) ? stillUntil : lastTime, gap = time - departed;
                // A recorder that pauses by itself goes on some meters further.
                if (gap >= kLSPauseSeconds && step / gap < 0.3) departed += gap - step / 1.4;
                double pause = departed - lastTime;
                double *pauseValues = pauses.mutableBytes;
                if (pause >= kLSPauseSeconds) {
                    if (keptCount == 1) ((double *)times.mutableBytes)[0] = departed;
                    else pauseValues[keptCount - 1] = pause;
                }
            }
            stillUntil = NAN;
            cumulative += step;
        }
        [_coordinateData appendBytes:&coordinate length:sizeof(coordinate)];
        [_cumulativeData appendBytes:&cumulative length:sizeof(cumulative)];
        if (timed) {
            double zero = 0.0;
            [times appendBytes:&time length:sizeof(time)];
            [pauses appendBytes:&zero length:sizeof(zero)];
        }
        last = coordinate;
        lastTime = time;
        keptCount++;
        [keptForRaw addObject:@(keptCount - 1)];
    }
    if (keptCount < 2 || !(cumulative > 0.0) || !isfinite(cumulative)) return nil;
    // Offsets start at zero; the first entry may have moved to its departure.
    if (timed) {
        double *values = times.mutableBytes;
        double origin = values[0];
        for (NSInteger index = 0; index < keptCount; index++) values[index] -= origin;
        if (!(values[keptCount - 1] > 0.0)) { times = nil; pauses = nil; }
    }
    _timeData = times;
    _pauseData = pauses;
    NSMutableArray<NSNumber *> *distances = [NSMutableArray array], *dwells = [NSMutableArray array];
    const double *cumulativeValues = _cumulativeData.bytes;
    NSMutableDictionary<NSNumber *, NSNumber *> *stops = [NSMutableDictionary dictionary];
    for (NSNumber *marker in markers) {
        NSUInteger rawIndex = marker.unsignedIntegerValue;
        if (rawIndex >= keptForRaw.count) continue;
        NSInteger kept = keptForRaw[rawIndex].integerValue;
        if (kept <= 0 || kept >= keptCount - 1) continue;
        stops[@(kept)] = @(-1.0);
    }
    if (_pauseData) {
        const double *pauseValues = _pauseData.bytes;
        for (NSInteger index = 1; index < keptCount - 1; index++) {
            if (pauseValues[index] > 0.0 && !stops[@(index)]) stops[@(index)] = @(pauseValues[index]);
        }
    }
    for (NSNumber *kept in [stops.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [distances addObject:@(cumulativeValues[kept.integerValue])];
        [dwells addObject:stops[kept]];
    }
    // Where each leg ends, at the same point as its stop, so the two agree exactly.
    NSArray<NSNumber *> *(^distancesOf)(NSArray<NSNumber *> *) = ^NSArray<NSNumber *> *(NSArray<NSNumber *> *points) {
        NSMutableArray<NSNumber *> *result = [NSMutableArray arrayWithCapacity:points.count];
        for (NSNumber *point in points) {
            NSUInteger rawIndex = point.unsignedIntegerValue;
            NSInteger kept = rawIndex < keptForRaw.count ? keptForRaw[rawIndex].integerValue : keptCount - 1;
            [result addObject:@(cumulativeValues[MAX(0, MIN(keptCount - 1, kept))])];
        }
        return result;
    };
    _markerDistances = distancesOf(markers ?: @[]);
    _markDistances = distancesOf(marks);
    _stopDistances = [distances copy];
    _stopDwells = [dwells copy];
    _waypoints = @[];
    _legs = @[];
    _name = @"Route";
    _transportType = MKDirectionsTransportTypeAny;
    _polyline = LSPolyline(_coordinateData.bytes, (NSUInteger)keptCount);
    return self;
}

+ (instancetype)routeWithLegs:(NSArray<MKRoute *> *)legs waypoints:(NSArray<LSRouteWaypoint *> *)waypoints {
    NSMutableArray<LSRouteLegPath *> *paths = [NSMutableArray arrayWithCapacity:legs.count];
    for (MKRoute *leg in legs) {
        LSRouteLegPath *path = [LSRouteLegPath pathWithRoute:leg];
        if (!path) return nil;
        [paths addObject:path];
    }
    return [self routeWithLegPaths:paths waypoints:waypoints transportType:legs.firstObject.transportType legSpeeds:nil];
}

+ (instancetype)routeWithLegPaths:(NSArray<LSRouteLegPath *> *)paths waypoints:(NSArray<LSRouteWaypoint *> *)waypoints
                    transportType:(MKDirectionsTransportType)transportType legSpeeds:(NSArray<NSNumber *> *)speeds {
    if (!paths.count || waypoints.count != paths.count + 1 || (speeds && speeds.count != paths.count)) return nil;
    NSMutableArray<NSData *> *streets = [NSMutableArray arrayWithCapacity:paths.count];
    NSTimeInterval eta = 0;
    for (LSRouteLegPath *path in paths) {
        NSUInteger count = path.polyline.pointCount;
        if (count < 2) return nil;
        NSMutableData *points = [NSMutableData dataWithLength:sizeof(CLLocationCoordinate2D) * count];
        if (!points) return nil;
        [path.polyline getCoordinates:points.mutableBytes range:NSMakeRange(0, count)];
        [streets addObject:points];
        eta += path.expectedTravelTime;
    }
    NSMutableData *places = [NSMutableData data];
    NSMutableArray *visits = [NSMutableArray array];
    NSMutableArray<NSNumber *> *goesOn = [NSMutableArray array];
    for (NSUInteger index = 0; index < waypoints.count; index++) {
        CLLocationCoordinate2D place = waypoints[index].coordinate;
        [places appendBytes:&place length:sizeof place];
        [visits addObject:waypoints[index].visit ?: (id)NSNull.null];
        // Driven in means driven out; who left the car there takes the stairs.
        BOOL first = index == 0, last = index == paths.count;
        [goesOn addObject:@(first ? paths.firstObject.transportType != MKDirectionsTransportTypeWalking
                                  : !last && paths[index].transportType == paths[index - 1].transportType && paths[index].transportType != MKDirectionsTransportTypeWalking)];
    }
    LSVisitedPath *whole = [LSVisitedPath pathWithStreets:streets places:places visits:visits goesOn:goesOn];
    if (!whole) return nil;
    LSRoute *route = [[self alloc] initWithRaw:whole.points.bytes times:NULL count:whole.points.length / sizeof(CLLocationCoordinate2D)
                                   stopMarkers:whole.legEnds marks:whole.marks];
    if (!route) return nil;
    route.manoeuvres = [whole manoeuvresWithDistances:route->_markDistances];
    route.waypoints = waypoints;
    route.transportType = transportType;
    route.expectedTravelTime = eta;
    route.name = LSNameFromPlaces(waypoints);
    NSMutableArray<LSRouteLeg *> *legs = [NSMutableArray arrayWithCapacity:paths.count];
    double start = 0.0;
    for (NSUInteger legIndex = 0; legIndex < paths.count; legIndex++) {
        double end = legIndex + 1 < paths.count ? route->_markerDistances[legIndex].doubleValue : route.distance;
        [legs addObject:[LSRouteLeg legWithType:paths[legIndex].transportType speed:speeds ? LSLegSpeed(speeds[legIndex]) : NAN
                                          start:start end:end eta:paths[legIndex].expectedTravelTime]];
        start = MAX(start, end);
    }
    route.legs = legs;
    return route;
}

// Legs for a route stored before legs had their own settings, or a track: each follows the
// route, and ends at its planned stop (or, failing that, the point nearest its waypoint).
- (void)useDefaultLegs {
    NSUInteger count = self.waypoints.count >= 2 ? self.waypoints.count - 1 : 1;
    NSMutableArray<NSNumber *> *ends = [NSMutableArray array];
    for (NSUInteger index = 0; index < self.stopDistances.count; index++) {
        if (self.stopDwells[index].doubleValue < 0) [ends addObject:self.stopDistances[index]];
    }
    if (ends.count != count - 1) {
        [ends removeAllObjects];
        NSUInteger from = 0, pointCount = self.pointCount;
        for (NSUInteger stop = 1; stop < count; stop++) {
            CLLocationCoordinate2D target = self.waypoints[stop].coordinate;
            NSUInteger best = from;
            double bestMeters = INFINITY;
            for (NSUInteger index = from; index < pointCount; index++) {
                double meters = LSHaversine(self.coordinates[index], target);
                if (meters < bestMeters) { bestMeters = meters; best = index; }
            }
            [ends addObject:@(self.cumulativeDistances[best])];
            from = best;
        }
    }
    NSMutableArray<LSRouteLeg *> *legs = [NSMutableArray arrayWithCapacity:count];
    double start = 0.0, total = self.distance;
    for (NSUInteger index = 0; index < count; index++) {
        double end = index + 1 < count ? MAX(start, MIN(total, ends[index].doubleValue)) : total;
        double share = total > 0 ? (end - start) / total : 0;
        [legs addObject:[LSRouteLeg legWithType:self.transportType speed:NAN start:start end:end eta:self.expectedTravelTime * share]];
        start = end;
    }
    self.legs = legs;
}

+ (instancetype)routeWithCoordinates:(const CLLocationCoordinate2D *)coordinates times:(const double *)times count:(NSUInteger)count
                                name:(NSString *)name transportType:(MKDirectionsTransportType)transportType startDate:(NSDate *)startDate {
    LSRoute *route = [[self alloc] initWithRaw:coordinates times:times count:count stopMarkers:@[]];
    if (!route) return nil;
    NSString *title = [name isKindOfClass:NSString.class] && name.length ? name : @"Imported track";
    route.name = title.length > 120 ? [title substringToIndex:120] : title;
    route.transportType = transportType;
    route.recordedStartDate = route.hasTiming ? startDate : nil;
    route.fromTrack = YES;
    route.waypoints = @[[LSRouteWaypoint waypointWithName:@"Track start" coordinate:route.coordinates[0]],
                        [LSRouteWaypoint waypointWithName:@"Track end" coordinate:route.coordinates[route.pointCount - 1]]];
    [route useDefaultLegs];
    return route;
}

- (NSData *)recordedSegmentSpeeds {
    if (!_timeData || self.pointCount < 2) return nil;
    NSUInteger count = self.pointCount;
    NSMutableData *data = [NSMutableData dataWithLength:sizeof(double) * count];
    double *speeds = data.mutableBytes;
    const double *times = self.timeOffsets, *cumulative = self.cumulativeDistances;
    const double *pauses = _pauseData.bytes;
    double sum = 0.0;
    NSUInteger known = 0;
    speeds[0] = NAN;
    for (NSUInteger index = 1; index < count; index++) {
        double departure = times[index - 1] + (pauses ? pauses[index - 1] : 0.0);
        double elapsed = times[index] - departure;
        double speed = elapsed > 0.05 ? (cumulative[index] - cumulative[index - 1]) / elapsed : NAN;
        if (isfinite(speed)) speed = fmax(0.2, fmin(340.0, speed)); // As fast as the recorder takes: a flight too.
        speeds[index] = speed;
        if (isfinite(speed)) { sum += speed; known++; }
    }
    double fallback = known ? sum / known : 1.4;
    for (NSUInteger index = 1; index < count; index++) if (!isfinite(speeds[index])) speeds[index] = fallback;
    return data;
}

- (CLLocationCoordinate2D)coordinateAtDistance:(double)distance heading:(CLLocationDirection *)heading {
    NSUInteger count = self.pointCount;
    if (count < 2) return count ? self.coordinates[0] : kCLLocationCoordinate2DInvalid;
    const double *cumulative = self.cumulativeDistances;
    distance = fmax(0.0, fmin(self.distance, isfinite(distance) ? distance : 0.0));
    NSUInteger low = 1, high = count - 1;
    while (low < high) {
        NSUInteger middle = (low + high) / 2;
        if (cumulative[middle] < distance) low = middle + 1; else high = middle;
    }
    CLLocationCoordinate2D a = self.coordinates[low - 1], b = self.coordinates[low];
    double length = cumulative[low] - cumulative[low - 1];
    double progress = length > 0 ? (distance - cumulative[low - 1]) / length : 0.0;
    LSRouteCoordinate start = {a.latitude, a.longitude}, end = {b.latitude, b.longitude};
    LSRouteCoordinate point = LSRouteInterpolate(start, end, progress);
    if (heading && length > 10000.0) {
        // Along a line this long the bearing to its end is not the way it goes: Paris to New York sets
        // off to the west on the map, and the shortest way to the northwest.
        double near = 50.0 / length;
        *heading = LSRouteBearing(LSRouteInterpolate(start, end, fmax(0.0, progress - near)), LSRouteInterpolate(start, end, fmin(1.0, progress + near)));
    } else if (heading) *heading = LSRouteBearing(start, end);
    return CLLocationCoordinate2DMake(point.latitude, point.longitude);
}

- (NSUInteger)legIndexAtDistance:(double)distance {
    NSUInteger count = self.legs.count;
    if (count == 0) return 0;
    NSUInteger index = 0;
    while (index + 1 < count && self.legs[index].endDistance <= distance) index++;
    return index;
}

// Shares this route's points, polyline and everything else that doesn't change.
- (LSRoute *)sharedCopy {
    LSRoute *route = [[LSRoute alloc] init];
    route->_coordinateData = _coordinateData;
    route->_cumulativeData = _cumulativeData;
    route->_timeData = _timeData;
    route->_pauseData = _pauseData;
    route->_markerDistances = _markerDistances;
    route.stopDistances = self.stopDistances;
    route.stopDwells = self.stopDwells;
    route.waypoints = self.waypoints;
    route.transportType = self.transportType;
    route.name = self.name;
    route.expectedTravelTime = self.expectedTravelTime;
    route.recordedStartDate = self.recordedStartDate;
    route.fromTrack = self.fromTrack;
    // The same polyline object, so the map keeps its overlay and the travelled part.
    route.polyline = self.polyline;
    route.legs = self.legs;
    route.road = self.road;
    route.manoeuvres = self.manoeuvres;
    route.trafficDate = self.trafficDate;
    return route;
}

- (instancetype)routeWithRoad:(LSRoadData *)road {
    LSRoute *route = [self sharedCopy];
    route.road = road;
    return route;
}

- (instancetype)routeWithTrafficTimes:(NSArray<NSNumber *> *)times date:(NSDate *)date {
    if (times.count != self.legs.count) return nil;
    LSRoute *route = [self sharedCopy];
    NSMutableArray<LSRouteLeg *> *legs = [NSMutableArray arrayWithCapacity:times.count];
    for (NSUInteger index = 0; index < times.count; index++) [legs addObject:[self.legs[index] legWithTraffic:times[index].doubleValue]];
    route.legs = legs;
    route.trafficDate = date;
    return route;
}

- (instancetype)routeWithWaits:(NSArray<NSNumber *> *)waits {
    if (waits.count != self.waypoints.count) return nil;
    LSRoute *route = [self sharedCopy];
    NSMutableArray<LSRouteWaypoint *> *waypoints = [NSMutableArray arrayWithCapacity:waits.count];
    for (NSUInteger index = 0; index < waits.count; index++) {
        LSRouteWaypoint *old = self.waypoints[index];
        [waypoints addObject:[LSRouteWaypoint waypointWithName:old.name coordinate:old.coordinate wait:waits[index].doubleValue visit:old.visit]];
    }
    route.waypoints = waypoints;
    return route;
}

- (NSString *)title {
    NSString *name = self.name.length ? self.name : @"Route";
    NSArray<LSRouteWaypoint *> *places = self.waypoints;
    if (places.count < 2 || ![name isEqualToString:LSNameFromPlaces(places)]) return name;
    BOOL from = !LSIsPlaceholderName(places.firstObject.name), to = !LSIsPlaceholderName(places.lastObject.name);
    if (from && to) return name;
    if (to) return [NSString stringWithFormat:@"To %@", places.lastObject.name];
    return from ? [NSString stringWithFormat:@"From %@", places.firstObject.name] : @"Route";
}

- (NSString *)destinationTitle {
    NSString *name = self.waypoints.count >= 2 ? self.waypoints.lastObject.name : nil;
    if (LSIsPlaceholderName(name) || [@[@"Track end", @"End"] containsObject:name]) return self.title;
    return [NSString stringWithFormat:@"To %@", name];
}

- (instancetype)routeWithPlaceNames:(NSArray<NSString *> *)names {
    if (names.count != self.waypoints.count) return nil;
    LSRoute *route = [self sharedCopy];
    NSMutableArray<LSRouteWaypoint *> *waypoints = [NSMutableArray arrayWithCapacity:names.count];
    for (NSUInteger index = 0; index < names.count; index++) {
        LSRouteWaypoint *old = self.waypoints[index];
        [waypoints addObject:[LSRouteWaypoint waypointWithName:names[index] coordinate:old.coordinate wait:old.wait visit:old.visit]];
    }
    if ([self.name isEqualToString:LSNameFromPlaces(self.waypoints)]) route.name = LSNameFromPlaces(waypoints);
    route.waypoints = waypoints;
    return route;
}

- (double)ownWaitAtStopIndex:(NSUInteger)index {
    if (index >= self.stopDistances.count || self.stopDwells[index].doubleValue >= 0) return NAN;
    double meters = self.stopDistances[index].doubleValue, wait = NAN;
    // A stop is where a leg ends. Two stops at one spot are one stop here, with the longer wait.
    for (NSUInteger leg = 0; leg + 1 < self.legs.count && leg + 2 < self.waypoints.count; leg++) {
        double own = self.waypoints[leg + 1].wait;
        int kind = self.waypoints[leg + 1].visit.kind;
        if (kind == LSVisitGate && !isfinite(own)) own = kLSGateSeconds;
        // The car stops at the speaker and the window, and is off as soon as it is around.
        else if (kind == LSVisitDriveThru) own = 0;
        if (isfinite(own) && fabs(self.legs[leg].endDistance - meters) < 1e-3) wait = isfinite(wait) ? MAX(wait, own) : own;
    }
    return wait;
}

- (instancetype)routeWithLegSpeeds:(NSArray<NSNumber *> *)speeds {
    if (speeds.count != self.legs.count) return nil;
    LSRoute *route = [self sharedCopy];
    NSMutableArray<LSRouteLeg *> *legs = [NSMutableArray arrayWithCapacity:speeds.count];
    for (NSUInteger index = 0; index < speeds.count; index++) [legs addObject:[self.legs[index] legWithSpeed:LSLegSpeed(speeds[index])]];
    route.legs = legs;
    return route;
}

- (BOOL)hasSamePathAs:(LSRoute *)route {
    if (![route isKindOfClass:LSRoute.class]) return NO;
    if (route == self) return YES;
    BOOL points = route->_coordinateData == _coordinateData || [route->_coordinateData isEqualToData:_coordinateData];
    return points && [route.stopDistances isEqualToArray:self.stopDistances] && [route.stopDwells isEqualToArray:self.stopDwells];
}

- (LSRouteLegPath *)pathForLegAtIndex:(NSUInteger)index {
    NSData *points = [self coordinatesForLegAtIndex:index];
    if (!points) return nil;
    LSRouteLeg *leg = self.legs[index];
    MKPolyline *polyline = [MKPolyline polylineWithCoordinates:(CLLocationCoordinate2D *)points.bytes count:points.length / sizeof(CLLocationCoordinate2D)];
    return [LSRouteLegPath pathWithPolyline:polyline expectedTravelTime:leg.expectedTravelTime transportType:leg.transportType];
}

- (void)getStreetStart:(double *)start end:(double *)end ofLegAtIndex:(NSUInteger)index {
    LSRouteLeg *leg = index < self.legs.count ? self.legs[index] : nil;
    double from = leg.startDistance, to = leg.endDistance;
    const LSManoeuvre *parts = self.manoeuvres.bytes;
    for (NSUInteger each = 0; each < self.manoeuvres.length / sizeof *parts; each++) {
        // A leg can begin with the way out of one place and end with the way into the next.
        if (parts[each].place == (int)index && parts[each].start >= leg.startDistance - 1e-3) from = MAX(from, parts[each].end);
        else if (parts[each].place == (int)index + 1 && parts[each].start < leg.endDistance - 1e-3) to = MIN(to, parts[each].start);
    }
    *start = MIN(from, to);
    *end = to;
}

- (NSData *)coordinatesForLegAtIndex:(NSUInteger)index {
    if (index >= self.legs.count || self.fromTrack) return nil;
    double streetStart = 0, streetEnd = 0;
    [self getStreetStart:&streetStart end:&streetEnd ofLegAtIndex:index];
    NSUInteger count = self.pointCount;
    const double *cumulative = self.cumulativeDistances;
    // The points at the leg's start and end; they are exact cumulative values.
    NSUInteger (^nearest)(double) = ^NSUInteger(double meters) {
        NSUInteger low = 0, high = count - 1;
        while (low < high) {
            NSUInteger middle = (low + high) / 2;
            if (cumulative[middle] < meters) low = middle + 1; else high = middle;
        }
        if (low > 0 && fabs(cumulative[low - 1] - meters) <= fabs(cumulative[low] - meters)) low--;
        return low;
    };
    NSUInteger first = nearest(streetStart), last = nearest(streetEnd);
    if (last <= first) return nil;
    return [NSData dataWithBytes:self.coordinates + first length:(last - first + 1) * sizeof(CLLocationCoordinate2D)];
}

#pragma mark - Persistence

- (NSDictionary *)dictionaryRepresentation {
    NSMutableArray *waypoints = [NSMutableArray array];
    for (LSRouteWaypoint *waypoint in self.waypoints) {
        NSMutableDictionary *entry = [@{@"name":waypoint.name, @"lat":@(waypoint.coordinate.latitude), @"lon":@(waypoint.coordinate.longitude)} mutableCopy];
        if (isfinite(waypoint.wait)) entry[@"wait"] = @(waypoint.wait);
        if (waypoint.visit) entry[@"visit"] = waypoint.visit.dictionaryRepresentation;
        [waypoints addObject:entry];
    }
    NSMutableArray *stops = [NSMutableArray array];
    for (NSUInteger index = 0; index < self.stopDistances.count; index++) [stops addObject:@[self.stopDistances[index], self.stopDwells[index]]];
    NSMutableDictionary *dictionary = [@{@"v":@1, @"name":self.name, @"transport":@(self.transportType), @"eta":@(self.expectedTravelTime),
                                         @"coords":[_coordinateData copy], @"stops":stops, @"waypoints":waypoints} mutableCopy];
    if (_timeData) dictionary[@"times"] = [_timeData copy];
    NSMutableArray *legs = [NSMutableArray arrayWithCapacity:self.legs.count];
    for (LSRouteLeg *leg in self.legs) {
        NSMutableDictionary *entry = [@{@"t":@(leg.transportType), @"e":@(leg.endDistance), @"eta":@(leg.expectedTravelTime)} mutableCopy];
        if (leg.hasOwnSpeed) entry[@"s"] = @(leg.speedKmh);
        if (isfinite(leg.trafficTime)) entry[@"tt"] = @(leg.trafficTime);
        [legs addObject:entry];
    }
    if (legs.count) dictionary[@"legs"] = legs;
    if (self.road) dictionary[@"road"] = self.road.dictionaryRepresentation;
    if (self.manoeuvres) dictionary[@"manoeuvres"] = LSManoeuvreList(self.manoeuvres);
    if (self.trafficDate) dictionary[@"trafficAt"] = @(self.trafficDate.timeIntervalSince1970);
    if (self.recordedStartDate) dictionary[@"start"] = @(self.recordedStartDate.timeIntervalSince1970);
    if (self.fromTrack) dictionary[@"track"] = @YES;
    return dictionary;
}

+ (instancetype)routeFromDictionary:(id)dictionary {
    if (![dictionary isKindOfClass:NSDictionary.class] || ![dictionary[@"v"] isEqual:@1]) return nil;
    NSData *coordinates = dictionary[@"coords"];
    if (![coordinates isKindOfClass:NSData.class] || coordinates.length % sizeof(CLLocationCoordinate2D) || coordinates.length < 2 * sizeof(CLLocationCoordinate2D)) return nil;
    NSUInteger count = coordinates.length / sizeof(CLLocationCoordinate2D);
    if (count > kLSMaximumPoints) return nil;
    NSData *times = dictionary[@"times"];
    if (times && (![times isKindOfClass:NSData.class] || times.length != count * sizeof(double))) times = nil;
    // Pauses are restored from the stop list instead of being detected again.
    LSRoute *route = [[self alloc] initWithRaw:coordinates.bytes times:NULL count:count stopMarkers:@[]];
    if (!route || route.pointCount != count) return nil;
    if (times) {
        route->_timeData = [times mutableCopy];
        route->_pauseData = [NSMutableData dataWithLength:sizeof(double) * count];
    }
    NSMutableArray *distances = [NSMutableArray array], *dwells = [NSMutableArray array];
    id stops = dictionary[@"stops"];
    for (id stop in [stops isKindOfClass:NSArray.class] ? stops : @[]) {
        if (![stop isKindOfClass:NSArray.class] || [stop count] != 2) continue;
        id distance = stop[0], dwell = stop[1];
        if (![distance isKindOfClass:NSNumber.class] || ![dwell isKindOfClass:NSNumber.class]) continue;
        double meters = [distance doubleValue], seconds = [dwell doubleValue];
        if (!isfinite(meters) || meters <= 0 || meters >= route.distance || !isfinite(seconds) || seconds > 86400) continue;
        if (distances.count && meters <= [distances.lastObject doubleValue]) continue;
        [distances addObject:@(meters)];
        [dwells addObject:@(seconds < 0 ? -1.0 : seconds)];
        if (route->_pauseData && seconds >= 0) {
            const double *cumulative = route.cumulativeDistances;
            // Kept points are at least 5 cm apart, so a millimeter finds the right one even
            // after the distance went through JSON text.
            for (NSUInteger index = 1; index + 1 < count; index++) {
                if (fabs(cumulative[index] - meters) < 1e-3) { ((double *)route->_pauseData.mutableBytes)[index] = seconds; break; }
            }
        }
    }
    route.stopDistances = distances;
    route.stopDwells = dwells;
    NSMutableArray *waypoints = [NSMutableArray array];
    id storedWaypoints = dictionary[@"waypoints"];
    for (id entry in [storedWaypoints isKindOfClass:NSArray.class] ? storedWaypoints : @[]) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        id lat = entry[@"lat"], lon = entry[@"lon"];
        if (![lat isKindOfClass:NSNumber.class] || ![lon isKindOfClass:NSNumber.class]) continue;
        CLLocationCoordinate2D coordinate = CLLocationCoordinate2DMake([lat doubleValue], [lon doubleValue]);
        id wait = entry[@"wait"];
        if (LSCoordinateUsable(coordinate)) {
            [waypoints addObject:[LSRouteWaypoint waypointWithName:entry[@"name"] coordinate:coordinate
                                                              wait:[wait isKindOfClass:NSNumber.class] ? [wait doubleValue] : NAN
                                                             visit:[LSPlaceVisit visitFromDictionary:entry[@"visit"]]]];
        }
    }
    if (waypoints.count < 2) {
        waypoints = [@[[LSRouteWaypoint waypointWithName:@"Start" coordinate:route.coordinates[0]],
                       [LSRouteWaypoint waypointWithName:@"End" coordinate:route.coordinates[count - 1]]] mutableCopy];
    }
    route.waypoints = waypoints;
    id name = dictionary[@"name"];
    route.name = [name isKindOfClass:NSString.class] && [name length] ? name : @"Route";
    id transport = dictionary[@"transport"];
    route.transportType = [transport isKindOfClass:NSNumber.class] ? [transport unsignedIntegerValue] : MKDirectionsTransportTypeAny;
    id eta = dictionary[@"eta"];
    route.expectedTravelTime = [eta isKindOfClass:NSNumber.class] && isfinite([eta doubleValue]) ? [eta doubleValue] : 0;
    id start = dictionary[@"start"];
    if ([start isKindOfClass:NSNumber.class] && route.hasTiming) route.recordedStartDate = [NSDate dateWithTimeIntervalSince1970:[start doubleValue]];
    route.fromTrack = [dictionary[@"track"] isEqual:@YES];
    [route restoreLegs:dictionary[@"legs"]];
    if (!route.fromTrack) route.manoeuvres = LSManoeuvresFromList(dictionary[@"manoeuvres"], route.distance);
    if (dictionary[@"road"]) route.road = [LSRoadData dataFromDictionary:dictionary[@"road"]];
    id traffic = dictionary[@"trafficAt"];
    if ([traffic isKindOfClass:NSNumber.class] && isfinite([traffic doubleValue])) route.trafficDate = [NSDate dateWithTimeIntervalSince1970:[traffic doubleValue]];
    return route;
}

// Stored legs when they fit this route's waypoints and path, else legs that follow the route.
- (void)restoreLegs:(id)stored {
    NSArray *entries = [stored isKindOfClass:NSArray.class] ? stored : nil;
    NSUInteger count = self.waypoints.count - 1;
    if (entries.count != count) { [self useDefaultLegs]; return; }
    NSMutableArray<LSRouteLeg *> *legs = [NSMutableArray arrayWithCapacity:count];
    double start = 0.0, total = self.distance;
    for (NSUInteger index = 0; index < count; index++) {
        NSDictionary *entry = [entries[index] isKindOfClass:NSDictionary.class] ? entries[index] : nil;
        id type = entry[@"t"], end = entry[@"e"], eta = entry[@"eta"];
        if (![type isKindOfClass:NSNumber.class] || ![end isKindOfClass:NSNumber.class] || !LSTransportUsable([type unsignedIntegerValue])) { [self useDefaultLegs]; return; }
        double meters = index + 1 < count ? [end doubleValue] : total;
        if (!isfinite(meters) || meters < start - 1e-6 || meters > total + 1e-6) { [self useDefaultLegs]; return; }
        meters = MAX(start, MIN(total, meters));
        LSRouteLeg *leg = [LSRouteLeg legWithType:[type unsignedIntegerValue] speed:LSLegSpeed(entry[@"s"]) start:start end:meters
                                              eta:[eta isKindOfClass:NSNumber.class] ? [eta doubleValue] : 0];
        id traffic = entry[@"tt"];
        [legs addObject:[traffic isKindOfClass:NSNumber.class] ? [leg legWithTraffic:[traffic doubleValue]] : leg];
        start = meters;
    }
    self.legs = legs;
}

#pragma mark - Archive

- (LSRouteArchive *)archive {
    LSRouteArchive *archive = [[LSRouteArchive alloc] init];
    NSString *name = [self.name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    archive.name = name.length ? (name.length > 120 ? [name substringToIndex:120] : name) : @"Route";
    NSMutableArray<LSArchivedPlace *> *places = [NSMutableArray array];
    for (LSRouteWaypoint *waypoint in self.waypoints) {
        LSArchivedPlace *place = [LSArchivedPlace placeWithName:waypoint.name latitude:waypoint.coordinate.latitude
                                                      longitude:waypoint.coordinate.longitude wait:waypoint.wait visit:waypoint.visit];
        if (place) [places addObject:place];
    }
    // The planner allows 10 stops; anything past that keeps From, the first stops and To.
    NSUInteger limit = LSRouteArchiveMaximumStops + 2;
    if (places.count > limit) {
        LSArchivedPlace *last = places.lastObject;
        [places removeObjectsInRange:NSMakeRange(limit - 1, places.count - (limit - 1))];
        [places addObject:last];
    }
    if (places.count < 2 && self.pointCount >= 2) {
        CLLocationCoordinate2D start = self.coordinates[0], end = self.coordinates[self.pointCount - 1];
        places = [@[[LSArchivedPlace placeWithName:@"Start" latitude:start.latitude longitude:start.longitude],
                    [LSArchivedPlace placeWithName:@"End" latitude:end.latitude longitude:end.longitude]] mutableCopy];
    }
    archive.places = places;
    archive.path = LSArchivePathForTransportType(self.transportType);
    // Each leg's own path and speed (#28), when the legs still line up with the places.
    if (self.legs.count && self.legs.count + 1 == places.count && self.legs.count + 1 == self.waypoints.count) {
        NSMutableArray<LSArchivedLeg *> *legs = [NSMutableArray arrayWithCapacity:self.legs.count];
        for (LSRouteLeg *leg in self.legs) {
            LSArchivedLeg *saved = [LSArchivedLeg legWithPath:LSArchivePathForTransportType(leg.transportType) speedKmh:leg.speedKmh
                                                          end:leg.endDistance expectedTravelTime:leg.expectedTravelTime trafficTime:leg.trafficTime];
            if (saved) [legs addObject:saved];
        }
        archive.legs = legs.count == self.legs.count ? legs : @[];
    }
    archive.fromTrack = self.fromTrack;
    archive.coordinates = [_coordinateData copy];
    archive.times = [_timeData copy];
    NSMutableArray *stops = [NSMutableArray array];
    for (NSUInteger index = 0; index < self.stopDistances.count; index++) [stops addObject:@[self.stopDistances[index], self.stopDwells[index]]];
    archive.stops = stops;
    archive.expectedTravelTime = isfinite(self.expectedTravelTime) ? self.expectedTravelTime : 0;
    archive.recordedStartDate = self.recordedStartDate;
    archive.road = self.road.dictionaryRepresentation;
    archive.manoeuvres = self.manoeuvres ? LSManoeuvreList(self.manoeuvres) : nil;
    archive.trafficDate = self.trafficDate;
    return archive;
}

+ (instancetype)routeWithArchive:(LSRouteArchive *)archive {
    if (![archive isKindOfClass:LSRouteArchive.class] || archive.pointCount < 2) return nil;
    NSMutableArray *waypoints = [NSMutableArray array];
    for (LSArchivedPlace *place in archive.places) {
        NSMutableDictionary *entry = [@{@"name":place.name, @"lat":@(place.latitude), @"lon":@(place.longitude)} mutableCopy];
        if (isfinite(place.wait)) entry[@"wait"] = @(place.wait);
        if (place.visit) entry[@"visit"] = place.visit.dictionaryRepresentation;
        [waypoints addObject:entry];
    }
    MKDirectionsTransportType transport = LSTransportTypeForArchivePath(archive.path, MKDirectionsTransportTypeWalking);
    if (transport == MKDirectionsTransportTypeTransit) transport = MKDirectionsTransportTypeWalking;
    NSMutableDictionary *dictionary = [@{@"v":@1, @"name":archive.name, @"transport":@(transport), @"eta":@(archive.expectedTravelTime),
                                         @"coords":archive.coordinates, @"stops":archive.stops ?: @[], @"waypoints":waypoints} mutableCopy];
    if (archive.times) dictionary[@"times"] = archive.times;
    if (archive.recordedStartDate) dictionary[@"start"] = @(archive.recordedStartDate.timeIntervalSince1970);
    if (archive.fromTrack) dictionary[@"track"] = @YES;
    if (archive.road) dictionary[@"road"] = archive.road;
    if (archive.manoeuvres) dictionary[@"manoeuvres"] = archive.manoeuvres;
    if (archive.trafficDate) dictionary[@"trafficAt"] = @(archive.trafficDate.timeIntervalSince1970);
    // Legs in routeFromDictionary's form. It checks them against the path, and falls back to
    // legs that follow the route.
    NSArray<LSArchivedLeg *> *saved = archive.legs.count + 1 == archive.places.count ? archive.legs : @[];
    NSMutableArray *legs = [NSMutableArray arrayWithCapacity:saved.count];
    NSMutableArray<NSNumber *> *speeds = [NSMutableArray arrayWithCapacity:saved.count];
    BOOL ends = saved.count > 0;
    for (NSUInteger index = 0; index < saved.count; index++) {
        LSArchivedLeg *leg = saved[index];
        BOOL last = index + 1 == saved.count;
        if (!last && !isfinite(leg.end)) ends = NO;
        NSMutableDictionary *entry = [@{@"t":@(LSTransportTypeForArchivePath(leg.path, transport)), @"e":@(isfinite(leg.end) ? leg.end : 0),
                                        @"eta":@(leg.expectedTravelTime)} mutableCopy];
        if (isfinite(leg.speedKmh)) entry[@"s"] = @(leg.speedKmh);
        if (isfinite(leg.trafficTime)) entry[@"tt"] = @(leg.trafficTime);
        [legs addObject:entry];
        [speeds addObject:@(leg.speedKmh)];
    }
    if (ends) dictionary[@"legs"] = legs;
    LSRoute *route = [self routeFromDictionary:dictionary];
    // Without leg ends the legs follow the route; their speeds still apply.
    if (route && !ends && speeds.count && speeds.count == route.legs.count) route = [route routeWithLegSpeeds:speeds] ?: route;
    return route;
}

@end
