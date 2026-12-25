#import <CoreLocation/CoreLocation.h>

NS_ASSUME_NONNULL_BEGIN

// Finds the phone's real position once, whatever LSpoof has applied. It uses the location access
// the app already has and never asks for it. Main thread.
@interface LSRealLocation : NSObject
+ (BOOL)hasAccess;
// Precise Location is off for the app: positions are only good to a few kilometers.
+ (BOOL)isApproximate;
// Calls back once with a position, or with a reason to show; never after cancel.
- (void)findWithCompletion:(void (^)(CLLocation * _Nullable location, NSString * _Nullable failure))completion;
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
