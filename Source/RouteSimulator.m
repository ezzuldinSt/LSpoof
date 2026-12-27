#import "RouteSimulator.h"
#import "RouteGeometry.h"
#import "RouteMotion.h"
#import <os/lock.h>

double LSPresetSpeedKmh(LSTransportMode mode) {
    switch (mode) {
        case LSTransportModeWalking: return 5;
        case LSTransportModeJogging: return 8;
        case LSTransportModeRunning: return 12;
        case LSTransportModeCycling: return 15;
        case LSTransportModeDriving: return 50;
        case LSTransportModeCustom: break;
    }
    return NAN;
}
NSUInteger LSNewVariationSeed(void) { return (NSUInteger)arc4random_uniform(UINT32_MAX - 1) + 1; }
LSTransportMode LSTransportModeForKmh(double kmh) {
    for (NSInteger mode = LSTransportModeWalking; mode <= LSTransportModeRunning; mode++) {
        if (fabs(kmh - LSPresetSpeedKmh((LSTransportMode)mode)) < 0.01) return (LSTransportMode)mode;
    }
    return LSTransportModeCustom;
}

@implementation LSPlaybackOptions
- (instancetype)init {
    self = [super init];
    if (self) {
        _mode = LSTransportModeWalking;
        _customSpeedKmh = 30.0;
        _accelerationProfile = LSAccelerationNormal;
        _paceMultiplier = 1.0;
        _limitFactor = 1.0;
    }
    return self;
}
+ (instancetype)optionsWithSpeedKmh:(double)kmh {
    LSPlaybackOptions *options = [[self alloc] init];
    options.mode = LSTransportModeForKmh(kmh);
    options.customSpeedKmh = options.mode == LSTransportModeCustom ? kmh : 30.0;
    return options;
}
- (id)copyWithZone:(NSZone *)zone {
    LSPlaybackOptions *copy = [[[self class] allocWithZone:zone] init];
    copy.mode = self.mode;
    copy.customSpeedKmh = self.customSpeedKmh;
    copy.smooth = self.smooth;
    copy.accelerationProfile = self.accelerationProfile;
    copy.stopDwell = self.stopDwell;
    copy.recordedPace = self.recordedPace;
    copy.paceMultiplier = self.paceMultiplier;
    copy.variation = self.variation;
    copy.variationSeed = self.variationSeed;
    copy.followsLimits = self.followsLimits;
    copy.limitFactor = self.limitFactor;
    copy.stopsAtLights = self.stopsAtLights;
    copy.losesSignal = self.losesSignal;
    copy.followsTraffic = self.followsTraffic;
    return copy;
}
- (double)speedKmh {
    return self.mode == LSTransportModeCustom ? self.customSpeedKmh : LSPresetSpeedKmh(self.mode);
}
- (double)speedMetersPerSecond { return [LSRouteSimulator speedMetersPerSecondForMode:self.mode customSpeedKmh:self.customSpeedKmh]; }
- (BOOL)isValid {
    return self.mode >= LSTransportModeWalking && self.mode <= LSTransportModeRunning &&
        (self.mode != LSTransportModeCustom || (isfinite(self.customSpeedKmh) && self.customSpeedKmh >= 1.0 && self.customSpeedKmh <= 500.0)) &&
        self.accelerationProfile >= LSAccelerationGentle && self.accelerationProfile <= LSAccelerationSporty &&
        isfinite(self.stopDwell) && self.stopDwell >= 0 && self.stopDwell <= 3600 &&
        isfinite(self.paceMultiplier) && self.paceMultiplier >= 0.1 && self.paceMultiplier <= 20 &&
        self.variation >= 0 && self.variation <= 5 &&
        isfinite(self.limitFactor) && self.limitFactor >= 0.5 && self.limitFactor <= 1.5;
}
- (NSDictionary *)dictionaryRepresentation {
    return @{ @"mode": @(self.mode), @"customSpeedKmh": @(self.customSpeedKmh), @"smooth": @(self.smooth),
              @"acceleration": @(self.accelerationProfile), @"stopDwell": @(self.stopDwell),
              @"recordedPace": @(self.recordedPace), @"paceMultiplier": @(self.paceMultiplier), @"variation": @(self.variation),
              @"limits": @(self.followsLimits), @"limitFactor": @(self.limitFactor), @"lights": @(self.stopsAtLights),
              @"tunnels": @(self.losesSignal), @"traffic": @(self.followsTraffic) };
}
+ (instancetype)optionsFromDictionary:(id)dictionary {
    if (![dictionary isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *values = dictionary;
    for (NSString *key in @[ @"mode", @"customSpeedKmh", @"smooth", @"acceleration", @"stopDwell", @"recordedPace", @"paceMultiplier" ]) {
        if (![values[key] isKindOfClass:NSNumber.class]) return nil;
    }
    LSPlaybackOptions *options = [[self alloc] init];
    options.mode = (LSTransportMode)[values[@"mode"] integerValue];
    options.customSpeedKmh = [values[@"customSpeedKmh"] doubleValue];
    options.smooth = [values[@"smooth"] boolValue];
    options.accelerationProfile = (LSAccelerationProfile)[values[@"acceleration"] integerValue];
    options.stopDwell = [values[@"stopDwell"] doubleValue];
    options.recordedPace = [values[@"recordedPace"] boolValue];
    options.paceMultiplier = [values[@"paceMultiplier"] doubleValue];
    // Missing in schedules made before it existed.
    if ([values[@"variation"] isKindOfClass:NSNumber.class]) options.variation = [values[@"variation"] integerValue];
    BOOL (^on)(NSString *) = ^BOOL(NSString *key) { return [values[key] isKindOfClass:NSNumber.class] && [values[key] boolValue]; };
    options.followsLimits = on(@"limits");
    options.stopsAtLights = on(@"lights");
    options.losesSignal = on(@"tunnels");
    options.followsTraffic = on(@"traffic");
    if ([values[@"limitFactor"] isKindOfClass:NSNumber.class]) options.limitFactor = [values[@"limitFactor"] doubleValue];
    return options.isValid ? options : nil;
}
- (LSRoutePlayback *)playback {
    LSRoutePlayback *playback = [[LSRoutePlayback alloc] init];
    playback.speedKmh = self.speedKmh;
    playback.recordedPace = self.recordedPace;
    playback.paceMultiplier = self.paceMultiplier;
    playback.smooth = self.smooth;
    playback.acceleration = self.accelerationProfile;
    playback.stopDwell = self.stopDwell;
    playback.variation = self.variation;
    playback.variationSeed = self.variationSeed;
    playback.followsLimits = self.followsLimits;
    playback.limitFactor = self.limitFactor;
    playback.stopsAtLights = self.stopsAtLights;
    playback.losesSignal = self.losesSignal;
    playback.followsTraffic = self.followsTraffic;
    playback.choosesRoads = YES;
    return playback;
}
+ (instancetype)optionsWithPlayback:(LSRoutePlayback *)playback {
    if (![playback isKindOfClass:LSRoutePlayback.class] || !playback.isValid) return nil;
    LSPlaybackOptions *options = [self optionsWithSpeedKmh:playback.speedKmh];
    options.recordedPace = playback.recordedPace;
    options.paceMultiplier = playback.paceMultiplier;
    options.smooth = playback.smooth;
    options.accelerationProfile = (LSAccelerationProfile)playback.acceleration;
    options.stopDwell = playback.stopDwell;
    options.variation = playback.variation;
    options.variationSeed = playback.variationSeed;
    options.followsLimits = playback.followsLimits;
    options.limitFactor = playback.limitFactor;
    options.stopsAtLights = playback.stopsAtLights;
    options.losesSignal = playback.losesSignal;
    options.followsTraffic = playback.followsTraffic;
    return options.isValid ? options : nil;
}
@end

// The kind of movement the route speed moves like; custom speeds like the nearest preset.
static LSMotionKind LSMotionKindForOptions(LSPlaybackOptions *options) {
    switch (options.mode) {
        case LSTransportModeWalking: return LSMotionKindWalking;
        case LSTransportModeJogging:
        case LSTransportModeRunning: return LSMotionKindRunning;
        case LSTransportModeCycling: return LSMotionKindCycling;
        case LSTransportModeDriving: return LSMotionKindDriving;
        case LSTransportModeCustom: break;
    }
    return LSMotionKindForKmh(options.speedKmh);
}

BOOL LSIsRoadSpeed(MKDirectionsTransportType path, double kmh) {
    return path == MKDirectionsTransportTypeAutomobile && fabs(kmh - LSPresetSpeedKmh(LSTransportModeDriving)) < 0.01;
}
static BOOL LSDrivesTheRoad(LSRouteLeg *leg, LSPlaybackOptions *options) {
    return LSIsRoadSpeed(leg.transportType, leg.hasOwnSpeed ? leg.speedKmh : options.speedKmh);
}

// The route in the arrays the motion model reads, plus turn radii and, filled in by
// paramsForOptions: as they depend on the options, the legs and the waits on the road.
@interface LSMotionPlan : NSObject {
@public
    LSMotionRoute _motion;
@private
    LSMotionParams _params;
}
@property (nonatomic, strong) LSRoute *route;
@property (nonatomic, strong) NSMutableData *radii;
@property (nonatomic, strong, nullable) NSData *speeds;
@property (nonatomic, strong) NSMutableData *stopDistances;
@property (nonatomic, strong) NSMutableData *stopDwells;
@property (nonatomic, strong) NSMutableData *stopWaits;
@property (nonatomic, strong) NSMutableData *legs;
@property (nonatomic, strong, nullable) NSData *limitEnds;
@property (nonatomic, strong, nullable) NSData *limitSpeeds;
@property (nonatomic, strong, nullable) NSData *haltDistances;
@property (nonatomic, strong, nullable) NSData *haltKinds;
@property (nonatomic, strong, nullable) NSMutableData *haltWaits;
// Seconds a halt was given by hand, NAN for the usual ones.
@property (nonatomic, strong, nullable) NSData *haltOwnWaits;
@property (nonatomic, strong, nullable) NSData *slowParts;
// The options _params, the legs and the waits were worked out for.
@property (nonatomic, strong, nullable) LSPlaybackOptions *preparedOptions;
// The options must not be changed after they were passed once: pass a changed copy.
- (LSMotionParams)paramsForOptions:(LSPlaybackOptions *)options;
@end
@implementation LSMotionPlan
- (instancetype)initWithRoute:(LSRoute *)route {
    self = [super init];
    if (!self) return nil;
    NSUInteger count = route.pointCount;
    _route = route;
    NSMutableData *latitudes = [NSMutableData dataWithLength:sizeof(double) * count];
    NSMutableData *longitudes = [NSMutableData dataWithLength:sizeof(double) * count];
    double *lat = latitudes.mutableBytes, *lon = longitudes.mutableBytes;
    for (NSUInteger index = 0; index < count; index++) { lat[index] = route.coordinates[index].latitude; lon[index] = route.coordinates[index].longitude; }
    _radii = [NSMutableData dataWithLength:sizeof(double) * count];
    LSRouteCornerRadii(lat, lon, route.cumulativeDistances, count, 15.0, _radii.mutableBytes);
    _speeds = route.recordedSegmentSpeeds;
    _stopDistances = [NSMutableData dataWithLength:sizeof(double) * route.stopDistances.count];
    _stopDwells = [NSMutableData dataWithLength:sizeof(double) * route.stopDistances.count];
    _stopWaits = [NSMutableData dataWithLength:sizeof(double) * route.stopDistances.count];
    for (NSUInteger index = 0; index < route.stopDistances.count; index++) {
        ((double *)_stopDistances.mutableBytes)[index] = route.stopDistances[index].doubleValue;
        ((double *)_stopDwells.mutableBytes)[index] = route.stopDwells[index].doubleValue;
        ((double *)_stopWaits.mutableBytes)[index] = [route ownWaitAtStopIndex:index];
    }
    _legs = [NSMutableData dataWithLength:sizeof(LSMotionLeg) * route.legs.count];
    _motion = (LSMotionRoute){.cumulative = route.cumulativeDistances, .cornerRadius = _radii.bytes, .recordedSpeed = _speeds.bytes, .count = count,
                              .stopDistance = _stopDistances.bytes, .stopDwell = _stopDwells.bytes, .stopCount = route.stopDistances.count,
                              .stopWait = _stopWaits.bytes};
    if (route.road) [self readRoad:route.road];
    [self readHalts];
    return self;
}

typedef struct { double at; int kind; double own; } LSPlannedHalt;
static int LSCompareHalts(const void *a, const void *b) {
    double first = ((const LSPlannedHalt *)a)->at, second = ((const LSPlannedHalt *)b)->at;
    return first < second ? -1 : first > second;
}

// Everything that can hold the car up, in order: what the map knows, and the two stops of a
// drive-thru. The slow parts come from the same places.
- (void)readHalts {
    LSRoute *route = self.route;
    double total = route.distance;
    NSMutableData *halts = [NSMutableData data], *slow = [NSMutableData data];
    const LSRoadMark *marks = route.road.marks.bytes;
    for (NSUInteger index = 0; index < route.road.marks.length / sizeof *marks; index++) {
        LSPlannedHalt halt = {marks[index].at, marks[index].kind, NAN};
        if (halt.at > 0 && halt.at < total) [halts appendBytes:&halt length:sizeof halt];
    }
    const LSManoeuvre *parts = route.manoeuvres.bytes;
    NSUInteger partCount = route.manoeuvres.length / sizeof *parts;
    for (NSUInteger index = 0; index < partCount; index++) {
        double wait = parts[index].place < (int)route.waypoints.count ? route.waypoints[parts[index].place].wait : NAN;
        LSPlannedHalt speaker = {parts[index].speaker, LSMotionHaltSpeaker, wait}, window = {parts[index].window, LSMotionHaltWindow, wait};
        if (isfinite(speaker.at)) [halts appendBytes:&speaker length:sizeof speaker];
        if (isfinite(window.at)) [halts appendBytes:&window length:sizeof window];
        double speed = LSManoeuvreSpeed(parts[index].kind);
        if (isfinite(speed)) [slow appendBytes:(double[]){parts[index].start, parts[index].end, speed} length:3 * sizeof(double)];
    }
    NSUInteger count = halts.length / sizeof(LSPlannedHalt), slowCount = slow.length / (3 * sizeof(double));
    LSPlannedHalt *sorted = halts.mutableBytes;
    // Marks of the map can share a spot; mergesort keeps their order, and with it their waits.
    if (count > 1) mergesort(sorted, count, sizeof *sorted, LSCompareHalts);
    NSMutableData *distances = [NSMutableData dataWithLength:count * sizeof(double)], *kinds = [NSMutableData dataWithLength:count * sizeof(int)];
    NSMutableData *own = [NSMutableData dataWithLength:count * sizeof(double)];
    for (NSUInteger index = 0; index < count; index++) {
        ((double *)distances.mutableBytes)[index] = sorted[index].at;
        ((int *)kinds.mutableBytes)[index] = sorted[index].kind;
        ((double *)own.mutableBytes)[index] = sorted[index].own;
    }
    self.haltDistances = distances;
    self.haltKinds = kinds;
    self.haltOwnWaits = own;
    // Every place is in the list, also with a wait of 0, so its number stays the same whatever
    // the options say.
    self.haltWaits = [NSMutableData dataWithLength:distances.length];
    _motion.haltDistance = distances.bytes;
    _motion.haltWait = self.haltWaits.bytes;
    _motion.haltCount = count;
    // Three rows of one block: starts, ends, speeds.
    NSMutableData *rows = [NSMutableData dataWithLength:slow.length];
    const double *triples = slow.bytes;
    double *values = rows.mutableBytes;
    for (NSUInteger index = 0; index < slowCount; index++) {
        for (NSUInteger row = 0; row < 3; row++) values[row * slowCount + index] = triples[3 * index + row];
    }
    self.slowParts = rows;
    _motion.slowStart = values;
    _motion.slowEnd = values + slowCount;
    _motion.slowSpeed = values + 2 * slowCount;
    _motion.slowCount = slowCount;
}

// The motion model wants sections without gaps; where nothing is known the speed is NAN.
- (void)readRoad:(LSRoadData *)road {
    NSUInteger count = road.limits.length / sizeof(LSRoadLimit);
    const LSRoadLimit *limits = road.limits.bytes;
    NSMutableData *ends = [NSMutableData data], *speeds = [NSMutableData data];
    double reached = 0, total = self.route.distance, unknown = NAN;
    for (NSUInteger index = 0; index < count; index++) {
        double start = MIN(total, MAX(reached, limits[index].start)), end = MIN(total, limits[index].end), speed = limits[index].kmh / 3.6;
        if (!(end > start)) continue;
        if (start - reached > 0.5) { [ends appendBytes:&start length:sizeof start]; [speeds appendBytes:&unknown length:sizeof unknown]; }
        [ends appendBytes:&end length:sizeof end];
        [speeds appendBytes:&speed length:sizeof speed];
        reached = end;
    }
    if (ends.length && total - reached > 0.5) { [ends appendBytes:&total length:sizeof total]; [speeds appendBytes:&unknown length:sizeof unknown]; }
    self.limitEnds = ends;
    self.limitSpeeds = speeds;
    _motion.limitEnd = ends.bytes;
    _motion.limitSpeed = speeds.bytes;
    _motion.limitCount = ends.length / sizeof(double);
}
// The params for these options, with each leg's own speed and physics written into the
// legs the motion model reads. Every estimate and the live tick go through here, so they
// all play the legs the same way.
- (LSMotionParams)paramsForOptions:(LSPlaybackOptions *)options {
    // The live tick asks ten times a second.
    if (options != self.preparedOptions) {
        _params = [self prepareForOptions:options];
        self.preparedOptions = options;
    }
    return _params;
}

- (LSMotionParams)prepareForOptions:(LSPlaybackOptions *)options {
    LSMotionParams params = {0};
    params.cruiseSpeed = options.speedMetersPerSecond;
    params.paceMultiplier = options.paceMultiplier > 0 ? options.paceMultiplier : 1.0;
    params.useRecordedPace = options.recordedPace && self.route.hasTiming;
    // A recording already contains its own speeding up and slowing down.
    params.smooth = options.smooth && !params.useRecordedPace;
    params.defaultDwell = options.stopDwell;
    LSMotionKind routeKind = LSMotionKindForOptions(options);
    LSMotionApplyPhysics(&params, routeKind, (int)options.accelerationProfile);
    params.substep = 0.1;
    params.variation = params.useRecordedPace ? 0 : LSMotionVariationForLevel((int)options.variation);
    params.variationSeed = (unsigned)options.variationSeed;

    double *waits = self.haltWaits.mutableBytes;
    const double *ownWaits = self.haltOwnWaits.bytes;
    const int *haltKinds = self.haltKinds.bytes;
    LSMotionFillHalts(waits, _motion.haltCount, _motion.haltDistance, haltKinds, params.variationSeed);
    for (size_t index = 0; index < _motion.haltCount; index++) {
        // A drive-thru was picked for its stops; the lights are a switch.
        BOOL driveThru = haltKinds[index] == LSMotionHaltSpeaker || haltKinds[index] == LSMotionHaltWindow;
        if (params.useRecordedPace || !(driveThru || options.stopsAtLights)) waits[index] = 0;
        else if (isfinite(ownWaits[index])) waits[index] = ownWaits[index];
    }

    NSArray<LSRouteLeg *> *legs = self.route.legs;
    BOOL limits = options.followsLimits && _motion.limitCount > 0, traffic = NO;
    params.limitFactor = options.limitFactor;
    for (LSRouteLeg *leg in legs) traffic = traffic || (options.followsTraffic && isfinite(leg.trafficTime) && LSDrivesTheRoad(leg, options));
    // A recording plays at its own pace, which no leg setting changes.
    if (params.useRecordedPace || legs.count < 2 || !(self.route.hasLegSettings || traffic)) {
        _motion.legs = NULL;
        _motion.legCount = 0;
        if (params.useRecordedPace || !legs.count || !LSDrivesTheRoad(legs.firstObject, options)) return params;
        params.followsLimits = limits;
        // Without own settings the legs all drive alike.
        if (traffic) params.trafficScale = [self trafficScaleForLeg:legs.firstObject params:params];
        return params;
    }
    NSUInteger count = legs.count;
    NSMutableData *ends = [NSMutableData dataWithLength:sizeof(double) * count];
    NSMutableData *speeds = [NSMutableData dataWithLength:sizeof(double) * count];
    NSMutableData *paths = [NSMutableData dataWithLength:sizeof(unsigned long) * count];
    for (NSUInteger index = 0; index < count; index++) {
        ((double *)ends.mutableBytes)[index] = legs[index].endDistance;
        ((double *)speeds.mutableBytes)[index] = legs[index].speedKmh;
        // A direct leg follows no streets, so nothing makes the location stop on joining or leaving them.
        ((unsigned long *)paths.mutableBytes)[index] = legs[index].transportType == LSTransportTypeDirect ? 0 : legs[index].transportType;
    }
    LSMotionLeg *motionLegs = self.legs.mutableBytes;
    LSMotionFillLegs(motionLegs, count, ends.bytes, speeds.bytes, paths.bytes, routeKind, (int)options.accelerationProfile);
    for (NSUInteger index = 0; index < count; index++) motionLegs[index].followsLimits = limits && LSDrivesTheRoad(legs[index], options);
    _motion.legs = motionLegs;
    _motion.legCount = count;
    if (traffic) {
        for (NSUInteger index = 0; index < count; index++) {
            if (isfinite(legs[index].trafficTime) && LSDrivesTheRoad(legs[index], options)) {
                motionLegs[index].trafficScale = [self trafficScaleForLeg:legs[index] params:params];
            }
        }
    }
    return params;
}

// How much slower than the road allows the leg has to go to take as long as in the traffic.
// Found by playing the leg a few times over, so the answer is kept: the picker asks again on
// every refresh, with a new plan.
- (double)trafficScaleForLeg:(LSRouteLeg *)leg params:(LSMotionParams)params {
    // Going over the limit is measured against the traffic too, so it still makes the trip shorter.
    double factor = params.limitFactor > 0 ? params.limitFactor : 1;
    params.limitFactor = 1;
    static NSCache<NSString *, NSNumber *> *known;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ known = [[NSCache alloc] init]; known.countLimit = 200; });
    NSUInteger index = [self.route.legs indexOfObjectIdenticalTo:leg];
    LSMotionParams own = LSMotionParamsForLeg(&_motion, &params, index == NSNotFound ? 0 : index);
    double waits = 0, streetStart = 0, streetEnd = 0;
    for (size_t halt = 0; halt < _motion.haltCount; halt++) waits += _motion.haltWait[halt];
    // Apple's time is for the streets, not for a garage at their end.
    [self.route getStreetStart:&streetStart end:&streetEnd ofLegAtIndex:index == NSNotFound ? 0 : index];
    // Without limits to multiply, the factor goes into the scale itself.
    double after = own.followsLimits ? 1 : factor;
    NSString *key = [NSString stringWithFormat:@"%.3f %.3f-%.3f %.1f %.4f %d%d %.2f %.2f %.3f %u %.3f %.3f %zu",
        self.route.distance, streetStart, streetEnd, leg.trafficTime, own.cruiseSpeed, params.smooth, own.followsLimits,
        own.acceleration, own.deceleration, params.variation, params.variationSeed, waits,
        self.route.road.date.timeIntervalSince1970, _motion.limitCount];
    NSNumber *before = [known objectForKey:key];
    if (before) return before.doubleValue * after;
    // Never far over a limit, but a guessed 50 km/h may well be too slow for the road.
    double fastest = own.followsLimits ? 1.15 : 3.0;
    double scale = LSMotionTrafficScale(&_motion, &params, streetStart, streetEnd, leg.trafficTime, 0.12, fastest);
    [known setObject:@(scale) forKey:key];
    return scale * after;
}
@end

static LSMotionParams LSParamsForOptions(LSPlaybackOptions *options, LSMotionPlan *plan) {
    return [plan paramsForOptions:options];
}

// Places the state `covered` meters along. With wait > 0 it is back at the stop it was
// waiting at, for the rest of that wait (never longer than the stop's own wait now).
static void LSSeekState(LSMotionPlan *plan, LSMotionParams params, LSMotionState *state, double covered, double wait) {
    const LSMotionRoute *route = &plan->_motion;
    LSMotionSeek(route, state, covered);
    if (!(wait > 0) || !isfinite(wait) || state->finished) return;
    for (size_t index = state->nextStop; index > 0; index--) {
        if (covered - route->stopDistance[index - 1] > 0.5) break;
        double dwell = LSMotionDwellForStop(route, &params, index - 1);
        if (dwell <= 0) continue;
        state->nextStop = index - 1;
        state->dwelling = true;
        state->dwellRemaining = fmin(wait, dwell);
        state->speed = 0;
        return;
    }
    for (size_t index = state->nextHalt; index > 0; index--) {
        if (covered - route->haltDistance[index - 1] > 0.5) break;
        if (!(route->haltWait[index - 1] > 0)) continue;
        state->nextHalt = index;
        state->halted = true;
        state->haltRemaining = fmin(wait, route->haltWait[index - 1]);
        state->speed = 0;
        return;
    }
}

@interface LSRouteSimulator () {
    os_unfair_lock _coordLock;
    LSMotionState _state;
}
@property (nonatomic, strong, nullable) LSRoute *route;
@property (nonatomic, strong, nullable) LSMotionPlan *plan;
@property (nonatomic, strong, nullable) NSTimer *tickTimer;
@property (nonatomic, assign) CLLocationCoordinate2D currentCoordinate;
@property (nonatomic, assign) CLLocationDirection currentHeading;
@property (nonatomic, assign) BOOL isSimulating;
@property (nonatomic, assign) BOOL isPaused;
@property (nonatomic, assign) NSTimeInterval lastTickTime;
@property (nonatomic, assign) double cachedRemaining;
@property (nonatomic, assign) NSTimeInterval cachedRemainingAt;
@property (nonatomic, assign) BOOL remainingDirty;
@end

@implementation LSRouteSimulator

@synthesize currentCoordinate = _currentCoordinate;
@synthesize currentHeading = _currentHeading;

+ (instancetype)shared {
    static LSRouteSimulator *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[LSRouteSimulator alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _coordLock = OS_UNFAIR_LOCK_INIT;
        _options = [[LSPlaybackOptions alloc] init];
        _currentCoordinate = kCLLocationCoordinate2DInvalid;
        _currentHeading = 0.0;
        LSMotionReset(&_state);
    }
    return self;
}

- (void)setOptions:(LSPlaybackOptions *)options {
    if (!options.isValid) return;
    // A wait under way is as long as it is set to now, counted from when it began.
    double before = _state.dwelling && self.plan ? [self dwellAtCurrentStop] : 0;
    _options = [options copy];
    if (_state.dwelling && self.plan) _state.dwellRemaining = MAX(0, _state.dwellRemaining + [self dwellAtCurrentStop] - before);
    self.remainingDirty = YES;
    // Lights just turned off let the car go.
    BOOL light = self.heldUpBy != LSMotionHaltSpeaker && self.heldUpBy != LSMotionHaltWindow;
    if (_state.halted && ((light && !_options.stopsAtLights) || (_options.recordedPace && self.route.hasTiming))) {
        _state.halted = false;
        _state.haltRemaining = 0;
    }
}
// Where a leg has its own speed, the location moves (and reports accuracy) like that mode.
- (LSTransportMode)transportMode {
    LSRouteLeg *leg = [self currentLeg];
    if (!leg.hasOwnSpeed || (self.options.recordedPace && self.route.hasTiming)) return self.options.mode;
    return [LSPlaybackOptions optionsWithSpeedKmh:leg.speedKmh].mode;
}
- (nullable LSRouteLeg *)currentLeg {
    NSArray<LSRouteLeg *> *legs = self.route.legs;
    return legs.count ? legs[[self currentLegIndex]] : nil;
}
- (NSUInteger)currentLegIndex {
    LSRoute *route = self.route;
    return route ? MIN(route.legs.count ? route.legs.count - 1 : 0, [route legIndexAtDistance:_state.covered]) : 0;
}
- (BOOL)isHeldUp { return self.isSimulating && _state.halted; }
- (int)heldUpBy {
    const int *kinds = self.plan.haltKinds.bytes;
    return kinds && _state.nextHalt > 0 && _state.nextHalt <= self.plan->_motion.haltCount ? kinds[_state.nextHalt - 1] : LSMotionHaltLight;
}
- (NSTimeInterval)heldUpRemaining { return _state.halted ? _state.haltRemaining : 0.0; }
- (nullable const LSManoeuvre *)manoeuvre {
    LSRoute *route = self.route;
    return LSManoeuvreAt(route.manoeuvres.bytes, route.manoeuvres.length / sizeof(LSManoeuvre), _state.covered);
}
- (int)visitKind {
    const LSManoeuvre *part = [self manoeuvre];
    return part ? part->kind : LSVisitPlain;
}
- (double)height { return self.route ? [LSRouteSimulator heightAt:_state.covered onRoute:self.route] : 0; }
- (int)garageFloor { return LSGarageFloor(self.height); }
- (double)visitAccuracy { return self.visitKind == LSVisitGarage ? LSGarageAccuracy(_state.covered) : NAN; }
+ (double)heightAt:(double)covered onRoute:(LSRoute *)route {
    return LSManoeuvreHeight(route.manoeuvres.bytes, route.manoeuvres.length / sizeof(LSManoeuvre), covered);
}
- (BOOL)signalLost { return self.isSimulating && [LSRouteSimulator signalLostAt:_state.covered onRoute:self.route options:self.options]; }
+ (BOOL)signalLostAt:(double)covered onRoute:(LSRoute *)route options:(LSPlaybackOptions *)options {
    if (!options.losesSignal || (options.recordedPace && route.hasTiming)) return NO;
    LSRoadData *road = route.road;
    const LSRoadTunnel *tunnels = road.tunnels.bytes;
    for (NSUInteger index = 0; index < road.tunnelCount; index++) {
        // The last fix is from just inside; the next one comes a moment after the exit.
        if (covered < tunnels[index].start + 10) return NO;
        if (covered < tunnels[index].end + 15 && covered < route.distance - 1) return YES;
    }
    return NO;
}
- (BOOL)currentLegFollowsLimits {
    LSRouteLeg *leg = [self currentLeg];
    return leg && self.options.followsLimits && !(self.options.recordedPace && self.route.hasTiming) &&
        self.route.road.limits.length > 0 && LSDrivesTheRoad(leg, self.options);
}
- (BOOL)currentLegFollowsRoad {
    if (self.currentLegFollowsLimits) return YES;
    LSRouteLeg *leg = [self currentLeg];
    return leg && self.options.followsTraffic && isfinite(leg.trafficTime) && !(self.options.recordedPace && self.route.hasTiming) &&
        LSDrivesTheRoad(leg, self.options);
}
- (double)roadLimitKmh {
    LSMotionPlan *plan = self.plan;
    if (!plan || _state.limit >= plan->_motion.limitCount) return NAN;
    double speed = plan->_motion.limitSpeed[_state.limit];
    return isfinite(speed) && speed > 0 ? speed * 3.6 : NAN;
}
- (BOOL)roadLimitIsPosted {
    const LSRoadLimit *limits = self.route.road.limits.bytes;
    for (NSUInteger index = 0; index < self.route.road.limits.length / sizeof(LSRoadLimit); index++) {
        if (_state.covered < limits[index].end) return _state.covered >= limits[index].start - 1 && limits[index].posted;
    }
    return NO;
}
- (BOOL)currentLegHasOwnSpeed {
    return [self currentLeg].hasOwnSpeed && !(self.options.recordedPace && self.route.hasTiming);
}
- (double)setSpeedKmh { return self.currentLegHasOwnSpeed ? [self currentLeg].speedKmh : self.options.speedKmh; }
- (double)customSpeedKmh { return self.options.customSpeedKmh; }
- (double)totalDistance { return self.route.distance; }
- (double)distanceCovered { return self.route ? _state.covered : 0.0; }
- (double)currentSpeed { return self.isSimulating && !self.isPaused ? _state.speed : 0.0; }
- (BOOL)isWaitingAtStop { return self.isSimulating && _state.dwelling; }
- (NSTimeInterval)waitRemaining { return _state.dwelling ? _state.dwellRemaining : 0.0; }
- (NSUInteger)nextStopIndex { return self.route ? _state.nextStop : 0; }
- (NSUInteger)plannedStopsReached {
    NSUInteger reached = 0;
    for (NSUInteger index = 0; index < self.route.stopDistances.count; index++) {
        if (self.route.stopDwells[index].doubleValue < 0 && self.route.stopDistances[index].doubleValue <= _state.covered + 1e-6) reached++;
    }
    return reached;
}

- (CLLocationCoordinate2D)currentCoordinate {
    os_unfair_lock_lock(&_coordLock);
    CLLocationCoordinate2D coord = _currentCoordinate;
    os_unfair_lock_unlock(&_coordLock);
    return coord;
}

- (void)setCurrentCoordinate:(CLLocationCoordinate2D)coordinate {
    os_unfair_lock_lock(&_coordLock);
    _currentCoordinate = coordinate;
    os_unfair_lock_unlock(&_coordLock);
}

- (CLLocationDirection)currentHeading {
    os_unfair_lock_lock(&_coordLock);
    CLLocationDirection heading = _currentHeading;
    os_unfair_lock_unlock(&_coordLock);
    return heading;
}

- (void)setCurrentHeading:(CLLocationDirection)heading {
    os_unfair_lock_lock(&_coordLock);
    _currentHeading = heading;
    os_unfair_lock_unlock(&_coordLock);
}

// Messaging nil returned {0, 0}, a valid coordinate in the Gulf of Guinea.
- (CLLocationCoordinate2D)startCoordinate {
    return self.route.pointCount ? self.route.coordinates[0] : kCLLocationCoordinate2DInvalid;
}

- (CLLocationCoordinate2D)destinationCoordinate {
    return self.route.pointCount ? self.route.coordinates[self.route.pointCount - 1] : kCLLocationCoordinate2DInvalid;
}

+ (double)speedMetersPerSecondForMode:(LSTransportMode)mode customSpeedKmh:(double)customSpeedKmh {
    switch (mode) {
        case LSTransportModeWalking:
            return 1.389;
        case LSTransportModeJogging:
        case LSTransportModeRunning:
            return LSPresetSpeedKmh(mode) / 3.6;
        case LSTransportModeCycling:
            return 4.167;
        case LSTransportModeDriving:
            return 13.889;
        case LSTransportModeCustom:
            return customSpeedKmh / 3.6;
    }
    return 1.389;
}

+ (double)horizontalAccuracyForMode:(LSTransportMode)mode {
    switch (mode) {
        case LSTransportModeWalking:
        case LSTransportModeJogging:
        case LSTransportModeRunning:
            return 10.0;
        case LSTransportModeCycling:
            return 8.0;
        case LSTransportModeDriving:
            return 5.0;
        case LSTransportModeCustom:
            return 6.0;
    }
    return 6.0;
}

- (BOOL)startWithRoute:(LSRoute *)route {
    if (![route isKindOfClass:LSRoute.class] || route.pointCount < 2 || !(route.distance > 0) || !isfinite(route.distance)) return NO;
    LSMotionPlan *plan = [[LSMotionPlan alloc] initWithRoute:route];
    if (!plan) return NO;
    [self stop];
    self.route = route;
    self.plan = plan;
    LSMotionReset(&_state);
    CLLocationDirection heading = 0;
    self.currentCoordinate = [route coordinateAtDistance:0 heading:&heading];
    if (isfinite(heading)) self.currentHeading = heading;
    self.isSimulating = YES;
    self.isPaused = NO;
    self.remainingDirty = YES;
    [self scheduleTickTimer];
    return YES;
}

- (double)dwellAtCurrentStop {
    LSMotionParams params = LSParamsForOptions(self.options, self.plan);
    const LSMotionRoute *motion = &self.plan->_motion;
    return _state.nextStop < motion->stopCount ? LSMotionDwellForStop(motion, &params, _state.nextStop) : 0;
}

- (BOOL)replaceRouteKeepingProgress:(LSRoute *)route {
    if (!self.route || ![route hasSamePathAs:self.route] || route.legs.count != self.route.legs.count) return NO;
    LSMotionPlan *plan = [[LSMotionPlan alloc] initWithRoute:route];
    if (!plan) return NO;
    // Same points and stops, so the motion state carries over as it is. A wait changed while
    // the location stands at that stop counts from when it arrived.
    double before = _state.dwelling ? [self dwellAtCurrentStop] : 0;
    const LSMotionRoute *old = &self.plan->_motion;
    size_t at = _state.nextHalt - 1;
    BOOL halted = _state.halted && _state.nextHalt > 0 && at < old->haltCount;
    double haltAt = halted ? old->haltDistance[at] : 0, haltBefore = halted ? old->haltWait[at] : 0;
    int haltKind = self.heldUpBy;
    self.route = route;
    self.plan = plan;
    if (_state.dwelling) _state.dwellRemaining = MAX(0, _state.dwellRemaining + [self dwellAtCurrentStop] - before);
    if (halted) {
        (void)LSParamsForOptions(self.options, plan);
        const int *kinds = plan.haltKinds.bytes;
        for (size_t index = 0; index < plan->_motion.haltCount; index++) {
            if (kinds[index] != haltKind || fabs(plan->_motion.haltDistance[index] - haltAt) > 0.05) continue;
            _state.haltRemaining = MAX(0, _state.haltRemaining + plan->_motion.haltWait[index] - haltBefore);
            break;
        }
    }
    // What is known about the roads may be new.
    LSMotionResync(&plan->_motion, &_state);
    self.remainingDirty = YES;
    return YES;
}

- (BOOL)startWithRoute:(LSRoute *)route covered:(double)covered waitRemaining:(NSTimeInterval)wait {
    if (![route isKindOfClass:LSRoute.class] || !isfinite(covered) || covered < 0 || !(covered < route.distance - 0.5)) return NO;
    if (![self startWithRoute:route]) return NO;
    LSSeekState(self.plan, LSParamsForOptions(self.options, self.plan), &_state, covered, wait);
    CLLocationDirection heading = self.currentHeading;
    CLLocationCoordinate2D coordinate = [route coordinateAtDistance:_state.covered heading:&heading];
    if (CLLocationCoordinate2DIsValid(coordinate)) self.currentCoordinate = coordinate;
    if (isfinite(heading)) self.currentHeading = heading;
    self.remainingDirty = YES;
    return YES;
}

- (void)pause {
    if (!self.isSimulating || self.isPaused) {
        return;
    }
    self.isPaused = YES;
    [self.tickTimer invalidate];
    self.tickTimer = nil;
}

- (void)resume {
    if (!self.isSimulating || !self.isPaused) {
        return;
    }
    self.isPaused = NO;
    // Playback was standing still; it starts moving again from rest.
    _state.speed = 0.0;
    self.remainingDirty = YES;
    [self scheduleTickTimer];
}

- (void)stop {
    [self.tickTimer invalidate];
    self.tickTimer = nil;
    self.isSimulating = NO;
    self.isPaused = NO;
    LSMotionReset(&_state);
    // Keep the validated definition for replay; session state controls activation.
}

- (void)scheduleTickTimer {
    [self.tickTimer invalidate];
    self.lastTickTime = NSProcessInfo.processInfo.systemUptime;
    // Registered once, on the main run loop in common modes. The scheduled variant also
    // put it on the calling thread's run loop in the default mode.
    self.tickTimer = [NSTimer timerWithTimeInterval:0.1
                                             target:self
                                           selector:@selector(handleTick)
                                           userInfo:nil
                                            repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.tickTimer forMode:NSRunLoopCommonModes];
}

- (void)handleTick {
    if (!self.isSimulating || self.isPaused || !self.plan) {
        return;
    }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    // A stalled main thread or an unannounced suspension must not teleport the
    // location far along the route; movement resumes at normal speed instead.
    NSTimeInterval elapsed = MIN(1.0, MAX(0.0, now - self.lastTickTime));
    self.lastTickTime = now;
    LSMotionParams params = LSParamsForOptions(self.options, self.plan);
    LSMotionStep(&self.plan->_motion, &params, &_state, elapsed);

    CLLocationDirection heading = self.currentHeading;
    CLLocationCoordinate2D coordinate = [self.route coordinateAtDistance:_state.covered heading:&heading];
    if (CLLocationCoordinate2DIsValid(coordinate)) self.currentCoordinate = coordinate;
    if (isfinite(heading) && !_state.dwelling && !_state.halted) self.currentHeading = heading;

    if (_state.finished) {
        [self.tickTimer invalidate];
        self.tickTimer = nil;
        self.isSimulating = NO;
        self.isPaused = NO;
        id<LSRouteSimulatorDelegate> delegate = self.delegate;
        if ([delegate respondsToSelector:@selector(routeSimulatorDidFinish:)]) {
            [delegate routeSimulatorDidFinish:self];
        }
        return;
    }
    [self notifyDelegateUpdate];
}

- (void)notifyDelegateUpdate {
    id<LSRouteSimulatorDelegate> delegate = self.delegate;
    if ([delegate respondsToSelector:@selector(routeSimulator:didUpdateCoordinate:heading:)]) {
        [delegate routeSimulator:self didUpdateCoordinate:self.currentCoordinate heading:self.currentHeading];
    }
}

#pragma mark - Estimates

static BOOL LSNeedsPlayback(LSMotionParams params, const LSMotionRoute *route) {
    // Legs at their own speeds are timed leg by leg; steady playback ends each step at a leg's end.
    if (params.smooth || params.useRecordedPace || route->legCount || params.variation > 0 || params.followsLimits || route->slowCount) return YES;
    for (size_t index = 0; index < route->haltCount; index++) if (route->haltWait[index] > 0) return YES;
    for (size_t index = 0; index < route->stopCount; index++) if (LSMotionDwellForStop(route, &params, index) > 0) return YES;
    return NO;
}

static double LSRemainingFrom(const LSMotionRoute *route, LSMotionParams params, LSMotionState state) {
    if (state.finished) return 0.0;
    if (!LSNeedsPlayback(params, route)) return (LSMotionTotal(route) - state.covered) / LSMotionCruise(route, &params, &state);
    params.substep = 0.5;
    double elapsed = 0.0;
    double dt = 1.0;
    unsigned steps = 0;
    while (!state.finished) {
        double used = LSMotionStep(route, &params, &state, dt);
        elapsed += used;
        // Very long trips fall back to coarser steps rather than stalling the caller.
        if (++steps == 20000) { dt = 10.0; params.substep = 2.0; }
        if (used <= 0.0 || elapsed > 30.0 * 86400.0) return NAN;
    }
    return elapsed;
}

- (NSTimeInterval)remainingTimeEstimate {
    if (!self.isSimulating || !self.plan) return 0.0;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!self.remainingDirty && now - self.cachedRemainingAt < 3.0) {
        double passed = self.isPaused ? 0.0 : now - self.cachedRemainingAt;
        return MAX(0.0, self.cachedRemaining - passed);
    }
    LSMotionParams params = LSParamsForOptions(self.options, self.plan);
    double remaining = LSRemainingFrom(&self.plan->_motion, params, _state);
    self.cachedRemaining = remaining;
    self.cachedRemainingAt = now;
    self.remainingDirty = NO;
    return remaining;
}

+ (NSTimeInterval)estimatedDurationForRoute:(LSRoute *)route options:(LSPlaybackOptions *)options {
    if (!route || !options.isValid) return NAN;
    LSMotionPlan *plan = [[LSMotionPlan alloc] initWithRoute:route];
    LSMotionState state;
    LSMotionReset(&state);
    LSMotionParams params = LSParamsForOptions(options, plan);
    return LSRemainingFrom(&plan->_motion, params, state);
}

+ (NSTimeInterval)visitDurationForRoute:(LSRoute *)route options:(LSPlaybackOptions *)options {
    const LSManoeuvre *parts = route.manoeuvres.bytes;
    if (!parts || !options.isValid) return 0;
    LSMotionPlan *plan = [[LSMotionPlan alloc] initWithRoute:route];
    LSMotionParams params = LSParamsForOptions(options, plan);
    NSTimeInterval sum = 0;
    for (NSUInteger index = 0; index < route.manoeuvres.length / sizeof *parts; index++) {
        if (parts[index].kind == LSVisitPlain) continue;
        double seconds = LSMotionTimeBetween(&plan->_motion, &params, parts[index].start, parts[index].end, 86400, NULL);
        if (isfinite(seconds)) sum += seconds;
    }
    return sum;
}

+ (NSTimeInterval)remainingTimeForRoute:(LSRoute *)route options:(LSPlaybackOptions *)options
                                covered:(double)covered waitRemaining:(NSTimeInterval)wait {
    if (![route isKindOfClass:LSRoute.class] || !options.isValid || !isfinite(covered)) return NAN;
    LSMotionPlan *plan = [[LSMotionPlan alloc] initWithRoute:route];
    LSMotionParams params = LSParamsForOptions(options, plan);
    LSMotionState state;
    LSSeekState(plan, params, &state, covered, wait);
    return LSRemainingFrom(&plan->_motion, params, state);
}

+ (double)speedKmhForRoute:(LSRoute *)route options:(LSPlaybackOptions *)options finishingIn:(NSTimeInterval)seconds {
    if (!route || !isfinite(seconds) || seconds <= 0) return NAN;
    LSMotionPlan *plan = [[LSMotionPlan alloc] initWithRoute:route];
    LSPlaybackOptions *trial = [options copy];
    trial.mode = LSTransportModeCustom;
    trial.recordedPace = NO;
    LSMotionState start;
    LSMotionReset(&start);
    double (^durationAt)(double) = ^double(double kmh) {
        trial.customSpeedKmh = kmh;
        LSMotionParams params = LSParamsForOptions([trial copy], plan);
        return LSRemainingFrom(&plan->_motion, params, start);
    };
    double fastest = durationAt(500.0);
    if (!isfinite(fastest) || fastest > seconds * 1.01) return NAN;
    double slowest = durationAt(1.0);
    if (isfinite(slowest) && slowest < seconds * 0.99) return NAN;
    double low = 1.0, high = 500.0;
    for (int iteration = 0; iteration < 22; iteration++) {
        double middle = sqrt(low * high);
        double duration = durationAt(middle);
        if (!isfinite(duration) || duration > seconds) low = middle; else high = middle;
    }
    return round(sqrt(low * high) * 1e4) / 1e4;
}

+ (void)enumerateSamplesForRoute:(LSRoute *)route options:(LSPlaybackOptions *)options interval:(NSTimeInterval)interval
                           block:(void (^)(NSTimeInterval, CLLocationCoordinate2D, double, double, CLLocationDirection))block {
    if (!route || !block || !options.isValid) return;
    LSMotionPlan *plan = [[LSMotionPlan alloc] initWithRoute:route];
    LSMotionParams params = LSParamsForOptions(options, plan);
    if (!(interval > 0) || !isfinite(interval)) interval = 1.0;
    NSTimeInterval estimate = LSRemainingFrom(&plan->_motion, params, (LSMotionState){.segment = 1});
    // Long trips are sampled less often so the files stay a reasonable size.
    if (isfinite(estimate) && estimate / interval > 100000) interval = ceil(estimate / 100000);
    LSMotionState state;
    LSMotionReset(&state);
    NSTimeInterval time = 0;
    CLLocationDirection heading = 0;
    CLLocationCoordinate2D coordinate = [route coordinateAtDistance:0 heading:&heading];
    block(0, coordinate, 0, 0, isfinite(heading) ? heading : 0);
    unsigned guard = 0;
    while (!state.finished && guard++ < 2000000) {
        double used = LSMotionStep(&plan->_motion, &params, &state, interval);
        if (used <= 0) break;
        time += used;
        CLLocationDirection next = heading;
        coordinate = [route coordinateAtDistance:state.covered heading:&next];
        if (isfinite(next) && !state.dwelling && !state.halted) heading = next;
        double speed = state.finished ? 0.0 : state.speed;
        block(time, coordinate, speed, state.covered, heading);
    }
}

@end
