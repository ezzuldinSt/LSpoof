#import <Foundation/Foundation.h>
#import "LSRoadMatch.h"

NS_ASSUME_NONNULL_BEGIN

// What OpenStreetMap knows about the roads a route drives on: speed limits, traffic lights, stop
// signs, gates and tunnels, all in meters along the route. Immutable. Foundation only, so it can
// be tested on Linux, which is also why the instance variables are declared here.
//   { "limits": [ [start, end, km/h, 1 when posted] ], "marks": [ [at, kind] ],
//     "tunnels": [ [start, end] ], "signs": true, "partial": true (optional), "at": unix seconds }
// Everything is kept to a tenth of a meter, in memory as on disk: a route read back has its lights
// at the very same places, and with them the same ones red.
@interface LSRoadData : NSObject {
@private
    NSData *_limits;
    NSData *_marks;
    NSData *_tunnels;
    NSDate *_date;
    BOOL _hasSigns;
    BOOL _partial;
}
+ (instancetype)dataWithLimits:(NSData *)limits marks:(NSData *)marks tunnels:(NSData *)tunnels signs:(BOOL)signs date:(nullable NSDate *)date;
// LSRoadLimit, LSRoadMark and LSRoadTunnel values in order along the route.
- (NSData *)limits;
- (NSData *)marks;
- (NSData *)tunnels;
// NO when only the lights are known: the stop signs and gates could not be looked up.
- (BOOL)hasSigns;
// Part of the way could not be looked up.
- (BOOL)isPartial;
- (instancetype)partialData;
// Nothing is missing that asking again could bring.
- (BOOL)isComplete;
- (NSDate *)date;
- (NSUInteger)countOfKind:(int)kind;
- (NSUInteger)tunnelCount;
// Meters with a posted limit, and with any speed at all.
- (double)postedDistance;
- (double)knownDistance;
// The parts of a route put together, each moved along by its offset in meters.
+ (nullable instancetype)dataByJoining:(NSArray<LSRoadData *> *)parts offsets:(NSArray<NSNumber *> *)offsets;
- (NSDictionary *)dictionaryRepresentation;
+ (nullable instancetype)dataFromDictionary:(nullable id)dictionary;
@end

// One stretch of a driving leg, short enough for one request to each map server, from the
// questions to ask to the answers laid along the leg.
@interface LSRoadPiece : NSObject {
@private
    NSData *_latitudes;
    NSData *_longitudes;
    NSData *_cumulative;
    NSUInteger _count;
    double _from;
    double _to;
    NSData *_sampleDistances;
    NSData *_edges;
    NSData *_starts;
    NSData *_ends;
    NSArray *_ways;
    NSData *_nodeMarks;
}
// Cuts a line of latitude, longitude pairs (host doubles) into pieces.
+ (NSArray<LSRoadPiece *> *)piecesForCoordinates:(NSData *)coordinates;
- (double)length;
// The body for Valhalla's trace_attributes. Holds nothing but the line.
- (NSData *)matchBody;
// NO when the answer holds no usable street.
- (BOOL)readMatch:(nullable id)json;
// The Overpass query for the lights, stop signs and gates on the matched streets, or nil.
- (nullable NSString *)nodeQuery;
- (BOOL)readNodes:(nullable id)json;
// What was read, in meters along the leg.
- (LSRoadData *)roadData;
@end

NS_ASSUME_NONNULL_END
