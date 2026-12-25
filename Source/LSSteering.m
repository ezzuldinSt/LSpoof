#import "LSSteering.h"
#import "LSRealLocation.h"
#import "LSSpeed.h"
#import "LSStick.h"
#import "LSUnits.h"
#import "PersistenceManager.h"
#import "RouteMotion.h"
#import "SessionController.h"
#import <GameController/GameController.h>
#import <dlfcn.h>

NSNotificationName const LSSteeringDidChangeNotification = @"LSSteeringDidChange";

static const NSTimeInterval kLSStickTick = 0.05;
static const NSInteger kLSRestTicks = 10;

// The framework is only loaded once the joystick is used: apps that play without a controller
// need not start looking for one. So its class and constants are looked up by name.
static Class LSControllerClass(void) {
    static Class controllers;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/Frameworks/GameController.framework/GameController", RTLD_LAZY);
        controllers = NSClassFromString(@"GCController");
    });
    return controllers;
}
static NSNotificationName LSControllerNotification(const char *symbol) {
    NSString *const __unsafe_unretained *name = (NSString *const __unsafe_unretained *)dlsym(RTLD_DEFAULT, symbol);
    return name && *name ? *name : @(symbol);
}

@interface LSSteering () {
    LSStickState _state;
}
@property (nonatomic) BOOL isOpen;
@property (nonatomic) BOOL isReady;
@property (nonatomic, copy, nullable) NSString *problem;
@property (nonatomic) double east;
@property (nonatomic) double north;
@property (nonatomic) BOOL touched;
@property (nonatomic) BOOL fromController;
@property (nonatomic, copy, nullable) NSString *controllerName;
@property (nonatomic, strong, nullable) NSArray<GCController *> *controllers;
@property (nonatomic) BOOL fasterDown, slowerDown, keepDown;
// Where a controller's stick was held on purpose. Let go, it springs back through everything in between.
// So only the way it is pushed out counts, or a spot it rests at for half a second.
@property (nonatomic) CGPoint held, candidate;
@property (nonatomic) NSInteger candidateTicks;
@property (nonatomic) double heldPeak;
@property (nonatomic, strong, nullable) LSRealLocation *finder;
@property (nonatomic, strong, nullable) NSTimer *timer;
@property (nonatomic) NSTimeInterval lastTick;
@property (nonatomic) NSTimeInterval lastPublish;
@property (nonatomic) CLLocationCoordinate2D published;
@property (nonatomic) NSUInteger seed;
@end

@implementation LSSteering

+ (instancetype)shared {
    static LSSteering *steering;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ steering = [[self alloc] init]; });
    return steering;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _published = kCLLocationCoordinate2DInvalid;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(sessionChanged:) name:LSSessionDidChangeNotification object:nil];
    }
    return self;
}

- (void)changed { [NSNotificationCenter.defaultCenter postNotificationName:LSSteeringDidChangeNotification object:self]; }

#pragma mark - Opening

- (void)open {
    if (self.isOpen && (self.isReady || self.finder)) return;
    self.isOpen = YES;
    self.isReady = NO;
    self.problem = nil;
    self.east = self.north = 0;
    _keepsGoing = NO;
    self.seed = arc4random();
    if ([LSSessionController.shared beginSteering]) { [self becomeReady]; return; }
    // Nothing is applied, so it starts where the phone really is.
    __weak typeof(self) weakSelf = self;
    self.finder = [[LSRealLocation alloc] init];
    [self changed];
    [self.finder findWithCompletion:^(CLLocation *location, NSString *failure) {
        typeof(self) self = weakSelf;
        if (!self.isOpen || self.isReady) return;
        self.finder = nil;
        LSSessionController *session = LSSessionController.shared;
        // A route that started while it was looking is not to be stopped again.
        if (LSRouteSimulator.shared.isSimulating) { [self close]; return; }
        // Something may have been applied in the meantime, and that wins.
        BOOL began = [session beginSteering] || (location && [session applyStaticCoordinate:location.coordinate] && [session beginSteering]);
        if (began) { [self becomeReady]; return; }
        self.problem = [NSString stringWithFormat:@"%@ Apply a location first, then open the joystick.", failure ?: @"Your real location wasn’t found."];
        [self changed];
    }];
}

- (void)becomeReady {
    CLLocation *location = LSSessionController.shared.snapshot.location;
    self.isReady = YES;
    self.problem = nil;
    [self startFrom:location];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if (LSControllerClass()) {
        [center addObserver:self selector:@selector(controllersChanged:) name:LSControllerNotification("GCControllerDidConnectNotification") object:nil];
        [center addObserver:self selector:@selector(controllersChanged:) name:LSControllerNotification("GCControllerDidDisconnectNotification") object:nil];
    }
    [self controllersChanged:nil];
}

- (void)startFrom:(CLLocation *)location {
    _state = (LSStickState){.latitude = location.coordinate.latitude, .longitude = location.coordinate.longitude, .heading = location.course >= 0 ? location.course : 0};
    self.published = location.coordinate;
}

- (void)close {
    if (!self.isOpen) return;
    [self.finder cancel];
    self.finder = nil;
    BOOL began = self.isReady;
    self.isOpen = self.isReady = NO;
    self.problem = nil;
    [self stopStick];
    [self.timer invalidate];
    self.timer = nil;
    self.controllers = nil;
    self.controllerName = nil;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if (LSControllerClass()) {
        [center removeObserver:self name:LSControllerNotification("GCControllerDidConnectNotification") object:nil];
        [center removeObserver:self name:LSControllerNotification("GCControllerDidDisconnectNotification") object:nil];
    }
    if (began) [LSSessionController.shared endSteering];
    [self changed];
}

- (void)stopStick {
    self.east = self.north = 0;
    self.touched = self.fromController = NO;
    _keepsGoing = NO;
    _state.east = _state.north = 0;
}

// Stands still at once, without rolling to a stop.
- (void)halt {
    BOOL moved = self.isMoving;
    [self stopStick];
    if (moved && self.isReady) [self publish];
    [self updateTimer];
    [self changed];
}

- (void)setSuspended:(BOOL)suspended {
    if (_suspended == suspended) return;
    _suspended = suspended;
    if (suspended) [self halt];
    else [self updateTimer];
}

- (void)appWentAway {
    if (!self.isOpen || (self.keepsGoing && PersistenceManager.shared.continueInBackground)) return;
    [self halt];
}

// The session went on without the joystick, or holds another place now.
- (void)sessionChanged:(NSNotification *)note {
    (void)note;
    if (!self.isOpen) return;
    LSSessionController *session = LSSessionController.shared;
    if (!self.isReady) {
        if (LSRouteSimulator.shared.isSimulating) [self close];
        return;
    }
    if (session.isSteering) return;
    // From a schedule or the picker: the stick stands still and goes on from there.
    if (session.snapshot.mode != LSSessionModeStatic || ![session beginSteering]) { [self close]; return; }
    [self stopStick];
    [self startFrom:session.snapshot.location];
    [self updateTimer];
    [self changed];
}

#pragma mark - Input

- (void)pushEast:(double)east north:(double)north {
    if (!self.isReady || self.suspended) return;
    self.touched = YES;
    self.fromController = NO;
    LSStickShape(&east, &north);
    self.east = east;
    self.north = north;
    [self updateTimer];
    [self changed];
}

- (void)letGo {
    if (!self.touched) return;
    self.touched = NO;
    if (!self.keepsGoing) self.east = self.north = 0;
    [self changed];
}

- (void)setKeepsGoing:(BOOL)keepsGoing {
    if (_keepsGoing == keepsGoing) return;
    _keepsGoing = keepsGoing;
    if (!keepsGoing && !self.touched) self.east = self.north = 0;
    [self changed];
}

- (void)keepGoingEast:(double)east north:(double)north {
    if (!self.isReady || self.suspended) return;
    _keepsGoing = east != 0 || north != 0;
    self.east = east;
    self.north = north;
    [self updateTimer];
    [self changed];
}

- (double)speedKmh { return PersistenceManager.shared.stickSpeedKmh; }
- (void)setSpeedKmh:(double)kmh {
    PersistenceManager.shared.stickSpeedKmh = kmh;
    [self changed];
}
- (BOOL)stepSpeed:(NSInteger)direction {
    double now = self.speedKmh, next = LSNextSpeedKmh(now, direction > 0 ? 1 : -1, LSUsesMiles());
    if (fabs(next - now) < 0.01) return NO;
    self.speedKmh = next;
    return YES;
}
- (double)currentKmh { return LSStickSpeed(&_state) * 3.6; }
- (CLLocationDirection)heading { return _state.heading; }
- (BOOL)isMoving { return LSStickSpeed(&_state) > 0; }
- (NSString *)direction { return @(LSStickDirection(_state.heading)); }

#pragma mark - Game controllers

- (void)controllersChanged:(NSNotification *)note {
    (void)note;
    NSMutableArray<GCController *> *usable = [NSMutableArray array];
    for (GCController *controller in [LSControllerClass() controllers]) if (controller.extendedGamepad || controller.microGamepad) [usable addObject:controller];
    self.controllers = usable;
    GCController *first = usable.firstObject;
    self.controllerName = first ? (first.vendorName.length ? first.vendorName : @"Controller") : nil;
    if (!first && self.fromController) {
        // Its battery died or it was switched off with the stick held out.
        self.fromController = NO;
        if (!self.keepsGoing) self.east = self.north = 0;
    }
    [self updateTimer];
    [self changed];
}

// The values are read on every tick. The handlers of a controller belong to the app, a game
// perhaps, and stay as they are.
- (void)readControllers {
    double east = 0, north = 0;
    BOOL faster = NO, slower = NO, keep = NO;
    for (GCController *controller in self.controllers) {
        GCExtendedGamepad *pad = controller.extendedGamepad;
        GCControllerDirectionPad *stick = pad.leftThumbstick, *cross = pad ? pad.dpad : controller.microGamepad.dpad;
        double x = stick.xAxis.value, y = stick.yAxis.value;
        LSStickShape(&x, &y);
        if (x == 0 && y == 0) {
            x = cross.xAxis.value;
            y = cross.yAxis.value;
            // The cross of a big controller is all or nothing, a small remote's a touch surface.
            LSStickShape(&x, &y);
        }
        if (hypot(x, y) > hypot(east, north)) { east = x; north = y; }
        faster = faster || pad.rightShoulder.isPressed;
        slower = slower || pad.leftShoulder.isPressed;
        keep = keep || (pad ? pad.buttonA.isPressed : controller.microGamepad.buttonA.isPressed);
    }
    if (faster && !self.fasterDown) [self stepSpeed:1];
    if (slower && !self.slowerDown) [self stepSpeed:-1];
    // Pressed with the stick held out it goes on like that; pressed with the stick let go, it stops.
    if (keep && !self.keepDown) self.keepsGoing = east != 0 || north != 0;
    self.fasterDown = faster;
    self.slowerDown = slower;
    self.keepDown = keep;
    if (self.touched) return;
    if (east != 0 || north != 0) {
        double out = hypot(east, north);
        if (!self.fromController) self.heldPeak = 0;
        self.fromController = YES;
        BOOL still = hypot(east - self.candidate.x, north - self.candidate.y) < 0.12;
        self.candidateTicks = still ? self.candidateTicks + 1 : 1;
        if (!still) self.candidate = CGPointMake(east, north);
        if (self.candidateTicks >= kLSRestTicks) self.heldPeak = out;
        self.heldPeak = MAX(self.heldPeak, out);
        if (out >= 0.9 * self.heldPeak) self.held = CGPointMake(east, north);
        self.east = east;
        self.north = north;
    } else if (self.fromController) {
        self.fromController = NO;
        self.east = self.keepsGoing ? self.held.x : 0;
        self.north = self.keepsGoing ? self.held.y : 0;
    }
}

#pragma mark - Moving

- (void)updateTimer {
    BOOL needed = self.isReady && !self.suspended && (self.east != 0 || self.north != 0 || self.isMoving || self.controllers.count);
    if (!needed) { [self.timer invalidate]; self.timer = nil; return; }
    if (self.timer) return;
    self.lastTick = NSProcessInfo.processInfo.systemUptime;
    self.timer = [NSTimer timerWithTimeInterval:kLSStickTick target:self selector:@selector(tick) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
}

- (void)tick {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime, elapsed = MIN(0.5, MAX(0, now - self.lastTick));
    self.lastTick = now;
    double east = self.east, north = self.north;
    if (self.controllers.count) [self readControllers];
    BOOL pushed = self.east != east || self.north != north, wasMoving = self.isMoving;
    double kmh = self.speedKmh;
    LSMotionParams physics = {0};
    LSMotionApplyPhysics(&physics, LSMotionKindForKmh(kmh), 1);
    // A little quicker than on a route, as the thumb waits for it.
    LSStickParams params = {.fastest = kmh / 3.6, .acceleration = physics.acceleration * 1.5, .deceleration = physics.deceleration * 1.5,
                            .variation = LSMotionVariationForLevel((int)PersistenceManager.shared.speedVariation), .seed = (unsigned)self.seed};
    if (self.east != 0 || self.north != 0 || wasMoving) LSStickStep(&_state, &params, self.east, self.north, elapsed);
    BOOL moving = self.isMoving;
    if (moving != wasMoving || (moving && now - self.lastPublish >= 0.095)) {
        self.lastPublish = now;
        [self publish];
        [self changed];
    } else if (pushed) {
        [self changed];
    }
    [self updateTimer];
}

- (void)publish {
    CLLocationCoordinate2D coordinate = CLLocationCoordinate2DMake(_state.latitude, _state.longitude);
    self.published = coordinate;
    [LSSessionController.shared steerTo:coordinate heading:_state.heading speed:LSStickSpeed(&_state)];
}
@end
