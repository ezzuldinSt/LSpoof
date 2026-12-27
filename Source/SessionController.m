#import "SessionController.h"
#import "PersistenceManager.h"
#import "LSSettings.h"
#import "LSSpeed.h"
#import "LSUnits.h"
#import <UIKit/UIKit.h>
#import <os/lock.h>

NSNotificationName const LSSessionDidChangeNotification = @"LSSessionDidChange";

@interface LSSessionSnapshot ()
@property (nonatomic, assign) LSSessionMode mode;
@property (nonatomic, strong, nullable) CLLocation *location;
@property (nonatomic, assign) uint64_t generation;
@property (nonatomic, assign) BOOL fluctuationEnabled;
@property (nonatomic, assign) double fluctuationRadius;
@property (nonatomic, assign) BOOL signalLost;
@property (nonatomic, assign) BOOL steered;
@end
@implementation LSSessionSnapshot
@end

@interface LSResumeOffer ()
@property (nonatomic, strong) LSRoute *route;
@property (nonatomic, strong) LSPlaybackOptions *options;
@property (nonatomic) double covered;
@property (nonatomic) double remainingDistance;
@property (nonatomic) NSTimeInterval remainingTime;
@property (nonatomic, strong) LSRouteCheckpoint *checkpoint;
@end
@implementation LSResumeOffer
// Any thread: the estimate replays the rest of the route, which can take a moment.
+ (nullable instancetype)offerWithRoute:(LSRoute *)route checkpoint:(LSRouteCheckpoint *)checkpoint fallback:(LSPlaybackOptions *)fallback {
    if (!route || !checkpoint.isUnfinished || checkpoint.covered >= route.distance - 0.5) return nil;
    LSResumeOffer *offer = [[self alloc] init];
    offer.route = route;
    offer.checkpoint = checkpoint;
    offer.options = [LSPlaybackOptions optionsWithPlayback:checkpoint.playback] ?: [fallback copy];
    offer.covered = checkpoint.covered;
    offer.remainingDistance = MAX(0, route.distance - checkpoint.covered);
    offer.remainingTime = [LSRouteSimulator remainingTimeForRoute:route options:offer.options covered:checkpoint.covered waitRemaining:checkpoint.waitRemaining];
    return offer;
}
@end

@interface LSSessionController () <LSRouteSimulatorDelegate> {
    os_unfair_lock _snapshotLock;
    LSSessionSnapshot *_snapshot;
    uint64_t _generation;
    BOOL _pausedForBackground;
    NSTimeInterval _lastCheckpoint;
    // The persisted copy of the retained route (#20): its identifier on disk, where it got to,
    // and the offer to go on from there. Main thread.
    NSString *_activeRouteID;
    LSRouteCheckpoint *_checkpoint;
    LSResumeOffer *_cachedOffer;
    // Bumped by every start, held location and turn-off, so a slow restore can tell it is stale.
    uint64_t _routeRevision;
    BOOL _restoreStarted;
    // Moving by hand. Main thread.
    BOOL _steering;
    double _steerSpeed;
}
@property (nonatomic, strong, nullable) LSRoute *retainedRoute;
@end

@implementation LSSessionController

+ (instancetype)shared {
    static LSSessionController *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ instance = [[self alloc] init]; });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _snapshotLock = OS_UNFAIR_LOCK_INIT;
        _generation = 1;
        PersistenceManager *store = [PersistenceManager shared];
        // A terminated route restores its last checkpoint as a held location.
        store.simulationWasActive = NO;
        [LSRouteSimulator shared].delegate = self;
        [self publishMode:store.isSpoofingEnabled ? LSSessionModeStatic : LSSessionModeOff
              coordinate:store.spoofCoordinate heading:store.heading];
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(applicationDidEnterBackground:)
                                                   name:UIApplicationDidEnterBackgroundNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(applicationWillEnterForeground:)
                                                   name:UIApplicationWillEnterForegroundNotification object:nil];
    }
    return self;
}

- (LSSessionSnapshot *)snapshot {
    os_unfair_lock_lock(&_snapshotLock);
    LSSessionSnapshot *snapshot = _snapshot;
    os_unfair_lock_unlock(&_snapshotLock);
    return snapshot;
}

- (void)onMain:(dispatch_block_t)command {
    if (NSThread.isMainThread) command();
    else dispatch_sync(dispatch_get_main_queue(), command);
}

- (void)publishMode:(LSSessionMode)mode coordinate:(CLLocationCoordinate2D)coordinate heading:(CLLocationDirection)heading {
    PersistenceManager *store = [PersistenceManager shared];
    LSRouteSimulator *simulator = [LSRouteSimulator shared];
    LSSessionSnapshot *snapshot = [[LSSessionSnapshot alloc] init];
    snapshot.mode = mode;
    snapshot.generation = _generation;
    // A saved place can carry its own radius, or turn wandering off for itself.
    double placeRadius = store.activeRadiusOverride;
    BOOL wander = isfinite(placeRadius) ? placeRadius > 0 : store.fluctuationEnabled;
    snapshot.fluctuationEnabled = mode == LSSessionModeStatic && wander;
    snapshot.fluctuationRadius = isfinite(placeRadius) && placeRadius > 0 ? placeRadius : store.fluctuationRadius;
    LSSessionSnapshot *last = self.snapshot;
    snapshot.steered = _steering && mode == LSSessionModeMoving;
    BOOL route = !snapshot.steered && (mode == LSSessionModeMoving || mode == LSSessionModePaused);
    snapshot.signalLost = route && simulator.signalLost;
    if (snapshot.signalLost && last.location && last.generation == _generation && (last.signalLost || last.mode == LSSessionModeMoving)) {
        // The last fix from before the tunnel, as old as it is.
        snapshot.location = last.location;
    } else if (mode != LSSessionModeOff && CLLocationCoordinate2DIsValid(coordinate)) {
        double speed = snapshot.steered ? _steerSpeed : (mode == LSSessionModeMoving ? simulator.currentSpeed : 0.0);
        double accuracy = route ? [LSRouteSimulator horizontalAccuracyForMode:simulator.transportMode] : 6.0;
        // Up in a garage, with concrete all around (#34); the car also stays there once parked.
        double inside = route ? simulator.visitAccuracy : store.heldAccuracy, height = route ? simulator.height : store.heldHeight;
        if (isfinite(inside) && inside > 0) accuracy = inside;
        snapshot.location = [[CLLocation alloc] initWithCoordinate:coordinate altitude:store.altitude + height
                                              horizontalAccuracy:accuracy verticalAccuracy:6.0
                                                          course:heading speed:speed timestamp:[NSDate date]];
    } else {
        snapshot.mode = LSSessionModeOff;
    }
    os_unfair_lock_lock(&_snapshotLock);
    _snapshot = snapshot;
    os_unfair_lock_unlock(&_snapshotLock);
    // UI subscribers observe completed commands, not intermediate persistence writes.
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:LSSessionDidChangeNotification object:self];
    });
}

- (BOOL)applyStaticCoordinate:(CLLocationCoordinate2D)coordinate {
    return [self applyStaticCoordinate:coordinate radiusOverride:NAN];
}

- (BOOL)applyStaticCoordinate:(CLLocationCoordinate2D)coordinate radiusOverride:(double)radius {
    // The same spot again, with another radius say, is still up in its garage.
    LSSessionSnapshot *now = self.snapshot;
    CLLocationCoordinate2D held = now.location.coordinate;
    BOOL same = now.mode == LSSessionModeStatic && now.location && fabs(held.latitude - coordinate.latitude) < 1e-7 && fabs(held.longitude - coordinate.longitude) < 1e-7;
    PersistenceManager *store = [PersistenceManager shared];
    return [self applyStaticCoordinate:coordinate radiusOverride:radius keepRoute:NO height:same ? store.heldHeight : 0 accuracy:same ? store.heldAccuracy : 0];
}

- (void)holdAtHeight:(double)height accuracy:(double)accuracy {
    PersistenceManager *store = [PersistenceManager shared];
    if (store.heldHeight != height) store.heldHeight = height;
    if (store.heldAccuracy != accuracy) store.heldAccuracy = accuracy;
}

- (BOOL)applyStaticCoordinate:(CLLocationCoordinate2D)coordinate radiusOverride:(double)radius keepRoute:(BOOL)keepRoute height:(double)height accuracy:(double)accuracy {
    if (!CLLocationCoordinate2DIsValid(coordinate)) return NO;
    __block BOOL applied = NO;
    [self onMain:^{
        [PersistenceManager shared].activeRadiusOverride = radius;
        BOOL wasOff = self.snapshot.mode == LSSessionModeOff;
        // The joystick takes hold of the new place by itself; until then it moves nothing.
        self->_steering = NO;
        self->_pausedForBackground = NO;
        [[LSRouteSimulator shared] stop];
        PersistenceManager *store = [PersistenceManager shared];
        applied = [store setSpoofCoordinate:coordinate enabled:YES];
        if (!applied) return;
        [self holdAtHeight:height accuracy:accuracy];
        store.simulationWasActive = NO;
        self.retainedRoute = nil;
        self->_routeRevision++;
        if (!keepRoute) [self forgetPersistedRoute];
        if (wasOff) self->_generation++;
        [self publishMode:LSSessionModeStatic coordinate:coordinate heading:store.heading];
    }];
    return applied;
}

- (BOOL)startRoute:(LSRoute *)route options:(LSPlaybackOptions *)options {
    if (![options isKindOfClass:LSPlaybackOptions.class] || !options.isValid || ![route isKindOfClass:LSRoute.class]) return NO;
    __block BOOL started = NO;
    [self onMain:^{ started = [self beginRoute:route options:options covered:0 wait:0 routeID:nil]; }];
    return started;
}

// A drift pattern for a run whose speed varies: the one it already has, or a new one, so the
// same route played twice doesn't slow down at the same doors.
static LSPlaybackOptions *LSOptionsWithPattern(LSPlaybackOptions *options, NSUInteger current) {
    NSUInteger seed = current ?: options.variationSeed;
    // It also picks the lights that are red and how long a drive-thru takes.
    if (seed == 0) seed = LSNewVariationSeed();
    if (seed == options.variationSeed) return options;
    LSPlaybackOptions *seeded = [options copy];
    seeded.variationSeed = seed;
    return seeded;
}

// Main thread. routeID nil is a new run, written to disk; otherwise it continues that one.
- (BOOL)beginRoute:(LSRoute *)route options:(LSPlaybackOptions *)options covered:(double)covered wait:(double)wait routeID:(nullable NSString *)routeID {
    BOOL wasOff = self.snapshot.mode == LSSessionModeOff;
    LSRouteSimulator *simulator = [LSRouteSimulator shared];
    LSPlaybackOptions *previous = simulator.options;
    simulator.options = LSOptionsWithPattern(options, 0);
    // The engine validates the complete replacement before stopping the old route.
    BOOL started = covered > 0 || wait > 0 ? [simulator startWithRoute:route covered:covered waitRemaining:wait] : [simulator startWithRoute:route];
    if (!started) {
        simulator.options = previous;
        return NO;
    }
    self.retainedRoute = route;
    _steering = NO;
    _pausedForBackground = NO;
    _lastCheckpoint = NSProcessInfo.processInfo.systemUptime;
    _routeRevision++;
    PersistenceManager *store = [PersistenceManager shared];
    store.activeRadiusOverride = NAN;
    [store setSpoofCoordinate:simulator.currentCoordinate enabled:YES];
    store.simulationWasActive = YES;
    if (!routeID) {
        routeID = NSUUID.UUID.UUIDString;
        [self persistRoute:route identifier:routeID];
    }
    _activeRouteID = routeID;
    [self saveCheckpoint:[self currentCheckpoint]];
    if (wasOff) _generation++;
    [self publishMode:LSSessionModeMoving coordinate:simulator.currentCoordinate heading:simulator.currentHeading];
    return YES;
}

#pragma mark - Resume (#20)

// The copy a relaunch resumes from. Written off the main thread.
- (void)persistRoute:(LSRoute *)route identifier:(NSString *)identifier {
    LSRouteArchive *archive = route.archive;
    archive.identifier = identifier;
    [[PersistenceManager shared] storeActiveRoute:archive.dictionaryRepresentation];
}

// Where the simulator is on the retained route right now.
- (nullable LSRouteCheckpoint *)currentCheckpoint {
    LSRouteSimulator *simulator = [LSRouteSimulator shared];
    LSRoute *route = self.retainedRoute;
    if (!route || simulator.route != route || !_activeRouteID) return nil;
    // After stop the engine is back at zero; only a playing or arrived route knows where it is.
    if (!simulator.isSimulating && simulator.distanceCovered < route.distance - 0.5) return nil;
    LSRouteCheckpoint *checkpoint = [[LSRouteCheckpoint alloc] init];
    checkpoint.routeID = _activeRouteID;
    checkpoint.total = route.distance;
    checkpoint.covered = MIN(route.distance, MAX(0, simulator.distanceCovered));
    checkpoint.nextStop = simulator.nextStopIndex;
    checkpoint.waitRemaining = simulator.isWaitingAtStop ? simulator.waitRemaining : (simulator.isHeldUp ? simulator.heldUpRemaining : 0);
    checkpoint.playback = simulator.options.playback;
    return checkpoint;
}

- (void)saveCheckpoint:(nullable LSRouteCheckpoint *)checkpoint {
    if (!checkpoint) return;
    _checkpoint = checkpoint;
    _cachedOffer = nil;
    [PersistenceManager shared].routeCheckpoint = checkpoint.dictionaryRepresentation;
}

- (void)forgetPersistedRoute {
    PersistenceManager *store = [PersistenceManager shared];
    BOOL stored = _activeRouteID || _checkpoint || store.routeCheckpoint;
    _activeRouteID = nil;
    _checkpoint = nil;
    _cachedOffer = nil;
    if (stored) [store clearActiveRoute];
}

- (LSResumeOffer *)resumeOffer {
    if (!NSThread.isMainThread) return nil;
    LSRoute *route = self.retainedRoute;
    LSRouteCheckpoint *checkpoint = _checkpoint;
    if (!route || !checkpoint || ![checkpoint.routeID isEqualToString:_activeRouteID] || !checkpoint.isUnfinished ||
        LSRouteSimulator.shared.isSimulating || self.snapshot.mode != LSSessionModeStatic) return nil;
    if (_cachedOffer.route != route) _cachedOffer = [LSResumeOffer offerWithRoute:route checkpoint:checkpoint fallback:LSRouteSimulator.shared.options];
    return _cachedOffer;
}

- (BOOL)resumeRoute {
    __block BOOL started = NO;
    [self onMain:^{
        LSResumeOffer *offer = [self resumeOffer];
        LSRouteCheckpoint *checkpoint = self->_checkpoint;
        if (!offer || !checkpoint) return;
        started = [self beginRoute:offer.route options:offer.options covered:checkpoint.covered wait:checkpoint.waitRemaining routeID:self->_activeRouteID];
    }];
    return started;
}

- (LSResumeOffer *)offerForLater {
    if (!NSThread.isMainThread) return nil;
    if (!LSRouteSimulator.shared.isSimulating) return self.resumeOffer;
    return [LSResumeOffer offerWithRoute:self.retainedRoute checkpoint:[self currentCheckpoint] fallback:LSRouteSimulator.shared.options];
}

// Turning off dropped the copy on disk, so both write a new one.
- (BOOL)resumeOffer:(LSResumeOffer *)offer {
    __block BOOL started = NO;
    [self onMain:^{
        LSRouteCheckpoint *checkpoint = offer.checkpoint;
        started = checkpoint && [self beginRoute:offer.route options:offer.options covered:checkpoint.covered wait:checkpoint.waitRemaining routeID:nil];
    }];
    return started;
}

- (void)keepOffer:(LSResumeOffer *)offer {
    [self onMain:^{
        LSRouteCheckpoint *checkpoint = [offer.checkpoint copy];
        if (!checkpoint || self.snapshot.mode != LSSessionModeStatic || self.retainedRoute) return;
        checkpoint.routeID = NSUUID.UUID.UUIDString;
        self.retainedRoute = offer.route;
        self->_activeRouteID = checkpoint.routeID;
        [self persistRoute:offer.route identifier:checkpoint.routeID];
        [self saveCheckpoint:checkpoint];
        [NSNotificationCenter.defaultCenter postNotificationName:LSSessionDidChangeNotification object:self];
    }];
}

- (void)restorePersistedRoute {
    if (!NSThread.isMainThread || _restoreStarted) return;
    _restoreStarted = YES;
    PersistenceManager *store = [PersistenceManager shared];
    // Something already replaced it (a scheduled start, say), and that keeps its own copy.
    if (self.retainedRoute || LSRouteSimulator.shared.isSimulating) return;
    LSRouteCheckpoint *checkpoint = [LSRouteCheckpoint checkpointFromDictionary:store.routeCheckpoint];
    // A route only makes sense while its last point is the held location. One that arrived
    // has nothing to resume, and a relaunch then starts as it always did.
    if (!checkpoint || !checkpoint.isUnfinished || self.snapshot.mode != LSSessionModeStatic) {
        [store clearActiveRoute];
        return;
    }
    uint64_t revision = _routeRevision;
    LSPlaybackOptions *fallback = [LSRouteSimulator.shared.options copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        LSRouteArchive *archive = [LSRouteArchive archiveFromDictionary:[store loadActiveRoute] error:NULL];
        LSRoute *route = [archive.identifier isEqualToString:checkpoint.routeID] ? [LSRoute routeWithArchive:archive] : nil;
        // The same path to within a meter, or the checkpoint's distance would land elsewhere.
        if (route && fabs(route.distance - checkpoint.total) > 1.0) route = nil;
        LSResumeOffer *offer = route ? [LSResumeOffer offerWithRoute:route checkpoint:checkpoint fallback:fallback] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            // The session changed meanwhile; whatever changed it kept or cleared the stored route.
            if (revision != self->_routeRevision || self.retainedRoute) return;
            if (!route || !offer || self.snapshot.mode != LSSessionModeStatic) {
                // Unreadable: fall back quietly to the held location.
                [store clearActiveRoute];
                return;
            }
            self.retainedRoute = route;
            self->_activeRouteID = checkpoint.routeID;
            self->_checkpoint = checkpoint;
            self->_cachedOffer = offer;
            // The planner shows, and Replay uses, the speed and motion the route had.
            if (offer.options && !LSRouteSimulator.shared.isSimulating) LSRouteSimulator.shared.options = offer.options;
            // The floating button and an open picker pick up the offer.
            [NSNotificationCenter.defaultCenter postNotificationName:LSSessionDidChangeNotification object:self];
        });
    });
}

- (BOOL)updatePlaybackOptions:(LSPlaybackOptions *)options {
    if (![options isKindOfClass:LSPlaybackOptions.class] || !options.isValid) return NO;
    [self onMain:^{
        LSRouteSimulator *simulator = [LSRouteSimulator shared];
        // The playing run keeps its drift pattern, whatever else changes.
        simulator.options = LSOptionsWithPattern(options, simulator.options.variationSeed);
        if (simulator.isSimulating) {
            // A resume continues at the speed and motion it last had.
            [self saveCheckpoint:[self currentCheckpoint]];
            [self publishMode:simulator.isPaused ? LSSessionModePaused : LSSessionModeMoving
                  coordinate:simulator.currentCoordinate heading:simulator.currentHeading];
        }
    }];
    return YES;
}

// Round values of the unit the speed is shown in.
static double LSNextSpeed(double kmh, NSInteger direction) {
    return LSNextSpeedKmh(kmh, direction > 0 ? 1 : -1, LSUsesMiles());
}

static double LSNextMultiplier(double multiplier, NSInteger direction) {
    static const double steps[] = {0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4, 6, 8, 10};
    size_t count = sizeof(steps) / sizeof(steps[0]);
    if (direction > 0) { for (size_t i = 0; i < count; i++) if (steps[i] > multiplier + 0.001) return steps[i]; return MAX(multiplier, 10); } // Finish in goes further.
    for (size_t i = count; i > 0; i--) if (steps[i - 1] < multiplier - 0.001) return steps[i - 1];
    return MIN(multiplier, 0.25);
}

- (BOOL)updatePlayingRoute:(LSRoute *)route {
    if (![route isKindOfClass:LSRoute.class]) return NO;
    __block BOOL updated = NO;
    [self onMain:^{
        LSRouteSimulator *simulator = [LSRouteSimulator shared];
        LSRoute *retained = self.retainedRoute;
        if (!retained || ![route hasSamePathAs:retained]) return;
        // After a relaunch only the session has the route; the engine gets it when it resumes.
        updated = simulator.route == retained ? [simulator replaceRouteKeepingProgress:route] : !simulator.isSimulating;
        if (!updated) return;
        self.retainedRoute = route;
        self->_cachedOffer = nil;
        // The same run with new leg settings: a relaunch resumes it with them.
        if (self->_activeRouteID) {
            [self persistRoute:route identifier:self->_activeRouteID];
            [self saveCheckpoint:[self currentCheckpoint]];
        }
        if (!simulator.isSimulating) return;
        [self publishMode:simulator.isPaused ? LSSessionModePaused : LSSessionModeMoving
              coordinate:simulator.currentCoordinate heading:simulator.currentHeading];
    }];
    return updated;
}

- (BOOL)nudgeSpeed:(NSInteger)direction {
    __block BOOL changed = NO;
    [self onMain:^{
        LSRouteSimulator *simulator = [LSRouteSimulator shared];
        if (!simulator.isSimulating || direction == 0) return;
        LSPlaybackOptions *options = [simulator.options copy];
        if (simulator.currentLegFollowsRoad) {
            // In tenths over or under the limit, half of it to half as much again.
            double next = MAX(0.5, MIN(1.5, round(options.limitFactor * 10 + (direction > 0 ? 1 : -1)) / 10));
            changed = fabs(next - options.limitFactor) > 0.001;
            options.limitFactor = next;
            if (changed) [self updatePlaybackOptions:options];
            return;
        }
        if (simulator.currentLegHasOwnSpeed) {
            // The leg being played changes, so the location speeds up or slows down now.
            LSRoute *route = simulator.route;
            NSUInteger leg = simulator.currentLegIndex;
            double current = route.legs[leg].speedKmh, next = LSNextSpeed(current, direction);
            if (fabs(next - current) <= 0.01) return;
            NSMutableArray<NSNumber *> *speeds = [NSMutableArray arrayWithCapacity:route.legs.count];
            for (LSRouteLeg *each in route.legs) [speeds addObject:@(each.speedKmh)];
            speeds[leg] = @(next);
            LSRoute *updated = [route routeWithLegSpeeds:speeds];
            changed = updated && [self updatePlayingRoute:updated];
            return;
        }
        if (options.recordedPace && simulator.route.hasTiming) {
            double next = LSNextMultiplier(options.paceMultiplier, direction);
            changed = fabs(next - options.paceMultiplier) > 0.001;
            options.paceMultiplier = next;
        } else {
            double current = options.speedKmh;
            LSPlaybackOptions *next = [LSPlaybackOptions optionsWithSpeedKmh:LSNextSpeed(current, direction)];
            changed = fabs(next.speedKmh - current) > 0.01;
            options.mode = next.mode;
            options.customSpeedKmh = next.customSpeedKmh;
            options.recordedPace = NO;
        }
        if (changed) [self updatePlaybackOptions:options];
    }];
    return changed;
}

- (void)checkpointSimulator {
    LSRouteSimulator *simulator = [LSRouteSimulator shared];
    PersistenceManager *store = [PersistenceManager shared];
    store.heading = simulator.currentHeading;
    [store setSpoofCoordinate:simulator.currentCoordinate enabled:YES];
    double accuracy = simulator.visitAccuracy;
    [self holdAtHeight:simulator.height accuracy:isfinite(accuracy) ? round(accuracy) : 0];
    _lastCheckpoint = NSProcessInfo.processInfo.systemUptime;
    [self saveCheckpoint:[self currentCheckpoint]];
}

- (BOOL)saveSettings:(LSSettings *)settings {
    LSSettings *validated = [settings copy];
    if (!validated.isValid) return NO;
    [self onMain:^{
        LSSessionSnapshot *current = self.snapshot;
        [validated writeToStore];
        CLLocationDirection course = current.mode == LSSessionModeStatic ? validated.course : current.location.course;
        [self publishMode:current.mode coordinate:current.location ? current.location.coordinate : kCLLocationCoordinate2DInvalid heading:course];
    }];
    return YES;
}

- (void)pause {
    [self onMain:^{
        self->_pausedForBackground = NO;
        LSRouteSimulator *simulator = [LSRouteSimulator shared];
        if (!simulator.isSimulating || simulator.isPaused) return;
        [simulator pause];
        [self checkpointSimulator];
        [self publishMode:LSSessionModePaused coordinate:simulator.currentCoordinate heading:simulator.currentHeading];
    }];
}

- (void)resume {
    [self onMain:^{
        self->_pausedForBackground = NO;
        LSRouteSimulator *simulator = [LSRouteSimulator shared];
        if (!simulator.isSimulating || !simulator.isPaused) return;
        [simulator resume];
        [self publishMode:LSSessionModeMoving coordinate:simulator.currentCoordinate heading:simulator.currentHeading];
    }];
}

- (void)stopAndHold {
    [self onMain:^{
        LSSessionSnapshot *snapshot = self.snapshot;
        if (!snapshot.location) return;
        // In a tunnel the snapshot is still at its entrance; the car is where the engine says.
        LSRouteSimulator *simulator = [LSRouteSimulator shared];
        CLLocationCoordinate2D spot = snapshot.signalLost ? simulator.currentCoordinate : snapshot.location.coordinate;
        CLLocationDirection course = snapshot.signalLost ? simulator.currentHeading : snapshot.location.course;
        LSRoute *route = self.retainedRoute;
        // Taken before the engine stops: the held spot is where Resume route goes on from.
        LSRouteCheckpoint *checkpoint = [self currentCheckpoint] ?: self->_checkpoint;
        NSString *routeID = self->_activeRouteID;
        [PersistenceManager shared].heading = course;
        double accuracy = simulator.isSimulating ? simulator.visitAccuracy : NAN;
        [self applyStaticCoordinate:spot radiusOverride:NAN keepRoute:YES height:simulator.isSimulating ? simulator.height : 0 accuracy:isfinite(accuracy) ? accuracy : 0];
        self.retainedRoute = route;
        if (route && routeID && [checkpoint.routeID isEqualToString:routeID]) {
            self->_activeRouteID = routeID;
            [self saveCheckpoint:checkpoint];
        } else {
            [self forgetPersistedRoute];
        }
    }];
}

- (void)disable {
    [self onMain:^{
        self->_steering = NO;
        self->_pausedForBackground = NO;
        [[LSRouteSimulator shared] stop];
        [PersistenceManager shared].activeRadiusOverride = NAN;
        [[PersistenceManager shared] clearSpoof];
        [self holdAtHeight:0 accuracy:0];
        self.retainedRoute = nil;
        self->_routeRevision++;
        [self forgetPersistedRoute];
        self->_generation++;
        [self publishMode:LSSessionModeOff coordinate:kCLLocationCoordinate2DInvalid heading:0.0];
    }];
}

#pragma mark - By hand (#34)

- (BOOL)isSteering { return _steering; }

- (BOOL)beginSteering {
    __block BOOL began = NO;
    [self onMain:^{
        if ([LSRouteSimulator shared].isSimulating) [self stopAndHold];
        if (self.snapshot.mode != LSSessionModeStatic || !self.snapshot.location) return;
        self->_steering = began = YES;
        self->_steerSpeed = 0;
    }];
    return began;
}

- (void)steerTo:(CLLocationCoordinate2D)coordinate heading:(CLLocationDirection)heading speed:(double)speed {
    [self onMain:^{
        if (!self->_steering || !CLLocationCoordinate2DIsValid(coordinate)) return;
        PersistenceManager *store = [PersistenceManager shared];
        BOOL moves = speed > 0, moved = self.snapshot.mode == LSSessionModeMoving;
        if (moves && !moved) {
            // Whatever belonged to the spot stays behind: a saved place's own wandering, a floor
            // of a garage, a route that had arrived there. One that stopped part-way can resume.
            store.activeRadiusOverride = NAN;
            [self holdAtHeight:0 accuracy:0];
            if (self.retainedRoute && !self.resumeOffer) {
                self.retainedRoute = nil;
                self->_routeRevision++;
                [self forgetPersistedRoute];
                [[LSRouteSimulator shared] stop];
            }
        }
        self->_steerSpeed = moves ? speed : 0;
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (!moves || now - self->_lastCheckpoint >= 5.0) {
            store.heading = heading;
            [store setSpoofCoordinate:coordinate enabled:YES];
            self->_lastCheckpoint = now;
        }
        [self publishMode:moves ? LSSessionModeMoving : LSSessionModeStatic coordinate:coordinate heading:heading];
    }];
}

- (void)endSteering {
    [self onMain:^{
        if (!self->_steering) return;
        // Also when let go in the middle of a step: it holds where it is.
        CLLocation *last = self.snapshot.location;
        if (self.snapshot.mode == LSSessionModeMoving && last) [self steerTo:last.coordinate heading:last.course speed:0];
        self->_steering = NO;
    }];
}

- (void)routeSimulator:(LSRouteSimulator *)simulator didUpdateCoordinate:(CLLocationCoordinate2D)coordinate heading:(CLLocationDirection)heading {
    // Previously the stored point only changed on pause or finish, so a crash or a
    // force quit mid-route restored the route's start. Checkpoint every few seconds.
    if (NSProcessInfo.processInfo.systemUptime - _lastCheckpoint >= 5.0) [self checkpointSimulator];
    [self publishMode:simulator.isPaused ? LSSessionModePaused : LSSessionModeMoving coordinate:coordinate heading:heading];
}

- (void)routeSimulatorDidFinish:(LSRouteSimulator *)simulator {
    [self checkpointSimulator];
    [PersistenceManager shared].simulationWasActive = NO;
    [self publishMode:LSSessionModeStatic coordinate:simulator.currentCoordinate heading:simulator.currentHeading];
}

- (void)applicationDidEnterBackground:(NSNotification *)notification {
    (void)notification;
    [self onMain:^{
        LSRouteSimulator *simulator = [LSRouteSimulator shared];
        if (!simulator.isSimulating || simulator.isPaused) return;
        // Only useful while iOS keeps the host running, e.g. a host with background location.
        if ([PersistenceManager shared].continueInBackground) return;
        [self pause];
        // Remember that the pause was automatic so the route continues on return.
        self->_pausedForBackground = YES;
    }];
}

- (void)applicationWillEnterForeground:(NSNotification *)notification {
    (void)notification;
    [self onMain:^{
        if (!self->_pausedForBackground) return;
        [self resume];
    }];
}

@end
