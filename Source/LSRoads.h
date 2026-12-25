#import <Foundation/Foundation.h>
#import "LSRoute.h"
#import "RouteSimulator.h"

NS_ASSUME_NONNULL_BEGIN

// Posted on the main thread when a lookup starts, ends or fails. After one that found something,
// userInfo says what to do with a copy of the route the receiver holds:
//   LSRoadsRouteKey: the route that was looked up
//   LSRoadsUpdateKey: an LSRoadsUpdate that gives a route on the same path what was found
//   LSRoadsReplacedKey, LSRoadsReplacementKey: the session's route before and after, when it had
//     the same path; the session already has the new one
FOUNDATION_EXPORT NSNotificationName const LSRoadsDidChangeNotification;
FOUNDATION_EXPORT NSString *const LSRoadsRouteKey;
FOUNDATION_EXPORT NSString *const LSRoadsUpdateKey;
FOUNDATION_EXPORT NSString *const LSRoadsReplacedKey;
FOUNDATION_EXPORT NSString *const LSRoadsReplacementKey;
typedef LSRoute * _Nullable (^LSRoadsUpdate)(LSRoute *route);

// "Red light", "Stop sign", "At the window" and so on for an LSMotionHaltKind.
FOUNDATION_EXPORT NSString *LSHaltName(int kind);
// "In the garage, floor 3" or "In the drive-thru" while the route is there; nil on the street.
FOUNDATION_EXPORT NSString * _Nullable LSVisitState(LSRouteSimulator *engine);
// Waiting at a stop that is a gate or a garage; nil at any other.
FOUNDATION_EXPORT NSString * _Nullable LSVisitWait(LSRouteSimulator *engine);
// The SF Symbol of a kind of place (an LSVisitKind).
FOUNDATION_EXPORT NSString *LSVisitSymbol(int kind);
// What a playing route is doing right now, in the same words everywhere it is shown: "Moving", "Red
// light", "In the garage, floor 3", "Paused". symbol gets its SF Symbol. heldUp says that it is
// standing, or that the app hears nothing of it (a tunnel). remaining gets the seconds a wait still
// takes, NAN without one.
FOUNDATION_EXPORT NSString *LSPlaybackState(LSRouteSimulator *engine, NSString * _Nullable __autoreleasing * _Nullable symbol,
                                            BOOL * _Nullable heldUp, double * _Nullable remaining);
// How far a factor of the limit is over or under it: "+10 %", "10 percent over"; nil at the limit.
FOUNDATION_EXPORT NSString * _Nullable LSOverLimit(double factor, BOOL spoken);
// The limit where the location is, as the speed set: "Limit 50 km/h · +10 %".
FOUNDATION_EXPORT NSString *LSRoadSpeedText(LSRouteSimulator *engine, BOOL spoken);

// Finds out what the roads of a route are like (#34): limits, lights, signs and tunnels from
// OpenStreetMap, by way of two public servers, and the traffic from Apple Maps. A playing route
// gets what it lacks by itself. Nothing goes to the OpenStreetMap servers unless the user agreed
// (PersistenceManager roadLookupAllowed). Main thread.
@interface LSRoads : NSObject
@property (class, nonatomic, readonly) LSRoads *shared;
// The two servers by name, for the question whether they may be used.
@property (class, nonatomic, readonly) NSString *serverNames;
- (void)activate;
// Meters on the driving path; 0 for a track, which has its own times.
+ (double)drivingDistanceOfRoute:(nullable LSRoute *)route;
// Looks up a route's roads, unless that is already going on. Another route's lookup ends.
- (void)lookUpRoute:(LSRoute *)route;
- (BOOL)isLookingUpRoute:(nullable LSRoute *)route;
// Why the last lookup of this route found nothing, in words for the user. What an answer still
// lacks, LSRoadData knows.
- (nullable NSString *)problemForRoute:(nullable LSRoute *)route;
- (void)cancelLookup;
// Asks Apple Maps how long each driving leg takes in the current traffic.
- (void)updateTrafficForRoute:(LSRoute *)route;
- (BOOL)isAskingTrafficForRoute:(nullable LSRoute *)route;
- (nullable NSString *)trafficProblemForRoute:(nullable LSRoute *)route;
// Asks OpenStreetMap for the building at a garage or drive-thru, and for the lane. Calls back with
// the visit and what is known about the place now, or nil without an answer. Only with the user's
// yes to this, or to the roads, whose question covers it.
- (void)lookUpVisit:(LSPlaceVisit *)visit at:(CLLocationCoordinate2D)coordinate completion:(void (^)(LSPlaceVisit * _Nullable found))completion;
+ (BOOL)mayLookUpBuildings;
// The server buildings are asked from.
@property (class, nonatomic, readonly) NSString *buildingServerName;
// The traffic was asked for so long ago that it says little about now.
+ (BOOL)trafficIsStaleForRoute:(LSRoute *)route;
@end

NS_ASSUME_NONNULL_END
