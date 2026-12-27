#import "LSPlaceNames.h"
#import "BookmarksManager.h"
#import "PersistenceManager.h"

// A few doors along is still the same street.
static const double kLSSameSpot = 25;
static const NSUInteger kLSMostNames = 60;
static const NSTimeInterval kLSRetryAfter = 60;

BOOL LSIsPlaceholderName(NSString *name) {
    static NSSet<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSSet setWithArray:@[@"Map point", @"Dropped pin", @"Applied location", @"Last selection", @"Selected location", @"Recent location",
                                          @"Entered coordinates", @"Selected coordinates", @"Map link place", @"Selected place"]];
    });
    return ![name isKindOfClass:NSString.class] || !name.length || [names containsObject:name];
}

static NSString *LSOwnPlaceName(CLLocationCoordinate2D coordinate) {
    if (!CLLocationCoordinate2DIsValid(coordinate)) return nil;
    NSString *name = [BookmarksManager.shared bookmarkNearCoordinate:coordinate].name;
    if (name.length) return name;
    for (NSDictionary *entry in PersistenceManager.shared.recentLocations) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        double latitude = [entry[@"LSRecentLat"] doubleValue], longitude = [entry[@"LSRecentLon"] doubleValue];
        if (fabs(latitude - coordinate.latitude) > 1e-6 || fabs(longitude - coordinate.longitude) > 1e-6) continue;
        if (!LSIsPlaceholderName(entry[@"LSRecentName"])) return entry[@"LSRecentName"];
        break;
    }
    return nil;
}
NSString *LSKnownPlaceName(CLLocationCoordinate2D coordinate) {
    return LSOwnPlaceName(coordinate) ?: [LSPlaceNames.shared nameNear:coordinate];
}
NSString *LSKnownRoutePlaceName(CLLocationCoordinate2D coordinate) {
    return LSOwnPlaceName(coordinate) ?: [LSPlaceNames.shared shortNameNear:coordinate];
}

static double LSMetersBetween(CLLocationCoordinate2D a, CLLocationCoordinate2D b) {
    double north = (a.latitude - b.latitude) * 111320.0;
    double east = remainder(a.longitude - b.longitude, 360) * 111320.0 * cos(a.latitude * M_PI / 180.0);
    return sqrt(north * north + east * east);
}

@interface LSPlaceNameEntry : NSObject
@property (nonatomic) CLLocationCoordinate2D coordinate;
@property (nonatomic, copy, nullable) NSString *name;
@property (nonatomic, copy, nullable) NSString *area;
@property (nonatomic) NSTimeInterval failedAt; // System uptime; 0 for a name that was found.
@property (nonatomic, strong, nullable) NSMutableArray<void (^)(BOOL)> *waiting;
@end
@implementation LSPlaceNameEntry
@end

@interface LSPlaceNames ()
@property (nonatomic, strong) NSMutableArray<LSPlaceNameEntry *> *entries; // Oldest first.
@property (nonatomic, strong) NSMutableArray<LSPlaceNameEntry *> *queue;
@property (nonatomic, strong) CLGeocoder *geocoder;
@property (nonatomic, strong, nullable) LSPlaceNameEntry *current;
@end

@implementation LSPlaceNames
+ (LSPlaceNames *)shared {
    static LSPlaceNames *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[self alloc] init]; });
    return shared;
}
- (instancetype)init {
    self = [super init];
    if (self) {
        _entries = [NSMutableArray array];
        _queue = [NSMutableArray array];
        _geocoder = [[CLGeocoder alloc] init];
    }
    return self;
}

- (nullable LSPlaceNameEntry *)entryNear:(CLLocationCoordinate2D)coordinate in:(NSArray<LSPlaceNameEntry *> *)entries {
    LSPlaceNameEntry *best = nil;
    double nearest = kLSSameSpot;
    for (LSPlaceNameEntry *entry in entries) {
        double meters = LSMetersBetween(entry.coordinate, coordinate);
        if (meters < nearest) { nearest = meters; best = entry; }
    }
    return best;
}
- (NSString *)nameNear:(CLLocationCoordinate2D)coordinate {
    if (!CLLocationCoordinate2DIsValid(coordinate)) return nil;
    LSPlaceNameEntry *entry = [self entryNear:coordinate in:self.entries];
    if (!entry.name.length) return entry.area;
    BOOL area = entry.area.length && [entry.name rangeOfString:entry.area].location == NSNotFound;
    return area ? [NSString stringWithFormat:@"%@, %@", entry.name, entry.area] : entry.name;
}
- (NSString *)shortNameNear:(CLLocationCoordinate2D)coordinate {
    if (!CLLocationCoordinate2DIsValid(coordinate)) return nil;
    LSPlaceNameEntry *entry = [self entryNear:coordinate in:self.entries];
    return entry.name.length ? entry.name : entry.area;
}

- (NSString *)rememberPlacemark:(CLPlacemark *)placemark at:(CLLocationCoordinate2D)coordinate {
    if (!CLLocationCoordinate2DIsValid(coordinate)) return nil;
    LSPlaceNameEntry *entry = [[LSPlaceNameEntry alloc] init];
    entry.coordinate = coordinate;
    entry.name = placemark.name.length ? placemark.name : placemark.thoroughfare;
    entry.area = placemark.locality.length ? placemark.locality : placemark.administrativeArea;
    if (!entry.name.length && !entry.area.length) entry.failedAt = NSProcessInfo.processInfo.systemUptime;
    [self keep:entry];
    return [self nameNear:coordinate];
}
- (void)keep:(LSPlaceNameEntry *)entry {
    LSPlaceNameEntry *old = [self entryNear:entry.coordinate in:self.entries];
    // A name stays when a later question about the same spot fails.
    if (old && entry.failedAt > 0 && !old.failedAt) return;
    if (old) [self.entries removeObjectIdenticalTo:old];
    [self.entries addObject:entry];
    if (self.entries.count > kLSMostNames) [self.entries removeObjectAtIndex:0];
}

- (void)lookUp:(CLLocationCoordinate2D)coordinate completion:(void (^)(BOOL))completion {
    if (!CLLocationCoordinate2DIsValid(coordinate)) { if (completion) completion(NO); return; }
    LSPlaceNameEntry *known = [self entryNear:coordinate in:self.entries];
    if (known && (!known.failedAt || NSProcessInfo.processInfo.systemUptime - known.failedAt < kLSRetryAfter)) {
        if (completion) completion(!known.failedAt);
        return;
    }
    LSPlaceNameEntry *asked = [self entryNear:coordinate in:self.current ? [self.queue arrayByAddingObject:self.current] : self.queue];
    if (!asked) {
        asked = [[LSPlaceNameEntry alloc] init];
        asked.coordinate = coordinate;
        asked.waiting = [NSMutableArray array];
        [self.queue addObject:asked];
    }
    if (completion) [asked.waiting addObject:[completion copy]];
    [self askNext];
}
- (void)askNext {
    LSPlaceNameEntry *next = self.queue.firstObject;
    if (self.current || !next) return;
    [self.queue removeObjectAtIndex:0];
    self.current = next;
    CLLocation *location = [[CLLocation alloc] initWithLatitude:next.coordinate.latitude longitude:next.coordinate.longitude];
    [self.geocoder reverseGeocodeLocation:location completionHandler:^(NSArray<CLPlacemark *> *placemarks, NSError *error) {
        BOOL found = [self rememberPlacemark:error ? nil : placemarks.firstObject at:next.coordinate].length > 0;
        self.current = nil;
        NSArray<void (^)(BOOL)> *waiting = next.waiting;
        next.waiting = nil;
        for (void (^completion)(BOOL) in waiting) completion(found);
        [self askNext];
    }];
}
@end
