#import <Foundation/Foundation.h>
#import <CoreLocation/CoreLocation.h>
#import <MapKit/MapKit.h>
#import "LSRouteArchive.h"
#import "LSRoadData.h"
#import "LSPlaceVisit.h"

NS_ASSUME_NONNULL_BEGIN

// To draw only: a line that goes on across the 180th meridian, and not all the way around the world.
// Beyond it its points lie outside the map, and give no valid coordinates back.
FOUNDATION_EXPORT MKPolyline *LSPolyline(const CLLocationCoordinate2D *coordinates, NSUInteger count);

// A leg that follows no streets: a straight line, or one drawn on the map. Its value lies
// outside MapKit's transport types, so it must never reach a directions request.
FOUNDATION_EXPORT const MKDirectionsTransportType LSTransportTypeDirect;

// The route archive's path names: "driving", "walking", "direct", "transit". Unknown names use fallback.
FOUNDATION_EXPORT NSString *LSArchivePathForTransportType(MKDirectionsTransportType type);
FOUNDATION_EXPORT MKDirectionsTransportType LSTransportTypeForArchivePath(NSString * _Nullable path, MKDirectionsTransportType fallback);

// A named point the route passes through: From, a stop, or To.
@interface LSRouteWaypoint : NSObject <NSCopying>
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, readonly) CLLocationCoordinate2D coordinate;
// Seconds a stop waits, 0 to 3600, or NAN to wait as long as the playback options say. At a gate NAN is a minute; at a drive-thru it is how long each of its two stops takes.
@property (nonatomic, readonly) double wait;
// What kind of place it is (#34); nil for an ordinary one. From can be a garage to come down from.
@property (nonatomic, readonly, nullable) LSPlaceVisit *visit;
+ (instancetype)waypointWithName:(nullable NSString *)name coordinate:(CLLocationCoordinate2D)coordinate;
+ (instancetype)waypointWithName:(nullable NSString *)name coordinate:(CLLocationCoordinate2D)coordinate wait:(double)wait;
+ (instancetype)waypointWithName:(nullable NSString *)name coordinate:(CLLocationCoordinate2D)coordinate wait:(double)wait visit:(nullable LSPlaceVisit *)visit;
@end

// One leg's directions: the path between two consecutive waypoints, Apple's time for it and
// the path type it follows. Made from an MKRoute, or kept from a route built earlier so the
// leg need not be looked up again.
@interface LSRouteLegPath : NSObject
@property (nonatomic, readonly) MKPolyline *polyline;
@property (nonatomic, readonly) NSTimeInterval expectedTravelTime;
@property (nonatomic, readonly) MKDirectionsTransportType transportType;
+ (nullable instancetype)pathWithRoute:(MKRoute *)route;
+ (nullable instancetype)pathWithPolyline:(MKPolyline *)polyline expectedTravelTime:(NSTimeInterval)time
                            transportType:(MKDirectionsTransportType)transportType;
// Directions end on the nearest street or footpath. This is the same path carried on in a
// straight line to the places themselves, such as a pin inside a building, where they are
// between 3 and 150 m away.
- (LSRouteLegPath *)pathReachingFrom:(CLLocationCoordinate2D)from to:(CLLocationCoordinate2D)to;
@end

// One leg of a route: From to the first stop, stop to stop, or the last stop to To.
@interface LSRouteLeg : NSObject
// The path type the leg's directions follow. A leg whose type differs from the route's
// transportType was set on its own; the others follow the route.
@property (nonatomic, readonly) MKDirectionsTransportType transportType;
// Playback speed on this leg in km/h (1–500), or NAN to play it at the route's speed.
@property (nonatomic, readonly) double speedKmh;
@property (nonatomic, readonly) BOOL hasOwnSpeed;
// Meters along the route; a leg starts where the one before it ends.
@property (nonatomic, readonly) double startDistance;
@property (nonatomic, readonly) double endDistance;
@property (nonatomic, readonly) NSTimeInterval expectedTravelTime;
// Seconds Apple Maps gives for the leg with the traffic of LSRoute.trafficDate, or NAN.
@property (nonatomic, readonly) NSTimeInterval trafficTime;
@end

// An immutable path to play back. Built from MapKit directions (one leg per pair of
// waypoints) or from a recorded track, which can carry its own timing.
@interface LSRoute : NSObject

@property (nonatomic, readonly) NSUInteger pointCount;
@property (nonatomic, readonly) const CLLocationCoordinate2D *coordinates;
@property (nonatomic, readonly) const double *cumulativeDistances;
// Departure time of each point in seconds from the start, or NULL without timing.
@property (nonatomic, readonly, nullable) const double *timeOffsets;
@property (nonatomic, readonly) double distance;
@property (nonatomic, readonly) BOOL hasTiming;
@property (nonatomic, readonly) NSTimeInterval recordedDuration;
// Planned stops (dwell -1) and pauses found in a recording (dwell in seconds), along the path.
@property (nonatomic, readonly, copy) NSArray<NSNumber *> *stopDistances;
@property (nonatomic, readonly, copy) NSArray<NSNumber *> *stopDwells;
@property (nonatomic, readonly) NSUInteger plannedStopCount;
// From, planned stops, To.
@property (nonatomic, readonly, copy) NSArray<LSRouteWaypoint *> *waypoints;
// One per pair of consecutive waypoints, in order. A recorded track is one leg.
@property (nonatomic, readonly, copy) NSArray<LSRouteLeg *> *legs;
// The route-wide path type, which every leg without its own follows.
@property (nonatomic, readonly) MKDirectionsTransportType transportType;
// Some leg follows another path type than the route or plays at its own speed.
@property (nonatomic, readonly) BOOL hasLegSettings;
@property (nonatomic, readonly, copy) NSString *name;
@property (nonatomic, readonly) NSTimeInterval expectedTravelTime;
@property (nonatomic, readonly, nullable) NSDate *recordedStartDate;
// The name to show: without "Map point" for a place whose street is not known.
@property (nonatomic, readonly) NSString *title;
// "To Madison Square Park"; the title where the end has no name.
@property (nonatomic, readonly) NSString *destinationTitle;
// Read from a GPX, TCX or FIT file rather than built from directions.
@property (nonatomic, readonly) BOOL fromTrack;
@property (nonatomic, readonly) MKPolyline *polyline;
// Limits, lights, signs and tunnels along the driving legs (#34), or nil until they were looked up.
@property (nonatomic, readonly, nullable) LSRoadData *road;
// The parts driven at a garage or drive-thru, off the streets (LSManoeuvre values), or nil.
@property (nonatomic, readonly, nullable) NSData *manoeuvres;
@property (nonatomic, readonly, nullable) NSDate *trafficDate;

// Every leg follows the first leg's path type and plays at the route speed.
+ (nullable instancetype)routeWithLegs:(NSArray<MKRoute *> *)legs waypoints:(NSArray<LSRouteWaypoint *> *)waypoints;
// transportType is the route-wide path. speeds has a km/h value, or NAN for the route speed,
// per leg; nil plays every leg at the route speed. The paths are the streets alone: what is
// driven at a garage or drive-thru is added here.
+ (nullable instancetype)routeWithLegPaths:(NSArray<LSRouteLegPath *> *)paths
                                 waypoints:(NSArray<LSRouteWaypoint *> *)waypoints
                             transportType:(MKDirectionsTransportType)transportType
                                 legSpeeds:(nullable NSArray<NSNumber *> *)speeds;
// times may be NULL; NaN entries mean unknown. Stationary stretches longer than
// 15 seconds in a timed track become pauses.
+ (nullable instancetype)routeWithCoordinates:(const CLLocationCoordinate2D *)coordinates
                                        times:(nullable const double *)times
                                        count:(NSUInteger)count
                                         name:(nullable NSString *)name
                                transportType:(MKDirectionsTransportType)transportType
                                    startDate:(nullable NSDate *)startDate;

- (NSDictionary *)dictionaryRepresentation;
+ (nullable instancetype)routeFromDictionary:(id)dictionary;
// The versioned form used to resume after a relaunch, for saved routes and in backups, with
// each leg's path and speed. The archive gets a new identifier and no playback; set those as needed.
- (LSRouteArchive *)archive;
// nil when the archive has no usable path (a planned route can then be looked up again from its places).
+ (nullable instancetype)routeWithArchive:(LSRouteArchive *)archive;

// Recorded speed (m/s) of the segment ending at each point, or nil without timing.
- (nullable NSData *)recordedSegmentSpeeds;
- (CLLocationCoordinate2D)coordinateAtDistance:(double)distance heading:(nullable CLLocationDirection *)heading;

// The leg at a distance along the route; a leg's end already belongs to the next leg.
- (NSUInteger)legIndexAtDistance:(double)distance;
// The same path with other leg speeds (km/h, or NAN for the route speed), so a change can
// apply while the route plays. Shares this route's points and polyline.
- (nullable instancetype)routeWithLegSpeeds:(NSArray<NSNumber *> *)speeds;
// The same path with other waits: one per waypoint, seconds or NAN (see LSRouteWaypoint.wait).
- (nullable instancetype)routeWithWaits:(NSArray<NSNumber *> *)waits;
// The same path with other names for its places, one per waypoint. "A to B" as the route's own name
// changes with them; a name it was given stays.
- (nullable instancetype)routeWithPlaceNames:(NSArray<NSString *> *)names;
// The points of a leg (CLLocationCoordinate2D), nil for a track. Only its streets, without what is
// driven at the places it joins.
- (nullable NSData *)coordinatesForLegAtIndex:(NSUInteger)index;
// Where those streets begin and end, in meters along the route.
- (void)getStreetStart:(double *)start end:(double *)end ofLegAtIndex:(NSUInteger)index;
// The same path with what is known about its roads, and with the traffic: seconds or NAN per leg.
- (instancetype)routeWithRoad:(nullable LSRoadData *)road;
- (nullable instancetype)routeWithTrafficTimes:(NSArray<NSNumber *> *)times date:(NSDate *)date;
// The wait of its own the stop at an index of stopDistances has, or NAN. 0 at a drive-thru, whose
// stops are on its lane.
- (double)ownWaitAtStopIndex:(NSUInteger)index;
// Same points and stops, so playback can carry over from one route to the other.
- (BOOL)hasSamePathAs:(nullable LSRoute *)route;
// A leg's streets, to build the route again without looking that leg up.
- (nullable LSRouteLegPath *)pathForLegAtIndex:(NSUInteger)index;
@end

NS_ASSUME_NONNULL_END
