#import <Foundation/Foundation.h>
#import <CoreLocation/CoreLocation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LSRecorderState) {
    LSRecorderStateIdle,
    LSRecorderStateRecording,
    // Holds a recording that is not saved yet: after Stop, or because the app quit during it.
    LSRecorderStateStopped
};

// Posted on the main thread when the state changes, and about once a second while recording.
FOUNDATION_EXPORT NSNotificationName const LSRecorderDidChangeNotification;

// Records where the phone really goes, whatever LSpoof has applied and also when it is off (#34).
// It uses the location access the app already has and never asks for it. Every point is written
// to a file as it comes, so a crash or a force quit loses nothing before it. Main thread.
@interface LSRecorder : NSObject
@property (class, nonatomic, readonly) LSRecorder *shared;
@property (nonatomic, readonly) LSRecorderState state;
// The recording was cut off by the app quitting, not by Stop.
@property (nonatomic, readonly) BOOL interrupted;
@property (nonatomic, readonly, nullable) NSDate *startDate;
@property (nonatomic, readonly) NSTimeInterval duration;
@property (nonatomic, readonly) double distance;         // Meters.
@property (nonatomic, readonly) double currentSpeed;     // m/s, or NAN when unknown.
@property (nonatomic, readonly) NSUInteger pointCount;
// The app may keep recording while it is in the background. Known once a recording started.
@property (nonatomic, readonly) BOOL runsInBackground;
// Why nothing is being recorded at the moment, in words for the user, or nil.
@property (nonatomic, readonly, nullable) NSString *problem;
// Set by the floating button's Stop: the picker then asks for a name when it opens.
@property (nonatomic) BOOL wantsFinishing;
// Why the floating button could not start one: the picker shows it once when it opens.
@property (nonatomic, copy, nullable) NSString *startFailure;

// Reads a recording the last launch left behind. Once, after launch.
- (void)restore;
// NO with a reason to show when the app has no location access, or a recording waits to be saved.
- (BOOL)startWithReason:(NSString * _Nullable * _Nullable)reason;
- (void)stop;
// Goes on with a stopped or interrupted recording.
- (BOOL)carryOnWithReason:(NSString * _Nullable * _Nullable)reason;
// Deletes the recording, saved or not.
- (void)discard;
// LSTrackPoint values with times, distances and what was known of speed and altitude.
- (NSData *)trackPoints;
// "walking", "running", "cycling" or "driving".
- (NSString *)activity;
// "Walk on 25 Dec, 18:14".
- (NSString *)suggestedName;
@end

NS_ASSUME_NONNULL_END
