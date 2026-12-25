#import "LSRealLocation.h"
#import "LocationSpoofer.h"

// A fix this good ends the wait; otherwise the best one so far is used when time is up.
static const CLLocationAccuracy kLSGoodAccuracy = 65.0;
static const NSTimeInterval kLSRecentFix = 30.0, kLSFindTimeout = 10.0;

@interface LSRealLocation () <CLLocationManagerDelegate>
@property (nonatomic, strong, nullable) CLLocationManager *manager;
@property (nonatomic, strong, nullable) CLLocation *best;
@property (nonatomic, copy, nullable) void (^completion)(CLLocation *, NSString *);
@property (nonatomic) NSUInteger request;
@end

@implementation LSRealLocation

// Marked before anything else, so the hooks leave it alone and it reports the real position.
static CLLocationManager *LSRealManager(void) {
    CLLocationManager *manager = [[CLLocationManager alloc] init];
    LSMarkLibraryLocationManager(manager);
    return manager;
}

static BOOL LSAccessGranted(CLLocationManager *manager) {
    CLAuthorizationStatus status = manager.authorizationStatus;
    return status == kCLAuthorizationStatusAuthorizedAlways || status == kCLAuthorizationStatusAuthorizedWhenInUse;
}

static BOOL LSUsableFix(CLLocation *location) {
    return location && location.horizontalAccuracy >= 0 && CLLocationCoordinate2DIsValid(location.coordinate);
}

+ (BOOL)hasAccess { return LSAccessGranted(LSRealManager()); }
+ (BOOL)isApproximate { return LSRealManager().accuracyAuthorization == CLAccuracyAuthorizationReducedAccuracy; }

// Waiting for a better position is pointless when iOS only gives out rough ones.
static BOOL LSGoodFix(CLLocation *location, CLLocationManager *manager) {
    return manager.accuracyAuthorization == CLAccuracyAuthorizationReducedAccuracy || location.horizontalAccuracy <= kLSGoodAccuracy;
}

- (void)dealloc { [_manager stopUpdatingLocation]; }

- (void)findWithCompletion:(void (^)(CLLocation *, NSString *))completion {
    [self cancel];
    NSUInteger request = ++self.request;
    self.completion = completion;
    self.best = nil;
    self.manager = LSRealManager();
    if (!LSAccessGranted(self.manager)) { [self finish:nil failure:@"This app has no location access."]; return; }
    CLLocation *known = self.manager.location;
    if (LSUsableFix(known) && LSGoodFix(known, self.manager) && -known.timestamp.timeIntervalSinceNow < kLSRecentFix) {
        [self finish:known failure:nil];
        return;
    }
    self.manager.delegate = self;
    self.manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters;
    __weak typeof(self) weakSelf = self;
    // Asking on the main thread can block it.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL enabled = CLLocationManager.locationServicesEnabled;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self || request != self.request || !self.completion) return;
            if (enabled) [self.manager startUpdatingLocation];
            else [self finish:nil failure:@"Location Services are off."];
        });
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kLSFindTimeout * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (!self || request != self.request || !self.completion) return;
        [self finish:self.best failure:self.best ? nil : @"No position yet. Try again near a window or outdoors."];
    });
}

- (void)cancel {
    self.request++;
    self.completion = nil;
    [self.manager stopUpdatingLocation];
    self.manager.delegate = nil;
    self.manager = nil;
}

- (void)finish:(CLLocation *)location failure:(NSString *)failure {
    void (^completion)(CLLocation *, NSString *) = self.completion;
    [self cancel];
    if (completion) completion(location, failure);
}

- (void)locationManager:(CLLocationManager *)manager didUpdateLocations:(NSArray<CLLocation *> *)locations {
    CLLocation *location = locations.lastObject;
    if (manager != self.manager || !LSUsableFix(location) || -location.timestamp.timeIntervalSinceNow > kLSRecentFix) return;
    if (!self.best || location.horizontalAccuracy <= self.best.horizontalAccuracy) self.best = location;
    if (LSGoodFix(location, manager)) [self finish:location failure:nil];
}

- (void)locationManager:(CLLocationManager *)manager didFailWithError:(NSError *)error {
    if (manager != self.manager) return;
    // Anything else (no fix yet, say) can still turn into a position before time is up.
    if ([error.domain isEqualToString:kCLErrorDomain] && error.code == kCLErrorDenied) [self finish:nil failure:@"This app has no location access."];
}
@end
