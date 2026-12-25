#import <Foundation/Foundation.h>
#include "LSManoeuvre.h"

NS_ASSUME_NONNULL_BEGIN

// What kind of place a stop or destination is (#34), when it is more than a point to pass: a
// parking garage to go up in, a drive-thru to go around, a gate to wait at. Immutable. Foundation
// only, so it can be tested on Linux, which is also why the instance variables are declared here.
//   { "kind": "garage" | "drive-thru" | "gate", "floors": 1 to 10 (garage), "clockwise": true (optional),
//     "shape": true when OpenStreetMap was asked about it, then optionally
//     "outline": [ lat, lon, lat, lon, … ] of the building, "lane": the same for a drive-thru's lane,
//     "oneWay": true when the lane may only be driven in that order }
@interface LSPlaceVisit : NSObject <NSCopying> {
@private
    int _kind;
    int _floors;
    BOOL _clockwise;
    BOOL _shapeKnown;
    NSData *_outline;
    NSData *_lane;
    BOOL _laneIsOneWay;
}
// nil for LSVisitPlain and kinds this version does not know.
+ (nullable instancetype)visitWithKind:(int)kind floors:(int)floors clockwise:(BOOL)clockwise;
- (int)kind;
// The floor to park on, 1 to 10; 1 for anything but a garage.
- (int)floors;
- (BOOL)isClockwise;
// It adds a path of its own to the route: a garage or a drive-thru.
- (BOOL)hasPath;
// LSRouteCoordinate values, or nil: the building's outline, and the lane of a drive-thru.
- (nullable NSData *)outline;
- (nullable NSData *)lane;
- (BOOL)laneIsOneWay;
// The map was asked about the place, whether or not it knew more.
- (BOOL)isShapeKnown;
// The same visit with another one's shape, when that is of the same kind; nil takes the shape away.
- (instancetype)visitWithShapeOf:(nullable LSPlaceVisit *)other;
- (NSDictionary *)dictionaryRepresentation;
+ (nullable instancetype)visitFromDictionary:(nullable id)dictionary;

// The Overpass query for the building, and for a drive-thru its lane; nil for a gate.
- (nullable NSString *)shapeQueryAtLatitude:(double)latitude longitude:(double)longitude;
// The visit with what the answer says; nil when the answer is unusable.
- (nullable instancetype)visitByReadingShape:(nullable id)json latitude:(double)latitude longitude:(double)longitude;
@end

// The points of a route whose places have paths of their own: the streets of each leg, and between
// them what is driven at the places.
@interface LSVisitedPath : NSObject {
@private
    NSMutableData *_points;
    NSMutableArray<NSNumber *> *_legEnds;
    NSMutableArray<NSNumber *> *_marks;
    NSMutableData *_parts;
}
// streets: LSRouteCoordinate values per leg. places: one LSRouteCoordinate per place, one more than
// there are legs. visits: an LSPlaceVisit or NSNull per place. goesOn: per place, whether the leg
// that leaves it is travelled like the one that came; a car is driven down again, but nobody walks
// down the ramps.
+ (nullable instancetype)pathWithStreets:(NSArray<NSData *> *)streets places:(NSData *)places visits:(NSArray *)visits goesOn:(NSArray<NSNumber *> *)goesOn;
- (NSData *)points;
// The number of the last point of every leg but the last one.
- (NSArray<NSNumber *> *)legEnds;
// The points whose distance along the route the parts need. They must survive any thinning.
- (NSArray<NSNumber *> *)marks;
// LSManoeuvre values once those distances are known, one for each of marks. nil without parts.
- (nullable NSData *)manoeuvresWithDistances:(NSArray<NSNumber *> *)distances;
@end

// LSManoeuvre values in a form for property lists and JSON, and back; the way back checks them
// against the length of the route.
FOUNDATION_EXPORT NSArray<NSArray<NSNumber *> *> *LSManoeuvreList(NSData * _Nullable manoeuvres);
FOUNDATION_EXPORT NSData * _Nullable LSManoeuvresFromList(id _Nullable list, double total);

NS_ASSUME_NONNULL_END
