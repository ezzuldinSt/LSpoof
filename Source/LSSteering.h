#import <Foundation/Foundation.h>
#import <CoreLocation/CoreLocation.h>

NS_ASSUME_NONNULL_BEGIN

// Posted on the main thread when anything below changes, about ten times a second while moving.
FOUNDATION_EXPORT NSNotificationName const LSSteeringDidChangeNotification;

// Moves the location by hand (#34): takes the direction from the joystick on the screen
// (LSStickView) or a game controller, and drives the session with it. Up is north. Main thread.
@interface LSSteering : NSObject
@property (class, nonatomic, readonly) LSSteering *shared;
// The joystick is on the screen. It can already be moved once it is ready; before that it is
// looking for the phone's real position, to start from when nothing is applied.
@property (nonatomic, readonly) BOOL isOpen;
@property (nonatomic, readonly) BOOL isReady;
// Why it can't start, in words for the user.
@property (nonatomic, readonly, copy, nullable) NSString *problem;
- (void)open;
- (void)close;

// The stick on the screen, -1 to 1 each, and whether a finger is on it.
- (void)pushEast:(double)east north:(double)north;
- (void)letGo;
// Goes on in the last direction without a finger on the stick.
@property (nonatomic) BOOL keepsGoing;
- (void)keepGoingEast:(double)east north:(double)north;
// Where the stick is right now, whoever moves it.
@property (nonatomic, readonly) double east;
@property (nonatomic, readonly) double north;

// km/h with the stick all the way out. Kept for the next time.
@property (nonatomic) double speedKmh;
// One step faster (direction > 0) or slower. NO at the end of the range.
- (BOOL)stepSpeed:(NSInteger)direction;
// What the location does.
@property (nonatomic, readonly) double currentKmh;
@property (nonatomic, readonly) CLLocationDirection heading;
@property (nonatomic, readonly) BOOL isMoving;
// "north-east"
@property (nonatomic, readonly) NSString *direction;

// The game controller in use, by name; nil without one.
@property (nonatomic, readonly, copy, nullable) NSString *controllerName;

// While the picker covers the joystick, nothing moves.
@property (nonatomic) BOOL suspended;
// The app left the screen: it stops, unless it keeps going and may do so in the background.
- (void)appWentAway;
@end

NS_ASSUME_NONNULL_END
