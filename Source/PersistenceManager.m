#import "PersistenceManager.h"
#import <os/lock.h>

// Plaintext NSUserDefaults in the host sandbox; readable by the host process and device backups.
static NSString * const kSuiteName = @"com.locationspoofer.dylib";
static NSString * const kKeyEnabled = @"spoof_enabled";
static NSString * const kKeyLatitude = @"spoof_latitude";
static NSString * const kKeyLongitude = @"spoof_longitude";
static NSString * const kKeySimulationWasActive = @"LSSimulationWasActive";
static NSString * const kKeyAltitude = @"LSAltitude";
static NSString * const kKeyHeading = @"LSHeading";
static NSString * const kKeyFluctuationEnabled = @"LSFluctuationEnabled";
static NSString * const kKeyFluctuationRadius = @"LSFluctuationRadius";
static NSString * const kKeyKeepLastSpoof = @"LSKeepLastSpoof";
static NSString * const kKeyShowRealLocation = @"LSShowRealLocation";
static NSString * const kKeyFloatingButton = @"LSShowFloatingButton";
static NSString * const kKeyRecentLocations = @"LSRecentLocations";
static NSString * const kKeySmoothMotion = @"LSSmoothMotion";
static NSString * const kKeyAccelerationProfile = @"LSAccelerationProfile";
static NSString * const kKeyStopDwell = @"LSStopDwell";
static NSString * const kKeyContinueInBackground = @"LSContinueInBackground";
static NSString * const kKeySpeedVariation = @"LSSpeedVariation";
static NSString * const kKeyUnitPreference = @"LSUnitPreference";
static NSString * const kKeyRoadLimits = @"LSRoadLimits";
static NSString * const kKeyRoadLights = @"LSRoadLights";
static NSString * const kKeyRoadTunnels = @"LSRoadTunnels";
static NSString * const kKeyRoadTraffic = @"LSRoadTraffic";
static NSString * const kKeyRoadLimitFactor = @"LSRoadLimitFactor";
static NSString * const kKeyRoadLookupAllowed = @"LSRoadLookupAllowed";
static NSString * const kKeyBuildingLookupAllowed = @"LSBuildingLookupAllowed";
static NSString * const kKeyHeldHeight = @"LSHeldHeight";
static NSString * const kKeyStickSpeed = @"LSStickSpeed";
static NSString * const kKeyHeldAccuracy = @"LSHeldAccuracy";
static NSString * const kKeyActiveRadius = @"LSActiveRadius";
static NSString * const kKeyRouteCheckpoint = @"LSRouteCheckpoint";
static NSString * const kRecentLatitudeKey = @"LSRecentLat";
static NSString * const kRecentLongitudeKey = @"LSRecentLon";
static NSString * const kRecentNameKey = @"LSRecentName";
static NSString * const kRecentDateKey = @"LSRecentDate";
static const NSUInteger kLSMaxRecentLocations = 5;

@interface PersistenceManager () {
    os_unfair_lock _lock;
}
@property (nonatomic, strong) NSUserDefaults *defaults;
@property (nonatomic, assign) BOOL cachedEnabled;
@property (nonatomic, assign) CLLocationCoordinate2D cachedCoordinate;
@property (nonatomic, assign) BOOL hasCachedCoordinate;
@property (nonatomic, assign) BOOL cachedSimulationWasActive;
@property (nonatomic, assign) double cachedAltitude;
@property (nonatomic, assign) CLLocationDirection cachedHeading;
@property (nonatomic, assign) BOOL cachedFluctuationEnabled;
@property (nonatomic, assign) double cachedFluctuationRadius;
@property (nonatomic, assign) BOOL cachedKeepLastSpoof;
@property (nonatomic, assign) BOOL cachedShowRealLocation;
@property (nonatomic, assign) BOOL cachedFloatingButton;
@property (nonatomic, assign) BOOL cachedSmoothMotion;
@property (nonatomic, assign) NSInteger cachedAccelerationProfile;
@property (nonatomic, assign) double cachedStopDwell;
@property (nonatomic, assign) BOOL cachedContinueInBackground;
@property (nonatomic, assign) NSInteger cachedSpeedVariation;
@property (nonatomic, assign) NSInteger cachedUnitPreference;
@property (nonatomic, assign) double cachedActiveRadius;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *cachedRecents;
@property (nonatomic, assign) BOOL recentsLoaded;
@property (nonatomic, strong) dispatch_queue_t routeQueue;
@property (nonatomic, strong) NSURL *activeRouteURL;
@end

@implementation PersistenceManager

@dynamic simulationWasActive, altitude, heading, fluctuationEnabled, fluctuationRadius, keepLastSpoof, showRealLocation, showFloatingButton,
    smoothMotion, accelerationProfile, stopDwell, continueInBackground, activeRadiusOverride,
    speedVariation, unitPreference, roadLimits, roadLights, roadTunnels, roadTraffic, roadLimitFactor, roadLookupAllowed, buildingLookupAllowed, heldHeight, heldAccuracy, stickSpeedKmh;

+ (instancetype)shared {
    static PersistenceManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[PersistenceManager alloc] initPrivate];
    });
    return instance;
}

- (instancetype)initPrivate {
    self = [super init];
    if (self) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _defaults = [[NSUserDefaults alloc] initWithSuiteName:kSuiteName];
        _cachedEnabled = NO;
        _cachedCoordinate = kCLLocationCoordinate2DInvalid;
        _hasCachedCoordinate = NO;
        _cachedAltitude = 0.0;
        _cachedHeading = 0.0;
        _cachedFluctuationEnabled = NO;
        _cachedFluctuationRadius = 50.0;
        _cachedKeepLastSpoof = NO;
        _cachedShowRealLocation = NO;
        _cachedFloatingButton = YES;
        _cachedAccelerationProfile = 1;
        _cachedActiveRadius = NAN;
        _cachedRecents = [NSMutableArray array];
        _routeQueue = dispatch_queue_create("com.locationspoofer.active-route", DISPATCH_QUEUE_SERIAL);
        NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject ?: NSTemporaryDirectory();
        _activeRouteURL = [NSURL fileURLWithPath:[[support stringByAppendingPathComponent:@"LSpoof"] stringByAppendingPathComponent:@"ActiveRoute.json"]];
    }
    return self;
}

+ (void)loadEarly {
    PersistenceManager *manager = [PersistenceManager shared];
    [manager reloadFromDefaults];
}

- (void)reloadRecentsLocked {
    if (self.recentsLoaded) return;
    id stored = [self.defaults objectForKey:kKeyRecentLocations];
    if ([stored isKindOfClass:NSArray.class]) {
        NSISO8601DateFormatter *formatter = [[NSISO8601DateFormatter alloc] init];
        for (id entry in stored) {
            if (![entry isKindOfClass:NSDictionary.class]) continue;
            id lat = entry[kRecentLatitudeKey], lon = entry[kRecentLongitudeKey];
            id rawName = entry[kRecentNameKey], date = entry[kRecentDateKey];
            if (![lat isKindOfClass:NSNumber.class] || ![lon isKindOfClass:NSNumber.class] ||
                ![rawName isKindOfClass:NSString.class] || ![date isKindOfClass:NSString.class] ||
                ![self isValidLatitude:[lat doubleValue] longitude:[lon doubleValue]] ||
                [date length] > 64 || ![formatter dateFromString:date]) continue;
            NSString *name = [rawName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (!name.length || name.length > 120) continue;
            BOOL duplicate = NO;
            for (NSDictionary *existing in self.cachedRecents) {
                if (fabs([existing[kRecentLatitudeKey] doubleValue] - [lat doubleValue]) < 0.000001 &&
                    fabs([existing[kRecentLongitudeKey] doubleValue] - [lon doubleValue]) < 0.000001) duplicate = YES;
            }
            if (duplicate) continue;
            [self.cachedRecents addObject:@{kRecentLatitudeKey:lat, kRecentLongitudeKey:lon, kRecentNameKey:name, kRecentDateKey:date}];
            if (self.cachedRecents.count == kLSMaxRecentLocations) break;
        }
    }
    self.recentsLoaded = YES;
}

- (double)storedNumber:(NSString *)key fallback:(double)fallback {
    id value = [self.defaults objectForKey:key];
    return [value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]) ? [value doubleValue] : fallback;
}

- (BOOL)storedBool:(NSString *)key fallback:(BOOL)fallback {
    id value = [self.defaults objectForKey:key];
    return [value isKindOfClass:NSNumber.class] ? [value boolValue] : fallback;
}

- (void)reloadFromDefaults {
    os_unfair_lock_lock(&_lock);
    self.cachedEnabled = [self storedBool:kKeyEnabled fallback:NO];
    self.cachedSimulationWasActive = [self storedBool:kKeySimulationWasActive fallback:NO];
    self.cachedAltitude = [self storedNumber:kKeyAltitude fallback:0];
    self.cachedHeading = [self storedNumber:kKeyHeading fallback:0];
    self.cachedFluctuationEnabled = [self storedBool:kKeyFluctuationEnabled fallback:NO];
    self.cachedFluctuationRadius = [self storedNumber:kKeyFluctuationRadius fallback:50];
    self.cachedKeepLastSpoof = [self storedBool:kKeyKeepLastSpoof fallback:NO];
    self.cachedShowRealLocation = [self storedBool:kKeyShowRealLocation fallback:NO];
    self.cachedFloatingButton = [self storedBool:kKeyFloatingButton fallback:YES];
    self.cachedSmoothMotion = [self storedBool:kKeySmoothMotion fallback:NO];
    double profile = [self storedNumber:kKeyAccelerationProfile fallback:1];
    self.cachedAccelerationProfile = profile >= 0 && profile <= 2 ? (NSInteger)profile : 1;
    double dwell = [self storedNumber:kKeyStopDwell fallback:0];
    self.cachedStopDwell = dwell >= 0 && dwell <= 3600 ? dwell : 0;
    self.cachedContinueInBackground = [self storedBool:kKeyContinueInBackground fallback:NO];
    double variation = [self storedNumber:kKeySpeedVariation fallback:0];
    self.cachedSpeedVariation = variation >= 0 && variation <= 5 ? (NSInteger)variation : 0;
    double units = [self storedNumber:kKeyUnitPreference fallback:0];
    self.cachedUnitPreference = units >= 0 && units <= 2 ? (NSInteger)units : 0;
    double radius = [self storedNumber:kKeyActiveRadius fallback:NAN];
    self.cachedActiveRadius = radius >= 0 && radius <= 1000 ? radius : NAN;
    if (self.cachedAltitude < -500 || self.cachedAltitude > 10000) self.cachedAltitude = 0;
    if (!isfinite(self.cachedAltitude)) self.cachedAltitude = 0.0;
    if (!isfinite(self.cachedHeading)) self.cachedHeading = 0.0;
    self.cachedHeading = fmod(fmod(self.cachedHeading, 360.0) + 360.0, 360.0);
    if (!isfinite(self.cachedFluctuationRadius) || self.cachedFluctuationRadius < 1.0 || self.cachedFluctuationRadius > 1000.0) {
        self.cachedFluctuationRadius = 50.0;
    }

    id storedLatitude = [self.defaults objectForKey:kKeyLatitude];
    id storedLongitude = [self.defaults objectForKey:kKeyLongitude];
    if ([storedLatitude isKindOfClass:NSNumber.class] && [storedLongitude isKindOfClass:NSNumber.class]) {
        CLLocationDegrees latitude = [storedLatitude doubleValue];
        CLLocationDegrees longitude = [storedLongitude doubleValue];
        if ([self isValidLatitude:latitude longitude:longitude]) {
            self.cachedCoordinate = CLLocationCoordinate2DMake(latitude, longitude);
            self.hasCachedCoordinate = YES;
        } else {
            self.cachedCoordinate = kCLLocationCoordinate2DInvalid;
            self.hasCachedCoordinate = NO;
        }
    } else {
        self.cachedCoordinate = kCLLocationCoordinate2DInvalid;
        self.hasCachedCoordinate = NO;
    }

    self.recentsLoaded = NO;
    [self.cachedRecents removeAllObjects];
    [self reloadRecentsLocked];
    os_unfair_lock_unlock(&_lock);
}

- (BOOL)isValidLatitude:(CLLocationDegrees)latitude longitude:(CLLocationDegrees)longitude {
    return isfinite(latitude) && isfinite(longitude) && latitude >= -90.0 && latitude <= 90.0 &&
           longitude >= -180.0 && longitude <= 180.0;
}

- (BOOL)isSpoofingEnabled {
    os_unfair_lock_lock(&_lock);
    BOOL enabled = self.cachedEnabled && self.hasCachedCoordinate;
    os_unfair_lock_unlock(&_lock);
    return enabled;
}

- (CLLocationCoordinate2D)spoofCoordinate {
    os_unfair_lock_lock(&_lock);
    if (self.hasCachedCoordinate) {
        CLLocationCoordinate2D coord = self.cachedCoordinate;
        os_unfair_lock_unlock(&_lock);
        return coord;
    }
    os_unfair_lock_unlock(&_lock);
    return CLLocationCoordinate2DMake(37.7749, -122.4194);
}

- (BOOL)hasStoredCoordinate {
    os_unfair_lock_lock(&_lock);
    BOOL stored = self.hasCachedCoordinate;
    os_unfair_lock_unlock(&_lock);
    return stored;
}

- (BOOL)simulationWasActive {
    os_unfair_lock_lock(&_lock);
    BOOL active = self.cachedSimulationWasActive;
    os_unfair_lock_unlock(&_lock);
    return active;
}

- (void)setSimulationWasActive:(BOOL)simulationWasActive {
    os_unfair_lock_lock(&_lock);
    self.cachedSimulationWasActive = simulationWasActive;
    os_unfair_lock_unlock(&_lock);
    [self.defaults setBool:simulationWasActive forKey:kKeySimulationWasActive];
}

- (double)altitude {
    os_unfair_lock_lock(&_lock);
    double alt = self.cachedAltitude;
    os_unfair_lock_unlock(&_lock);
    return alt;
}

- (void)setAltitude:(double)altitude {
    if (!isfinite(altitude) || altitude < -500 || altitude > 10000) return;
    os_unfair_lock_lock(&_lock);
    self.cachedAltitude = altitude;
    os_unfair_lock_unlock(&_lock);
    [self.defaults setDouble:altitude forKey:kKeyAltitude];
}

- (CLLocationDirection)heading {
    os_unfair_lock_lock(&_lock);
    CLLocationDirection hdg = self.cachedHeading;
    os_unfair_lock_unlock(&_lock);
    return hdg;
}

- (void)setHeading:(CLLocationDirection)heading {
    if (!isfinite(heading)) return;
    heading = fmod(fmod(heading, 360.0) + 360.0, 360.0);
    os_unfair_lock_lock(&_lock);
    self.cachedHeading = heading;
    os_unfair_lock_unlock(&_lock);
    [self.defaults setDouble:heading forKey:kKeyHeading];
}

- (BOOL)fluctuationEnabled {
    os_unfair_lock_lock(&_lock);
    BOOL enabled = self.cachedFluctuationEnabled;
    os_unfair_lock_unlock(&_lock);
    return enabled;
}

- (void)setFluctuationEnabled:(BOOL)fluctuationEnabled {
    os_unfair_lock_lock(&_lock);
    self.cachedFluctuationEnabled = fluctuationEnabled;
    os_unfair_lock_unlock(&_lock);
    [self.defaults setBool:fluctuationEnabled forKey:kKeyFluctuationEnabled];
}

- (double)fluctuationRadius {
    os_unfair_lock_lock(&_lock);
    double radius = self.cachedFluctuationRadius;
    os_unfair_lock_unlock(&_lock);
    return radius > 0.0 ? radius : 50.0;
}

- (void)setFluctuationRadius:(double)fluctuationRadius {
    if (!isfinite(fluctuationRadius) || fluctuationRadius < 1.0 || fluctuationRadius > 1000.0) return;
    os_unfair_lock_lock(&_lock);
    self.cachedFluctuationRadius = fluctuationRadius;
    os_unfair_lock_unlock(&_lock);
    [self.defaults setDouble:fluctuationRadius forKey:kKeyFluctuationRadius];
}

- (BOOL)keepLastSpoof {
    os_unfair_lock_lock(&_lock);
    BOOL keep = self.cachedKeepLastSpoof;
    os_unfair_lock_unlock(&_lock);
    return keep;
}

- (void)setKeepLastSpoof:(BOOL)keepLastSpoof {
    os_unfair_lock_lock(&_lock);
    self.cachedKeepLastSpoof = keepLastSpoof;
    os_unfair_lock_unlock(&_lock);
    [self.defaults setBool:keepLastSpoof forKey:kKeyKeepLastSpoof];
}

- (BOOL)showRealLocation {
    os_unfair_lock_lock(&_lock);
    BOOL show = self.cachedShowRealLocation;
    os_unfair_lock_unlock(&_lock);
    return show;
}

- (void)setShowRealLocation:(BOOL)showRealLocation {
    os_unfair_lock_lock(&_lock);
    self.cachedShowRealLocation = showRealLocation;
    os_unfair_lock_unlock(&_lock);
    [self.defaults setBool:showRealLocation forKey:kKeyShowRealLocation];
}

- (NSArray<NSDictionary *> *)recentLocations {
    os_unfair_lock_lock(&_lock);
    [self reloadRecentsLocked];
    NSArray *recents = [self.cachedRecents copy];
    os_unfair_lock_unlock(&_lock);
    return recents;
}

- (void)recordRecentCoordinate:(CLLocationCoordinate2D)coordinate name:(NSString *)name {
    if (![self isValidLatitude:coordinate.latitude longitude:coordinate.longitude]) return;
    NSString *validName = [name isKindOfClass:NSString.class] ? [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
    if (!validName.length) validName = @"Selected location";
    if (validName.length > 120) validName = [validName substringToIndex:120];
    os_unfair_lock_lock(&_lock);
    [self reloadRecentsLocked];
    NSIndexSet *duplicates = [self.cachedRecents indexesOfObjectsPassingTest:^BOOL(NSDictionary *entry, __unused NSUInteger index, __unused BOOL *stop) {
        return fabs([entry[kRecentLatitudeKey] doubleValue] - coordinate.latitude) < 0.000001 &&
            fabs([entry[kRecentLongitudeKey] doubleValue] - coordinate.longitude) < 0.000001;
    }];
    [self.cachedRecents removeObjectsAtIndexes:duplicates];
    NSISO8601DateFormatter *formatter = [[NSISO8601DateFormatter alloc] init];
    NSDictionary *entry = @{kRecentLatitudeKey:@(coordinate.latitude), kRecentLongitudeKey:@(coordinate.longitude),
                            kRecentNameKey:validName, kRecentDateKey:[formatter stringFromDate:NSDate.date]};
    [self.cachedRecents insertObject:entry atIndex:0];
    while (self.cachedRecents.count > kLSMaxRecentLocations) [self.cachedRecents removeLastObject];
    NSArray *payload = [self.cachedRecents copy];
    os_unfair_lock_unlock(&_lock);
    [self.defaults setObject:payload forKey:kKeyRecentLocations];
}

- (void)clearRecentLocations {
    os_unfair_lock_lock(&_lock);
    [self.cachedRecents removeAllObjects];
    self.recentsLoaded = YES;
    os_unfair_lock_unlock(&_lock);
    [self.defaults removeObjectForKey:kKeyRecentLocations];
}

- (BOOL)showFloatingButton {
    os_unfair_lock_lock(&_lock);
    BOOL show = self.cachedFloatingButton;
    os_unfair_lock_unlock(&_lock);
    return show;
}
- (void)setShowFloatingButton:(BOOL)show {
    os_unfair_lock_lock(&_lock);
    self.cachedFloatingButton = show;
    os_unfair_lock_unlock(&_lock);
    [self.defaults setBool:show forKey:kKeyFloatingButton];
}

- (BOOL)smoothMotion {
    os_unfair_lock_lock(&_lock);
    BOOL value = self.cachedSmoothMotion;
    os_unfair_lock_unlock(&_lock);
    return value;
}
- (void)setSmoothMotion:(BOOL)smoothMotion {
    os_unfair_lock_lock(&_lock);
    self.cachedSmoothMotion = smoothMotion;
    os_unfair_lock_unlock(&_lock);
    [self.defaults setBool:smoothMotion forKey:kKeySmoothMotion];
}
- (NSInteger)accelerationProfile {
    os_unfair_lock_lock(&_lock);
    NSInteger value = self.cachedAccelerationProfile;
    os_unfair_lock_unlock(&_lock);
    return value;
}
- (void)setAccelerationProfile:(NSInteger)accelerationProfile {
    if (accelerationProfile < 0 || accelerationProfile > 2) return;
    os_unfair_lock_lock(&_lock);
    self.cachedAccelerationProfile = accelerationProfile;
    os_unfair_lock_unlock(&_lock);
    [self.defaults setInteger:accelerationProfile forKey:kKeyAccelerationProfile];
}
- (double)stopDwell {
    os_unfair_lock_lock(&_lock);
    double value = self.cachedStopDwell;
    os_unfair_lock_unlock(&_lock);
    return value;
}
- (void)setStopDwell:(double)stopDwell {
    if (!isfinite(stopDwell) || stopDwell < 0 || stopDwell > 3600) return;
    os_unfair_lock_lock(&_lock);
    self.cachedStopDwell = stopDwell;
    os_unfair_lock_unlock(&_lock);
    [self.defaults setDouble:stopDwell forKey:kKeyStopDwell];
}
- (NSInteger)speedVariation {
    os_unfair_lock_lock(&_lock);
    NSInteger value = self.cachedSpeedVariation;
    os_unfair_lock_unlock(&_lock);
    return value;
}
- (void)setSpeedVariation:(NSInteger)speedVariation {
    if (speedVariation < 0 || speedVariation > 5) return;
    os_unfair_lock_lock(&_lock);
    self.cachedSpeedVariation = speedVariation;
    os_unfair_lock_unlock(&_lock);
    [self.defaults setInteger:speedVariation forKey:kKeySpeedVariation];
}
// Only the picker, on the main thread, reads these, so they need no cached copy.
- (BOOL)roadLimits { return [self storedBool:kKeyRoadLimits fallback:NO]; }
- (void)setRoadLimits:(BOOL)on { [self.defaults setBool:on forKey:kKeyRoadLimits]; }
- (BOOL)roadLights { return [self storedBool:kKeyRoadLights fallback:NO]; }
- (void)setRoadLights:(BOOL)on { [self.defaults setBool:on forKey:kKeyRoadLights]; }
- (BOOL)roadTunnels { return [self storedBool:kKeyRoadTunnels fallback:NO]; }
- (void)setRoadTunnels:(BOOL)on { [self.defaults setBool:on forKey:kKeyRoadTunnels]; }
- (BOOL)roadTraffic { return [self storedBool:kKeyRoadTraffic fallback:NO]; }
- (void)setRoadTraffic:(BOOL)on { [self.defaults setBool:on forKey:kKeyRoadTraffic]; }
- (double)roadLimitFactor {
    double factor = [self storedNumber:kKeyRoadLimitFactor fallback:1];
    return factor >= 0.5 && factor <= 1.5 ? factor : 1;
}
- (void)setRoadLimitFactor:(double)factor {
    if (isfinite(factor) && factor >= 0.5 && factor <= 1.5) [self.defaults setDouble:factor forKey:kKeyRoadLimitFactor];
}
- (BOOL)roadLookupAllowed { return [self storedBool:kKeyRoadLookupAllowed fallback:NO]; }
- (void)setRoadLookupAllowed:(BOOL)allowed { [self.defaults setBool:allowed forKey:kKeyRoadLookupAllowed]; }
- (BOOL)buildingLookupAllowed { return [self storedBool:kKeyBuildingLookupAllowed fallback:NO]; }
- (void)setBuildingLookupAllowed:(BOOL)allowed { [self.defaults setBool:allowed forKey:kKeyBuildingLookupAllowed]; }
- (double)heldHeight { return [self storedNumber:kKeyHeldHeight fallback:0]; }
- (void)setHeldHeight:(double)height {
    if (isfinite(height) && fabs(height) > 0.01 && fabs(height) < 200) [self.defaults setDouble:height forKey:kKeyHeldHeight];
    else [self.defaults removeObjectForKey:kKeyHeldHeight];
}
- (double)heldAccuracy { return [self storedNumber:kKeyHeldAccuracy fallback:0]; }
- (void)setHeldAccuracy:(double)accuracy {
    if (isfinite(accuracy) && accuracy > 0 && accuracy < 1000) [self.defaults setDouble:accuracy forKey:kKeyHeldAccuracy];
    else [self.defaults removeObjectForKey:kKeyHeldAccuracy];
}
- (double)stickSpeedKmh {
    double kmh = [self storedNumber:kKeyStickSpeed fallback:5];
    return kmh >= 1 && kmh <= 500 ? kmh : 5;
}
- (void)setStickSpeedKmh:(double)kmh {
    if (isfinite(kmh) && kmh >= 1 && kmh <= 500) [self.defaults setDouble:kmh forKey:kKeyStickSpeed];
}
- (BOOL)speedVariationWasChosen { return [self.defaults objectForKey:kKeySpeedVariation] != nil; }
- (NSInteger)unitPreference {
    os_unfair_lock_lock(&_lock);
    NSInteger value = self.cachedUnitPreference;
    os_unfair_lock_unlock(&_lock);
    return value;
}
- (void)setUnitPreference:(NSInteger)unitPreference {
    if (unitPreference < 0 || unitPreference > 2) return;
    os_unfair_lock_lock(&_lock);
    self.cachedUnitPreference = unitPreference;
    os_unfair_lock_unlock(&_lock);
    [self.defaults setInteger:unitPreference forKey:kKeyUnitPreference];
}
- (BOOL)continueInBackground {
    os_unfair_lock_lock(&_lock);
    BOOL value = self.cachedContinueInBackground;
    os_unfair_lock_unlock(&_lock);
    return value;
}
- (void)setContinueInBackground:(BOOL)continueInBackground {
    os_unfair_lock_lock(&_lock);
    self.cachedContinueInBackground = continueInBackground;
    os_unfair_lock_unlock(&_lock);
    [self.defaults setBool:continueInBackground forKey:kKeyContinueInBackground];
}
- (double)activeRadiusOverride {
    os_unfair_lock_lock(&_lock);
    double value = self.cachedActiveRadius;
    os_unfair_lock_unlock(&_lock);
    return value;
}
- (void)setActiveRadiusOverride:(double)radius {
    BOOL valid = isfinite(radius) && radius >= 0 && radius <= 1000;
    os_unfair_lock_lock(&_lock);
    self.cachedActiveRadius = valid ? radius : NAN;
    os_unfair_lock_unlock(&_lock);
    if (valid) [self.defaults setDouble:radius forKey:kKeyActiveRadius];
    else [self.defaults removeObjectForKey:kKeyActiveRadius];
}

- (void)replaceRecentLocations:(NSArray<NSDictionary *> *)entries {
    if (![entries isKindOfClass:NSArray.class]) return;
    os_unfair_lock_lock(&_lock);
    [self.cachedRecents removeAllObjects];
    self.recentsLoaded = YES;
    os_unfair_lock_unlock(&_lock);
    [self.defaults setObject:entries forKey:kKeyRecentLocations];
    // Reload through the same validation as a launch would use.
    os_unfair_lock_lock(&_lock);
    self.recentsLoaded = NO;
    [self reloadRecentsLocked];
    NSArray *payload = [self.cachedRecents copy];
    os_unfair_lock_unlock(&_lock);
    [self.defaults setObject:payload forKey:kKeyRecentLocations];
}

- (NSDictionary *)routeCheckpoint {
    id value = [self.defaults objectForKey:kKeyRouteCheckpoint];
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

- (void)setRouteCheckpoint:(NSDictionary *)checkpoint {
    if ([checkpoint isKindOfClass:NSDictionary.class]) [self.defaults setObject:checkpoint forKey:kKeyRouteCheckpoint];
    else [self.defaults removeObjectForKey:kKeyRouteCheckpoint];
}

- (void)storeActiveRoute:(NSDictionary *)archive {
    NSURL *url = self.activeRouteURL;
    NSDictionary *payload = [archive isKindOfClass:NSDictionary.class] ? [archive copy] : nil;
    dispatch_async(self.routeQueue, ^{
        NSFileManager *files = NSFileManager.defaultManager;
        NSData *data = payload ? [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL] : nil;
        if (!data) { [files removeItemAtURL:url error:NULL]; return; }
        [files createDirectoryAtURL:[url URLByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];
        // Readable after the first unlock, like the defaults, so a relaunch in the background can use it.
        [data writeToURL:url options:NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication error:NULL];
    });
}

- (NSDictionary *)loadActiveRoute {
    __block NSData *data = nil;
    NSURL *url = self.activeRouteURL;
    dispatch_sync(self.routeQueue, ^{
        NSNumber *size = nil;
        [url getResourceValue:&size forKey:NSURLFileSizeKey error:NULL];
        // A route is at most 50,000 points, about 1 MB of text.
        if (size && size.unsignedLongLongValue <= 8 * 1024 * 1024) data = [NSData dataWithContentsOfURL:url];
    });
    id object = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    return [object isKindOfClass:NSDictionary.class] ? object : nil;
}

- (void)clearActiveRoute {
    self.routeCheckpoint = nil;
    [self storeActiveRoute:nil];
}

- (BOOL)setSpoofCoordinate:(CLLocationCoordinate2D)coordinate enabled:(BOOL)enabled {
    if (![self isValidLatitude:coordinate.latitude longitude:coordinate.longitude]) {
        return NO;
    }

    os_unfair_lock_lock(&_lock);
    self.cachedCoordinate = coordinate;
    self.hasCachedCoordinate = YES;
    self.cachedEnabled = enabled;
    double altitude = self.cachedAltitude, heading = self.cachedHeading, radius = self.cachedFluctuationRadius;
    BOOL fluctuation = self.cachedFluctuationEnabled;
    os_unfair_lock_unlock(&_lock);

    // NSUserDefaults can post change notifications synchronously; never write while
    // holding the non-recursive cache lock.
    [self.defaults setDouble:coordinate.latitude forKey:kKeyLatitude];
    [self.defaults setDouble:coordinate.longitude forKey:kKeyLongitude];
    [self.defaults setBool:enabled forKey:kKeyEnabled];
    [self.defaults setDouble:altitude forKey:kKeyAltitude];
    [self.defaults setDouble:heading forKey:kKeyHeading];
    [self.defaults setBool:fluctuation forKey:kKeyFluctuationEnabled];
    [self.defaults setDouble:radius forKey:kKeyFluctuationRadius];
    return YES;
}

- (void)clearSpoof {
    os_unfair_lock_lock(&_lock);
    BOOL preserve = self.cachedKeepLastSpoof && self.hasCachedCoordinate;
    self.cachedEnabled = NO;
    if (!preserve) {
        self.hasCachedCoordinate = NO;
        self.cachedCoordinate = kCLLocationCoordinate2DInvalid;
    }
    self.cachedSimulationWasActive = NO;
    os_unfair_lock_unlock(&_lock);

    if (!preserve) {
        [self.defaults removeObjectForKey:kKeyLatitude];
        [self.defaults removeObjectForKey:kKeyLongitude];
    }
    [self.defaults removeObjectForKey:kKeyEnabled];
    [self.defaults setBool:NO forKey:kKeySimulationWasActive];
}

- (void)clearLastSpoof {
    os_unfair_lock_lock(&_lock);
    self.cachedEnabled = NO;
    self.hasCachedCoordinate = NO;
    self.cachedCoordinate = kCLLocationCoordinate2DInvalid;
    self.cachedSimulationWasActive = NO;
    self.cachedKeepLastSpoof = NO;
    os_unfair_lock_unlock(&_lock);

    [self.defaults removeObjectForKey:kKeyEnabled];
    [self.defaults removeObjectForKey:kKeyLatitude];
    [self.defaults removeObjectForKey:kKeyLongitude];
    [self.defaults setBool:NO forKey:kKeySimulationWasActive];
    [self.defaults setBool:NO forKey:kKeyKeepLastSpoof];
}

@end
