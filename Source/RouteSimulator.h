#import <Foundation/Foundation.h>
#import <CoreLocation/CoreLocation.h>
#import <MapKit/MapKit.h>
#import "LSRoute.h"

NS_ASSUME_NONNULL_BEGIN

// A leg on the driving path at the Drive speed: it follows the limits and the traffic when those
// are on. Any other speed was picked on purpose and stays.
FOUNDATION_EXPORT BOOL LSIsRoadSpeed(MKDirectionsTransportType path, double kmh);

typedef NS_ENUM(NSInteger, LSTransportMode) {
    LSTransportModeWalking,
    LSTransportModeCycling,
    LSTransportModeDriving,
    LSTransportModeCustom,
    // After Custom: schedules store these numbers.
    LSTransportModeJogging,
    LSTransportModeRunning
};
// A preset's speed in km/h (walk 5, jog 8, run 12, bike 15, drive 50), or NAN for Custom.
FOUNDATION_EXPORT double LSPresetSpeedKmh(LSTransportMode mode);
// The preset a speed belongs to, else Custom.
FOUNDATION_EXPORT LSTransportMode LSTransportModeForKmh(double kmh);
// A random pattern for a varying speed, never 0.
FOUNDATION_EXPORT NSUInteger LSNewVariationSeed(void);

typedef NS_ENUM(NSInteger, LSAccelerationProfile) {
    LSAccelerationGentle,
    LSAccelerationNormal,
    LSAccelerationSporty
};

// How a route is played: speed, motion style and waits. Can change while it plays.
@interface LSPlaybackOptions : NSObject <NSCopying>
@property (nonatomic) LSTransportMode mode;
@property (nonatomic) double customSpeedKmh;
@property (nonatomic) BOOL smooth;
@property (nonatomic) LSAccelerationProfile accelerationProfile;
@property (nonatomic) NSTimeInterval stopDwell;
// Follow a recorded track's own timing, scaled by paceMultiplier.
@property (nonatomic) BOOL recordedPace;
@property (nonatomic) double paceMultiplier;
// 0 to 5: how much the speed drifts around the one set, like a person's pace. Not used with
// recordedPace. The seed picks the pattern; the session gives each new run its own.
@property (nonatomic) NSInteger variation;
@property (nonatomic) NSUInteger variationSeed;
// How driving legs treat the road they are on (#34), where LSRoute.road and its traffic times
// know it. Following limits and traffic is what Drive means then: a leg set to another speed
// keeps to that. limitFactor is 1 for the limit itself, or for the speed the traffic leaves, 1.1
// for a tenth over it.
@property (nonatomic) BOOL followsLimits;
@property (nonatomic) double limitFactor;
@property (nonatomic) BOOL stopsAtLights;
@property (nonatomic) BOOL losesSignal;
@property (nonatomic) BOOL followsTraffic;
// Preset speeds map to their modes.
+ (instancetype)optionsWithSpeedKmh:(double)kmh;
- (double)speedKmh;
- (double)speedMetersPerSecond;
- (BOOL)isValid;
// Property list form, used to keep a scheduled route's options.
- (NSDictionary *)dictionaryRepresentation;
+ (nullable instancetype)optionsFromDictionary:(nullable id)dictionary;
// The form kept with a saved route and with the checkpoint of a playing one.
- (LSRoutePlayback *)playback;
+ (nullable instancetype)optionsWithPlayback:(nullable LSRoutePlayback *)playback;
@end

@class LSRouteSimulator;

@protocol LSRouteSimulatorDelegate <NSObject>
- (void)routeSimulator:(LSRouteSimulator *)simulator
   didUpdateCoordinate:(CLLocationCoordinate2D)coordinate
               heading:(CLLocationDirection)heading;
- (void)routeSimulatorDidFinish:(LSRouteSimulator *)simulator;
@end

@interface LSRouteSimulator : NSObject

@property (class, nonatomic, readonly) LSRouteSimulator *shared;

@property (nonatomic, weak, nullable) id<LSRouteSimulatorDelegate> delegate;
// Changes take effect on the next tick, so speed can be adjusted mid-route.
@property (nonatomic, copy) LSPlaybackOptions *options;
// The current leg's mode when it has its own speed, else the options' mode.
@property (nonatomic, readonly) LSTransportMode transportMode;
// The leg being played, and the speed set for it: its own, or the route's (options).
@property (nonatomic, readonly) NSUInteger currentLegIndex;
@property (nonatomic, readonly) BOOL currentLegHasOwnSpeed;
@property (nonatomic, readonly) double setSpeedKmh;
@property (nonatomic, readonly) double customSpeedKmh;
@property (nonatomic, readonly) BOOL isSimulating;
@property (nonatomic, readonly) BOOL isPaused;
@property (nonatomic, readonly) BOOL isWaitingAtStop;
@property (nonatomic, readonly) NSTimeInterval waitRemaining;
// Held up on the road: at a red light, a stop sign, a gate or in a drive-thru (an LSMotionHaltKind).
@property (nonatomic, readonly) BOOL isHeldUp;
@property (nonatomic, readonly) int heldUpBy;
@property (nonatomic, readonly) NSTimeInterval heldUpRemaining;
// Inside a tunnel, with losesSignal on: the app gets no positions.
@property (nonatomic, readonly) BOOL signalLost;
// What is driven off the streets right now: an LSVisitKind, LSVisitPlain on the street. The floor
// of a garage, from 1; the meters above the street; and how good a position is there, in meters,
// NAN where it is as good as anywhere.
@property (nonatomic, readonly) int visitKind;
@property (nonatomic, readonly) int garageFloor;
@property (nonatomic, readonly) double height;
@property (nonatomic, readonly) double visitAccuracy;
// The current leg plays at the speed of the road. The limit there in km/h, before limitFactor,
// and whether it is posted; NAN where it is not known, and the leg then plays at setSpeedKmh.
@property (nonatomic, readonly) BOOL currentLegFollowsLimits;
// Its speed comes from the limits, the traffic or both, and limitFactor changes it.
@property (nonatomic, readonly) BOOL currentLegFollowsRoad;
@property (nonatomic, readonly) double roadLimitKmh;
@property (nonatomic, readonly) BOOL roadLimitIsPosted;
@property (nonatomic, readonly) CLLocationCoordinate2D currentCoordinate;
@property (nonatomic, readonly) CLLocationDirection currentHeading;
// m/s at this moment, including acceleration, braking and waits.
@property (nonatomic, readonly) double currentSpeed;
// Read on main with the other playback state.
@property (nonatomic, readonly) double totalDistance;
@property (nonatomic, readonly) double distanceCovered;
@property (nonatomic, readonly, nullable) LSRoute *route;
@property (nonatomic, readonly) CLLocationCoordinate2D startCoordinate;
@property (nonatomic, readonly) CLLocationCoordinate2D destinationCoordinate;
@property (nonatomic, readonly) NSUInteger plannedStopsReached;
// Index of the next stop or pause along the path, for the resume checkpoint.
@property (nonatomic, readonly) NSUInteger nextStopIndex;

- (BOOL)startWithRoute:(LSRoute *)route;
// Swaps in a route with the same path (LSRoute hasSamePathAs:), e.g. new leg speeds, and
// carries on from where playback is. NO when nothing plays or the path differs.
- (BOOL)replaceRouteKeepingProgress:(LSRoute *)route;
// Starts part-way, `covered` meters along, as a relaunch resumes a route. With wait > 0 and a
// stop, a light or a drive-thru's window at that spot, it first waits there for the rest of its time. NO when nothing is left.
- (BOOL)startWithRoute:(LSRoute *)route covered:(double)covered waitRemaining:(NSTimeInterval)wait;
- (void)pause;
- (void)resume;
- (void)stop;
// Seconds left at the current options, including waits. Cached for a few seconds.
- (NSTimeInterval)remainingTimeEstimate;

// Whether the app would get no position at this place, meters along the route.
+ (BOOL)signalLostAt:(double)covered onRoute:(LSRoute *)route options:(LSPlaybackOptions *)options;
// Meters above the street there, on the ramps of a garage.
+ (double)heightAt:(double)covered onRoute:(LSRoute *)route;
+ (double)speedMetersPerSecondForMode:(LSTransportMode)mode customSpeedKmh:(double)customSpeedKmh;
+ (double)horizontalAccuracyForMode:(LSTransportMode)mode;
+ (NSTimeInterval)estimatedDurationForRoute:(LSRoute *)route options:(LSPlaybackOptions *)options;
// Seconds of that spent off the streets: in garages, and in drive-thrus with their stops.
+ (NSTimeInterval)visitDurationForRoute:(LSRoute *)route options:(LSPlaybackOptions *)options;
// Seconds left from `covered` meters along, including the rest of a wait there.
+ (NSTimeInterval)remainingTimeForRoute:(LSRoute *)route options:(LSPlaybackOptions *)options
                                covered:(double)covered waitRemaining:(NSTimeInterval)wait;
// The custom speed (km/h) that makes the trip take `seconds`, or NAN when 1–500 km/h cannot.
// Legs with their own speed keep it; only the others change.
+ (double)speedKmhForRoute:(LSRoute *)route options:(LSPlaybackOptions *)options finishingIn:(NSTimeInterval)seconds;
// Plays the route offline from t = 0, calling block every `interval` seconds and at arrival.
+ (void)enumerateSamplesForRoute:(LSRoute *)route options:(LSPlaybackOptions *)options interval:(NSTimeInterval)interval
                           block:(void (^)(NSTimeInterval time, CLLocationCoordinate2D coordinate, double speed, double distance, CLLocationDirection heading))block;

@end

NS_ASSUME_NONNULL_END
