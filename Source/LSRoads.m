#import "LSRoads.h"
#import "LSRoadData.h"
#import "PersistenceManager.h"
#import "SessionController.h"
#import "RouteMotion.h"
#import "LSUnits.h"
#import <MapKit/MapKit.h>

NSNotificationName const LSRoadsDidChangeNotification = @"LSRoadsDidChange";
NSString *const LSRoadsRouteKey = @"route";
NSString *const LSRoadsUpdateKey = @"update";
NSString *const LSRoadsReplacedKey = @"replaced";
NSString *const LSRoadsReplacementKey = @"replacement";

static NSString *const kLSMatchServer = @"valhalla1.openstreetmap.de";
static NSString *const kLSNodeServer = @"overpass-api.de";
// How the servers' operators can tell this client's requests apart. Valhalla's public server asks
// for the app to be announced in its GitHub Discussions, under this name.
static NSString *const kLSClientName = @"LSpoof";
// The public servers ask for no more than one request a second.
static const NSTimeInterval kLSRequestSpacing = 1.2;
// While stops are still being moved around, only the last version is looked up.
static const NSTimeInterval kLSLookupDelay = 0.8;
static const double kLSLongestLookup = 1000000.0;
static const NSUInteger kLSLargestAnswer = 16 * 1024 * 1024;
static const NSTimeInterval kLSTrafficLifetime = 15 * 60, kLSTrafficRetry = 5 * 60;

NSString *LSHaltName(int kind) {
    switch (kind) {
        case LSMotionHaltStopSign: return @"Stop sign";
        case LSMotionHaltGate: return @"Gate";
        case LSMotionHaltSpeaker: return @"At the speaker";
        case LSMotionHaltWindow: return @"At the window";
        default: return @"Red light";
    }
}

NSString *LSVisitState(LSRouteSimulator *engine) {
    switch (engine.visitKind) {
        case LSVisitGarage: return [NSString stringWithFormat:@"In the garage, floor %d", engine.garageFloor];
        case LSVisitDriveThru: return @"In the drive-thru";
        default: return nil;
    }
}

NSString *LSVisitWait(LSRouteSimulator *engine) {
    NSArray<LSRouteWaypoint *> *places = engine.route.waypoints;
    NSUInteger index = engine.plannedStopsReached;   // The first place is From.
    if (!engine.isWaitingAtStop || !index || index >= places.count) return nil;
    LSPlaceVisit *visit = places[index].visit;
    if (visit.kind == LSVisitGate) return @"Waiting at the gate";
    return visit.kind == LSVisitGarage ? [NSString stringWithFormat:@"Parked on floor %d", visit.floors] : nil;
}

NSString *LSVisitSymbol(int kind) {
    switch (kind) {
        case LSVisitGarage: return @"parkingsign.circle.fill";
        case LSVisitDriveThru: return @"takeoutbag.and.cup.and.straw.fill";
        case LSVisitGate: return @"hand.raised.fill";
        default: return @"building.2";
    }
}

NSString *LSPlaybackState(LSRouteSimulator *engine, NSString *__autoreleasing *symbol, BOOL *heldUp, double *remaining) {
    BOOL paused = engine.isPaused, waiting = !paused && engine.isWaitingAtStop, halted = !paused && engine.isHeldUp, lost = !paused && engine.signalLost;
    NSString *title = @"Moving", *image = @"location.north.line.fill";
    if (paused) {
        title = @"Paused";
        image = @"pause.circle.fill";
    } else if (halted) {
        title = LSHaltName(engine.heldUpBy);
        BOOL off = LSVisitState(engine) != nil; // At the speaker or the window.
        image = engine.heldUpBy == LSMotionHaltGate ? @"hand.raised.fill" : (off ? LSVisitSymbol(engine.visitKind) : @"exclamationmark.octagon.fill");
    } else if (lost) {
        title = @"In a tunnel";
        image = @"antenna.radiowaves.left.and.right.slash";
    } else if (waiting) {
        title = LSVisitWait(engine) ?: [NSString stringWithFormat:@"Waiting at stop %lu", (unsigned long)MAX((NSUInteger)1, engine.plannedStopsReached)];
        image = @"hourglass";
    } else if (LSVisitState(engine)) {
        title = LSVisitState(engine);
        image = LSVisitSymbol(engine.visitKind);
    }
    if (symbol) *symbol = image;
    if (heldUp) *heldUp = paused || waiting || halted || lost;
    if (remaining) *remaining = halted ? engine.heldUpRemaining : (waiting && !lost ? engine.waitRemaining : NAN);
    return title;
}

NSString *LSOverLimit(double factor, BOOL spoken) {
    long percent = lround((factor - 1) * 100);
    if (!percent) return nil;
    if (spoken) return [NSString stringWithFormat:@"%ld percent %@", labs(percent), percent > 0 ? @"over" : @"under"];
    return [NSString stringWithFormat:@"%@%ld %%", percent > 0 ? @"+" : @"−", labs(percent)];
}

NSString *LSRoadSpeedText(LSRouteSimulator *engine, BOOL spoken) {
    double limit = engine.roadLimitKmh;
    NSString *over = LSOverLimit(engine.options.limitFactor, spoken);
    if (!engine.currentLegFollowsLimits) return over ? [NSString stringWithFormat:spoken ? @"With the traffic, %@" : @"With the traffic · %@", over] : @"With the traffic";
    NSString *speed = !isfinite(limit) ? nil : (spoken ? LSSpokenSpeed(limit) : LSSpeedText(limit));
    NSString *text = !speed ? @"No limit known here" : [NSString stringWithFormat:engine.roadLimitIsPosted ? @"Limit %@" : @"Usual speed %@", speed];
    return over ? [NSString stringWithFormat:spoken ? @"%@, %@" : @"%@ · %@", text, over] : text;
}

typedef void (^LSRoadsAnswer)(id _Nullable json, NSInteger status);

// One driving leg of the route being looked up.
@interface LSRoadsLeg : NSObject
@property (nonatomic) double offset;
@property (nonatomic, strong) NSData *coordinates;
@property (nonatomic, strong, nullable) LSRoadData *known;
@property (nonatomic, strong) NSArray<LSRoadPiece *> *pieces;
@property (nonatomic, strong) NSMutableArray<LSRoadData *> *found;
@property (nonatomic) BOOL incomplete;
@end
@implementation LSRoadsLeg
@end

@interface LSRoads ()
@property (nonatomic, strong, nullable) NSURLSession *session;
@property (nonatomic, strong, nullable) NSURLSessionTask *task;
@property (nonatomic, strong) NSCache<NSData *, LSRoadData *> *legs;   // By the leg's points.
@property (nonatomic, strong) NSCache<NSString *, LSPlaceVisit *> *visits; // By kind and place.
@property (nonatomic, strong, nullable) LSRoute *lookupRoute;
@property (nonatomic) NSUInteger lookupRevision;
@property (nonatomic, strong, nullable) LSRoute *problemRoute;
@property (nonatomic, copy, nullable) NSString *problem;
@property (nonatomic) NSTimeInterval nextRequest;                       // System uptime.
@property (nonatomic, strong, nullable) LSRoute *trafficRoute;
@property (nonatomic) NSUInteger trafficRevision;
@property (nonatomic) BOOL trafficAsked;
@property (nonatomic, strong, nullable) MKDirections *trafficRequest;
@property (nonatomic, strong, nullable) LSRoute *trafficProblemRoute;
@property (nonatomic, copy, nullable) NSString *trafficProblem;
@property (nonatomic) NSTimeInterval lastSessionCheck;
// The playing route's own tries: which path, when the next one may be, and how many failed.
@property (nonatomic, strong, nullable) LSRoute *triedRoute;
@property (nonatomic) NSTimeInterval nextTry;
@property (nonatomic) NSUInteger failedTries;
@property (nonatomic) NSTimeInterval triedTrafficAt;
@end

@implementation LSRoads

+ (instancetype)shared {
    static LSRoads *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[self alloc] init]; });
    return instance;
}

+ (NSString *)buildingServerName { return kLSNodeServer; }
+ (BOOL)mayLookUpBuildings { return PersistenceManager.shared.roadLookupAllowed || PersistenceManager.shared.buildingLookupAllowed; }
+ (NSString *)serverNames { return [NSString stringWithFormat:@"%@ and %@", kLSMatchServer, kLSNodeServer]; }

- (instancetype)init {
    self = [super init];
    if (self) {
        _legs = [[NSCache alloc] init];
        _legs.countLimit = 60;
        _visits = [[NSCache alloc] init];
        _visits.countLimit = 60;
        _triedTrafficAt = -INFINITY;
    }
    return self;
}

- (void)activate {
    [NSNotificationCenter.defaultCenter removeObserver:self name:LSSessionDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(sessionChanged:) name:LSSessionDidChangeNotification object:nil];
}

+ (double)drivingDistanceOfRoute:(LSRoute *)route {
    if (!route || route.fromTrack) return 0;
    double meters = 0;
    for (NSUInteger index = 0; index < route.legs.count; index++) {
        if (route.legs[index].transportType != MKDirectionsTransportTypeAutomobile) continue;
        double start = 0, end = 0;
        [route getStreetStart:&start end:&end ofLegAtIndex:index];
        meters += end - start;
    }
    return meters;
}

- (void)postUserInfo:(nullable NSDictionary *)info {
    [NSNotificationCenter.defaultCenter postNotificationName:LSRoadsDidChangeNotification object:self userInfo:info];
}

// Hands a result to the session's route and to everyone else who holds the route.
- (void)deliver:(LSRoadsUpdate)update forRoute:(LSRoute *)route {
    LSSessionController *session = LSSessionController.shared;
    LSRoute *retained = session.retainedRoute, *replacement = nil;
    if ([retained hasSamePathAs:route]) {
        replacement = update(retained);
        if (replacement && ![session updatePlayingRoute:replacement]) replacement = nil;
    }
    NSMutableDictionary *info = [@{ LSRoadsRouteKey: route, LSRoadsUpdateKey: [update copy] } mutableCopy];
    if (replacement) { info[LSRoadsReplacedKey] = retained; info[LSRoadsReplacementKey] = replacement; }
    [self postUserInfo:info];
}

#pragma mark - What the playing route lacks

// Ten times a second while a route plays, so only a look at the clock in most cases.
- (void)sessionChanged:(NSNotification *)note {
    (void)note;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now - self.lastSessionCheck < 3) return;
    self.lastSessionCheck = now;
    LSRouteSimulator *engine = LSRouteSimulator.shared;
    LSRoute *route = LSSessionController.shared.retainedRoute;
    if (!engine.isSimulating || engine.isPaused || engine.route != route) return;
    LSPlaybackOptions *options = engine.options;
    if ((options.recordedPace && route.hasTiming) || ![LSRoads drivingDistanceOfRoute:route]) return;
    // Another lookup, for a route being planned, goes first; this one's turn comes after it.
    if ((options.followsLimits || options.stopsAtLights || options.losesSignal) && !route.road.isComplete && !self.lookupRoute &&
        PersistenceManager.shared.roadLookupAllowed) {
        if (![self.triedRoute hasSamePathAs:route]) { self.triedRoute = route; self.nextTry = 0; self.failedTries = 0; }
        if (now >= self.nextTry) [self lookUpRoute:route];
    }
    if (options.followsTraffic && [LSRoads trafficIsStaleForRoute:route] && !self.trafficRoute && now - self.triedTrafficAt > kLSTrafficRetry) {
        self.triedTrafficAt = now;
        [self updateTrafficForRoute:route];
    }
}

// When the playing route may ask again after a lookup of its path ended.
- (void)noteTryOfRoute:(LSRoute *)route found:(BOOL)found final:(BOOL)final {
    if (![self.triedRoute hasSamePathAs:route]) return;
    self.failedTries = found ? 0 : self.failedTries + 1;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    self.nextTry = final ? INFINITY : (found ? now + 30 : now + 60 * pow(2, MIN((NSUInteger)6, self.failedTries)));
}

#pragma mark - Roads

- (BOOL)isLookingUpRoute:(LSRoute *)route { return route && self.lookupRoute && [self.lookupRoute hasSamePathAs:route]; }
- (NSString *)problemForRoute:(LSRoute *)route { return route && self.problemRoute && [self.problemRoute hasSamePathAs:route] ? self.problem : nil; }

- (void)cancelLookup {
    if (!self.lookupRoute) return;
    self.lookupRevision++;
    self.lookupRoute = nil;
    [self.task cancel];
    self.task = nil;
    [self postUserInfo:nil];
}

- (void)lookUpRoute:(LSRoute *)route {
    if (!PersistenceManager.shared.roadLookupAllowed || [self isLookingUpRoute:route]) return;
    NSUInteger revision = ++self.lookupRevision;
    [self.task cancel];
    self.task = nil;
    self.problemRoute = nil;
    self.problem = nil;
    double driving = [LSRoads drivingDistanceOfRoute:route];
    if (!(driving > 0)) { self.lookupRoute = nil; return; }
    self.lookupRoute = route;
    if (driving > kLSLongestLookup) {
        [self noteTryOfRoute:route found:NO final:YES];
        [self endLookup:revision problem:@"The drive is too long to look up its roads."];
        return;
    }
    NSMutableArray<LSRoadsLeg *> *legs = [NSMutableArray array];
    BOOL allKnown = YES;
    for (NSUInteger index = 0; index < route.legs.count; index++) {
        LSRouteLeg *part = route.legs[index];
        if (part.transportType != MKDirectionsTransportTypeAutomobile) continue;
        LSRoadsLeg *leg = [[LSRoadsLeg alloc] init];
        double start = 0, end = 0;
        // Only the streets: no map has the ramps of a garage.
        [route getStreetStart:&start end:&end ofLegAtIndex:index];
        leg.offset = start;
        leg.coordinates = [route coordinatesForLegAtIndex:index];
        if (!leg.coordinates) continue;
        leg.known = [self.legs objectForKey:leg.coordinates];
        leg.found = [NSMutableArray array];
        allKnown = allKnown && leg.known;
        [legs addObject:leg];
    }
    [self postUserInfo:nil];
    __weak typeof(self) weakSelf = self;
    // Never at once, so nobody's route changes in the middle of showing it.
    if (allKnown) { dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf finishLookup:revision legs:legs]; }); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kLSLookupDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakSelf.lookupRevision != revision) return;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            for (LSRoadsLeg *leg in legs) if (!leg.known) leg.pieces = [LSRoadPiece piecesForCoordinates:leg.coordinates];
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf lookUpLegs:legs leg:0 piece:0 revision:revision]; });
        });
    });
}

// One piece after the other: these are shared public servers.
- (void)lookUpLegs:(NSArray<LSRoadsLeg *> *)legs leg:(NSUInteger)legIndex piece:(NSUInteger)pieceIndex revision:(NSUInteger)revision {
    if (revision != self.lookupRevision) return;
    while (legIndex < legs.count && (legs[legIndex].known || pieceIndex >= legs[legIndex].pieces.count)) { legIndex++; pieceIndex = 0; }
    if (legIndex >= legs.count) { [self finishLookup:revision legs:legs]; return; }
    LSRoadsLeg *leg = legs[legIndex];
    LSRoadPiece *piece = leg.pieces[pieceIndex];
    __weak typeof(self) weakSelf = self;
    dispatch_block_t next = ^{ [weakSelf lookUpLegs:legs leg:legIndex piece:pieceIndex + 1 revision:revision]; };
    NSMutableURLRequest *request = [self requestTo:[NSString stringWithFormat:@"https://%@/trace_attributes", kLSMatchServer] type:@"application/json"];
    request.HTTPBody = [piece matchBody];
    [self send:request retries:1 revision:revision completion:^(id json, NSInteger status) {
        // 400: the server knows no streets along this piece, which asking again won't change.
        if (status == 400) { next(); return; }
        [weakSelf work:^{ return [piece readMatch:json]; } then:^(BOOL matched) {
            typeof(self) self = weakSelf;
            if (!self || revision != self.lookupRevision) return;
            if (!matched) {
                leg.incomplete = YES;
                // Without an answer to the first question the others would only wait for theirs.
                if (!json) [self finishLookup:revision legs:legs];
                else next();
                return;
            }
            NSString *query = [piece nodeQuery];
            if (!query) { [leg.found addObject:[piece roadData]]; next(); return; }
            // Without its answer the lights still come from the first server, just not all of them.
            [self send:[self nodeRequest:query] retries:1 revision:revision completion:^(id answer, __unused NSInteger code) {
                __block LSRoadData *data = nil;
                [weakSelf work:^{
                    BOOL read = [piece readNodes:answer];
                    data = [piece roadData];
                    return read;
                } then:^(__unused BOOL read) {
                    if (data) [leg.found addObject:data];
                    next();
                }];
            }];
        }];
    }];
}

- (void)work:(BOOL (^)(void))work then:(void (^)(BOOL result))then {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL result = work();
        dispatch_async(dispatch_get_main_queue(), ^{ then(result); });
    });
}

- (void)finishLookup:(NSUInteger)revision legs:(NSArray<LSRoadsLeg *> *)legs {
    if (revision != self.lookupRevision) return;
    NSMutableArray<LSRoadData *> *parts = [NSMutableArray array];
    NSMutableArray<NSNumber *> *offsets = [NSMutableArray array];
    BOOL incomplete = NO;
    for (LSRoadsLeg *leg in legs) {
        LSRoadData *data = leg.known;
        if (!data && leg.found.count) {
            // The pieces of a leg are all measured from the leg's start.
            NSMutableArray<NSNumber *> *zeros = [NSMutableArray array];
            for (NSUInteger index = 0; index < leg.found.count; index++) [zeros addObject:@0];
            data = [LSRoadData dataByJoining:leg.found offsets:zeros];
            // Kept only when whole, so Try again fills the gap.
            if (data && !leg.incomplete && leg.found.count == leg.pieces.count && data.hasSigns) [self.legs setObject:data forKey:leg.coordinates];
        }
        incomplete = incomplete || leg.incomplete || (!leg.known && !leg.pieces);
        if (!data) continue;
        [parts addObject:data];
        [offsets addObject:@(leg.offset)];
    }
    LSRoadData *road = [LSRoadData dataByJoining:parts offsets:offsets];
    if (road && incomplete) road = [road partialData];
    [self noteTryOfRoute:self.lookupRoute found:road.isComplete final:!road && !incomplete];
    if (!road && !incomplete) {
        // Answered, but OpenStreetMap has no streets here.
        [self endLookup:revision problem:@"OpenStreetMap has no roads along this route."];
        return;
    }
    // What a found one still lacks, it says itself.
    NSString *problem = road ? nil : @"The map servers didn’t answer. Check your connection and try again.";
    LSRoute *route = self.lookupRoute;
    self.lookupRoute = nil;
    self.task = nil;
    self.problem = problem;
    self.problemRoute = problem ? route : nil;
    if (!road || !route) { [self postUserInfo:nil]; return; }
    [self deliver:^LSRoute *(LSRoute *held) {
        // A second try that got less than there was already changes nothing.
        return held.road.isComplete && !road.isComplete ? nil : [held routeWithRoad:road];
    } forRoute:route];
}

- (void)endLookup:(NSUInteger)revision problem:(NSString *)problem {
    if (revision != self.lookupRevision) return;
    self.problemRoute = self.lookupRoute;
    self.problem = problem;
    self.lookupRoute = nil;
    self.task = nil;
    [self postUserInfo:nil];
}

#pragma mark - Requests

- (NSMutableURLRequest *)requestTo:(NSString *)address type:(NSString *)type {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:address]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 25;
    [request setValue:type forHTTPHeaderField:@"Content-Type"];
    // Without this the name of the app LSpoof runs in would be sent.
    [request setValue:kLSClientName forHTTPHeaderField:@"User-Agent"];
    [request setValue:kLSClientName forHTTPHeaderField:@"X-Client-Id"];
    // Nor are the user's languages anyone's business.
    [request setValue:@"en" forHTTPHeaderField:@"Accept-Language"];
    return request;
}

- (void)prepareSession {
    if (self.session) return;
    // Nothing kept on disk, no cookies, none of the host's settings.
    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.HTTPShouldSetCookies = NO;
    configuration.URLCache = nil;
    configuration.timeoutIntervalForResource = 40;
    self.session = [NSURLSession sessionWithConfiguration:configuration];
}

// Seconds until the next question may go out.
- (NSTimeInterval)takeTurn {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime, wait = MAX(0, self.nextRequest - now);
    self.nextRequest = now + wait + kLSRequestSpacing;
    return wait;
}

- (NSURLRequest *)nodeRequest:(NSString *)query {
    NSMutableURLRequest *request = [self requestTo:[NSString stringWithFormat:@"https://%@/api/interpreter", kLSNodeServer] type:@"application/x-www-form-urlencoded"];
    NSCharacterSet *plain = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    request.HTTPBody = [[@"data=" stringByAppendingString:[query stringByAddingPercentEncodingWithAllowedCharacters:plain] ?: @""] dataUsingEncoding:NSUTF8StringEncoding];
    return request;
}

- (void)lookUpVisit:(LSPlaceVisit *)visit at:(CLLocationCoordinate2D)coordinate completion:(void (^)(LSPlaceVisit *))completion {
    NSString *query = [visit shapeQueryAtLatitude:coordinate.latitude longitude:coordinate.longitude];
    if (!query || !LSRoads.mayLookUpBuildings) { dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); }); return; }
    NSString *key = [NSString stringWithFormat:@"%d %.5f,%.5f", visit.kind, coordinate.latitude, coordinate.longitude];
    LSPlaceVisit *known = [self.visits objectForKey:key];
    if (known) { dispatch_async(dispatch_get_main_queue(), ^{ completion([visit visitWithShapeOf:known]); }); return; }
    [self prepareSession];
    NSURLRequest *request = [self nodeRequest:query];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)([self takeTurn] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        // Taken back meanwhile.
        if (!weakSelf || !LSRoads.mayLookUpBuildings) { completion(nil); return; }
        [[weakSelf.session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, __unused NSError *error) {
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
            id json = status == 200 && data.length && data.length <= kLSLargestAnswer ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
            LSPlaceVisit *found = json ? [visit visitByReadingShape:json latitude:coordinate.latitude longitude:coordinate.longitude] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (found) [weakSelf.visits setObject:found forKey:key];
                completion(found);
            });
        }] resume];
    });
}

// Answers on the main thread with the JSON, or nil when there was none to be had.
- (void)send:(NSURLRequest *)request retries:(NSUInteger)retries revision:(NSUInteger)revision completion:(LSRoadsAnswer)completion {
    [self prepareSession];
    NSTimeInterval wait = [self takeTurn];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (!self || revision != self.lookupRevision) return;
        self.task = [self.session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, __unused NSError *error) {
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
            id json = status == 200 && data.length && data.length <= kLSLargestAnswer ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) self = weakSelf;
                if (!self || revision != self.lookupRevision) return;
                // Too busy, or a hiccup on the way: once more, a little later.
                if (!json && status != 400 && retries > 0) {
                    self.nextRequest = MAX(self.nextRequest, NSProcessInfo.processInfo.systemUptime + 4);
                    [self send:request retries:retries - 1 revision:revision completion:completion];
                    return;
                }
                completion([json isKindOfClass:NSDictionary.class] ? json : nil, status);
            });
        }];
        [self.task resume];
    });
}

#pragma mark - Traffic

+ (BOOL)trafficIsStaleForRoute:(LSRoute *)route { return !route.trafficDate || -route.trafficDate.timeIntervalSinceNow > kLSTrafficLifetime; }
- (BOOL)isAskingTrafficForRoute:(LSRoute *)route { return route && self.trafficRoute && [self.trafficRoute hasSamePathAs:route]; }
- (NSString *)trafficProblemForRoute:(LSRoute *)route {
    return route && self.trafficProblemRoute && [self.trafficProblemRoute hasSamePathAs:route] ? self.trafficProblem : nil;
}

- (void)updateTrafficForRoute:(LSRoute *)route {
    if ([self isAskingTrafficForRoute:route]) return;
    NSUInteger revision = ++self.trafficRevision;
    [self.trafficRequest cancel];
    self.trafficRequest = nil;
    self.trafficProblemRoute = nil;
    self.trafficProblem = nil;
    if (!([LSRoads drivingDistanceOfRoute:route] > 0)) { self.trafficRoute = nil; return; }
    self.trafficRoute = route;
    [self postUserInfo:nil];
    NSMutableArray<NSNumber *> *times = [NSMutableArray array];
    for (LSRouteLeg *leg in route.legs) [times addObject:@(leg.trafficTime)];
    [self askTraffic:0 times:times found:NO revision:revision];
}

- (void)askTraffic:(NSUInteger)index times:(NSMutableArray<NSNumber *> *)times found:(BOOL)found revision:(NSUInteger)revision {
    if (index == 0) self.trafficAsked = NO;
    if (revision != self.trafficRevision) return;
    LSRoute *route = self.trafficRoute;
    // Legs already driven keep the traffic they were driven in.
    LSRouteSimulator *engine = LSRouteSimulator.shared;
    double covered = engine.isSimulating && [engine.route hasSamePathAs:route] ? engine.distanceCovered : 0;
    while (index < route.legs.count && (route.legs[index].transportType != MKDirectionsTransportTypeAutomobile || route.legs[index].endDistance <= covered)) index++;
    if (index >= route.legs.count) {
        self.trafficRoute = nil;
        self.trafficRequest = nil;
        if (!found) {
            // With the last driven leg behind there was nothing to ask, which is no problem.
            if (!self.trafficAsked) { [self postUserInfo:nil]; return; }
            self.trafficProblemRoute = route;
            self.trafficProblem = @"Apple Maps gave no time with traffic for this route.";
            [self postUserInfo:nil];
            return;
        }
        NSArray<NSNumber *> *result = [times copy];
        NSDate *date = [NSDate date];
        [self deliver:^LSRoute *(LSRoute *held) { return [held routeWithTrafficTimes:result date:date]; } forRoute:route];
        return;
    }
    NSData *points = [route coordinatesForLegAtIndex:index];
    __weak typeof(self) weakSelf = self;
    if (!points) { [self askTraffic:index + 1 times:times found:found revision:revision]; return; }
    const CLLocationCoordinate2D *coordinates = points.bytes;
    MKMapItem *(^item)(CLLocationCoordinate2D) = ^MKMapItem *(CLLocationCoordinate2D coordinate) {
        return [[MKMapItem alloc] initWithPlacemark:[[MKPlacemark alloc] initWithCoordinate:coordinate]];
    };
    MKDirectionsRequest *request = [[MKDirectionsRequest alloc] init];
    request.source = item(coordinates[0]);
    request.destination = item(coordinates[points.length / sizeof *coordinates - 1]);
    request.transportType = MKDirectionsTransportTypeAutomobile;
    MKDirections *directions = [[MKDirections alloc] initWithRequest:request];
    self.trafficRequest = directions;
    self.trafficAsked = YES;
    [directions calculateETAWithCompletionHandler:^(MKETAResponse *response, __unused NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSTimeInterval seconds = response.expectedTravelTime;
            // A time no car could make, or for a quite different way, is worse than none.
            double from = 0, to = 0;
            [route getStreetStart:&from end:&to ofLegAtIndex:index];
            double meters = to - from;
            BOOL usable = response && isfinite(seconds) && seconds > 0 && meters / seconds < 70;
            if (usable) times[index] = @(seconds);
            [weakSelf askTraffic:index + 1 times:times found:found || usable revision:revision];
        });
    }];
}
@end
