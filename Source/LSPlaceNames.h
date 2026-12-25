#import <CoreLocation/CoreLocation.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// "Map point", "Dropped pin" and the like: what a spot is called until its street is known.
FOUNDATION_EXPORT BOOL LSIsPlaceholderName(NSString * _Nullable name);
// What a spot is called, as far as that is known right now: the name it was saved or applied
// under, else the street looked up for it. nil when it has none yet.
FOUNDATION_EXPORT NSString * _Nullable LSKnownPlaceName(CLLocationCoordinate2D coordinate);
// The same for a place of a route, where "A to B" has no room for two towns as well.
FOUNDATION_EXPORT NSString * _Nullable LSKnownRoutePlaceName(CLLocationCoordinate2D coordinate);

// Street names for spots that were set without one: by a tap on the map, with the joystick or
// where a route was stopped. Apple's geocoder answers one question at a time, so they queue here,
// and every screen gets the same name for the same spot. Kept in memory only. Main thread.
@interface LSPlaceNames : NSObject
@property (class, nonatomic, readonly) LSPlaceNames *shared;
// "5 Union Square W, New York", or nil.
- (nullable NSString *)nameNear:(CLLocationCoordinate2D)coordinate;
// "5 Union Square W": for the ends of a route, where two whole addresses would not fit.
- (nullable NSString *)shortNameNear:(CLLocationCoordinate2D)coordinate;
// Calls back once, at once when the name is known. A lookup that found nothing is not repeated for
// a minute.
- (void)lookUp:(CLLocationCoordinate2D)coordinate completion:(void (^ _Nullable)(BOOL found))completion;
// Keeps an answer that was asked for elsewhere, and gives its whole name.
- (nullable NSString *)rememberPlacemark:(nullable CLPlacemark *)placemark at:(CLLocationCoordinate2D)coordinate;
@end

NS_ASSUME_NONNULL_END
