#import "LSRoadData.h"
#include <math.h>
#include <string.h>

// Valhalla takes 200 km a request; shorter ones answer sooner and lose less when one fails.
static const double kLSPieceLength = 80000.0;
static const double kLSSampleStep = 40.0;
static const double kLSRoadEarthRadius = 6371008.8;
static const NSUInteger kLSMostEntries = 50000;

static id LSRoadNumber(id value) {
    return [value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]) ? value : nil;
}

static id LSRoadValue(id dictionary, NSString *key) {
    return [dictionary isKindOfClass:NSDictionary.class] ? [dictionary objectForKey:key] : nil;
}

static NSArray *LSRoadArray(id value) { return [value isKindOfClass:NSArray.class] ? value : @[]; }

// The numbers of one entry of a stored list, or NO when one is missing.
static BOOL LSRoadEntry(id entry, double *values, NSUInteger count) {
    if (![entry isKindOfClass:NSArray.class] || [entry count] < count) return NO;
    for (NSUInteger index = 0; index < count; index++) {
        id number = LSRoadNumber([entry objectAtIndex:index]);
        if (!number) return NO;
        values[index] = [number doubleValue];
    }
    return YES;
}

static double LSRoadRounded(double value) { return round(value * 10.0) / 10.0; }

@implementation LSRoadData

+ (instancetype)dataWithLimits:(NSData *)limits marks:(NSData *)marks tunnels:(NSData *)tunnels signs:(BOOL)signs date:(NSDate *)date {
    LSRoadData *data = [[self alloc] init];
    NSMutableData *limitData = [NSMutableData dataWithData:limits], *markData = [NSMutableData dataWithData:marks], *tunnelData = [NSMutableData dataWithData:tunnels];
    LSRoadLimit *limitValues = limitData.mutableBytes;
    for (NSUInteger index = 0; index < limitData.length / sizeof(LSRoadLimit); index++) {
        limitValues[index].start = LSRoadRounded(limitValues[index].start);
        limitValues[index].end = LSRoadRounded(limitValues[index].end);
        limitValues[index].kmh = LSRoadRounded(limitValues[index].kmh);
    }
    LSRoadMark *markValues = markData.mutableBytes;
    for (NSUInteger index = 0; index < markData.length / sizeof(LSRoadMark); index++) markValues[index].at = LSRoadRounded(markValues[index].at);
    LSRoadTunnel *tunnelValues = tunnelData.mutableBytes;
    for (NSUInteger index = 0; index < tunnelData.length / sizeof(LSRoadTunnel); index++) {
        tunnelValues[index].start = LSRoadRounded(tunnelValues[index].start);
        tunnelValues[index].end = LSRoadRounded(tunnelValues[index].end);
    }
    data->_limits = [limitData copy];
    data->_marks = [markData copy];
    data->_tunnels = [tunnelData copy];
    data->_hasSigns = signs;
    data->_date = [(date ?: [NSDate date]) copy];
    return data;
}
- (NSData *)limits { return _limits; }
- (NSData *)marks { return _marks; }
- (NSData *)tunnels { return _tunnels; }
- (BOOL)hasSigns { return _hasSigns; }
- (BOOL)isPartial { return _partial; }
- (BOOL)isComplete { return _hasSigns && !_partial; }
- (instancetype)partialData {
    LSRoadData *data = [LSRoadData dataWithLimits:_limits marks:_marks tunnels:_tunnels signs:_hasSigns date:_date];
    data->_partial = YES;
    return data;
}
- (NSDate *)date { return _date; }

- (NSUInteger)countOfKind:(int)kind {
    const LSRoadMark *marks = _marks.bytes;
    NSUInteger count = 0;
    for (NSUInteger index = 0; index < _marks.length / sizeof(LSRoadMark); index++) if (marks[index].kind == kind) count++;
    return count;
}
- (NSUInteger)tunnelCount { return _tunnels.length / sizeof(LSRoadTunnel); }

- (double)distancePosted:(BOOL)posted {
    const LSRoadLimit *limits = _limits.bytes;
    double sum = 0;
    for (NSUInteger index = 0; index < _limits.length / sizeof(LSRoadLimit); index++) {
        if (limits[index].posted || !posted) sum += limits[index].end - limits[index].start;
    }
    return sum;
}
- (double)postedDistance { return [self distancePosted:YES]; }
- (double)knownDistance { return [self distancePosted:NO]; }

+ (instancetype)dataByJoining:(NSArray<LSRoadData *> *)parts offsets:(NSArray<NSNumber *> *)offsets {
    if (!parts.count || parts.count != offsets.count) return nil;
    NSMutableData *limits = [NSMutableData data], *marks = [NSMutableData data], *tunnels = [NSMutableData data];
    BOOL signs = YES, partial = NO;
    NSDate *date = nil;
    for (NSUInteger part = 0; part < parts.count; part++) {
        LSRoadData *road = [parts objectAtIndex:part];
        double offset = [[offsets objectAtIndex:part] doubleValue];
        const LSRoadLimit *limitValues = road->_limits.bytes;
        for (NSUInteger index = 0; index < road->_limits.length / sizeof(LSRoadLimit); index++) {
            LSRoadLimit limit = limitValues[index];
            limit.start += offset;
            limit.end += offset;
            [limits appendBytes:&limit length:sizeof limit];
        }
        const LSRoadMark *markValues = road->_marks.bytes;
        for (NSUInteger index = 0; index < road->_marks.length / sizeof(LSRoadMark); index++) {
            LSRoadMark mark = markValues[index];
            mark.at += offset;
            [marks appendBytes:&mark length:sizeof mark];
        }
        const LSRoadTunnel *tunnelValues = road->_tunnels.bytes;
        for (NSUInteger index = 0; index < road->_tunnels.length / sizeof(LSRoadTunnel); index++) {
            LSRoadTunnel tunnel = tunnelValues[index];
            tunnel.start += offset;
            tunnel.end += offset;
            LSRoadTunnel *last = tunnels.length ? (LSRoadTunnel *)((uint8_t *)tunnels.mutableBytes + tunnels.length) - 1 : NULL;
            // One tunnel cut in two by the pieces.
            if (last && tunnel.start - last->end < 60.0) last->end = tunnel.end;
            else [tunnels appendBytes:&tunnel length:sizeof tunnel];
        }
        signs = signs && road->_hasSigns;
        partial = partial || road->_partial;
        if (!date || [road->_date compare:date] == NSOrderedAscending) date = road->_date;
    }
    LSRoadData *joined = [self dataWithLimits:limits marks:marks tunnels:tunnels signs:signs date:date];
    joined->_partial = partial;
    return joined;
}

- (NSDictionary *)dictionaryRepresentation {
    NSMutableArray *limits = [NSMutableArray array], *marks = [NSMutableArray array], *tunnels = [NSMutableArray array];
    const LSRoadLimit *limitValues = _limits.bytes;
    for (NSUInteger index = 0; index < _limits.length / sizeof(LSRoadLimit); index++) {
        LSRoadLimit limit = limitValues[index];
        [limits addObject:@[@(limit.start), @(limit.end), @(limit.kmh), @(limit.posted ? 1 : 0)]];
    }
    const LSRoadMark *markValues = _marks.bytes;
    for (NSUInteger index = 0; index < _marks.length / sizeof(LSRoadMark); index++) {
        [marks addObject:@[@(markValues[index].at), @(markValues[index].kind)]];
    }
    const LSRoadTunnel *tunnelValues = _tunnels.bytes;
    for (NSUInteger index = 0; index < _tunnels.length / sizeof(LSRoadTunnel); index++) {
        [tunnels addObject:@[@(tunnelValues[index].start), @(tunnelValues[index].end)]];
    }
    NSMutableDictionary *dictionary = [NSMutableDictionary dictionaryWithObjectsAndKeys:limits, @"limits", marks, @"marks", tunnels, @"tunnels",
        [NSNumber numberWithBool:_hasSigns], @"signs", @(_date.timeIntervalSince1970), @"at", nil];
    if (_partial) [dictionary setObject:[NSNumber numberWithBool:YES] forKey:@"partial"];
    return dictionary;
}

+ (instancetype)dataFromDictionary:(id)dictionary {
    if (![dictionary isKindOfClass:NSDictionary.class]) return nil;
    NSMutableData *limits = [NSMutableData data], *marks = [NSMutableData data], *tunnels = [NSMutableData data];
    double reached = 0;
    for (id entry in LSRoadArray([dictionary objectForKey:@"limits"])) {
        double values[4];
        // Overlapping or backward sections would send the location back; they are left out.
        if (!LSRoadEntry(entry, values, 4) || values[0] < reached - 0.2 || !(values[1] > values[0]) || values[2] < 1 || values[2] > 300) continue;
        LSRoadLimit limit = {values[0], values[1], values[2], values[3] != 0};
        [limits appendBytes:&limit length:sizeof limit];
        reached = values[1];
        if (limits.length / sizeof limit >= kLSMostEntries) break;
    }
    reached = 0;
    for (id entry in LSRoadArray([dictionary objectForKey:@"marks"])) {
        double values[2];
        if (!LSRoadEntry(entry, values, 2) || values[0] < reached || values[1] < LSMotionHaltLight || values[1] > LSMotionHaltGate) continue;
        LSRoadMark mark = {values[0], (int)values[1]};
        [marks appendBytes:&mark length:sizeof mark];
        reached = values[0];
        if (marks.length / sizeof mark >= kLSMostEntries) break;
    }
    reached = 0;
    for (id entry in LSRoadArray([dictionary objectForKey:@"tunnels"])) {
        double values[2];
        if (!LSRoadEntry(entry, values, 2) || values[0] < reached || !(values[1] > values[0])) continue;
        LSRoadTunnel tunnel = {values[0], values[1]};
        [tunnels appendBytes:&tunnel length:sizeof tunnel];
        reached = values[1];
        if (tunnels.length / sizeof tunnel >= kLSMostEntries) break;
    }
    id signs = [dictionary objectForKey:@"signs"], at = LSRoadNumber([dictionary objectForKey:@"at"]);
    LSRoadData *data = [self dataWithLimits:limits marks:marks tunnels:tunnels signs:[signs isKindOfClass:NSNumber.class] && [signs boolValue]
                                       date:at ? [NSDate dateWithTimeIntervalSince1970:[at doubleValue]] : nil];
    id partial = [dictionary objectForKey:@"partial"];
    data->_partial = [partial isKindOfClass:NSNumber.class] && [partial boolValue];
    return data;
}
@end

@implementation LSRoadPiece

+ (NSArray<LSRoadPiece *> *)piecesForCoordinates:(NSData *)coordinates {
    NSUInteger count = coordinates.length / (2 * sizeof(double));
    if (count < 2) return @[];
    const double *pairs = coordinates.bytes;
    NSMutableData *latitudes = [NSMutableData dataWithLength:count * sizeof(double)];
    NSMutableData *longitudes = [NSMutableData dataWithLength:count * sizeof(double)];
    NSMutableData *cumulative = [NSMutableData dataWithLength:count * sizeof(double)];
    double *lat = latitudes.mutableBytes, *lon = longitudes.mutableBytes, *along = cumulative.mutableBytes;
    const double radians = M_PI / 180.0;
    for (NSUInteger index = 0; index < count; index++) {
        lat[index] = pairs[2 * index];
        lon[index] = pairs[2 * index + 1];
        if (!isfinite(lat[index]) || !isfinite(lon[index])) return @[];
        if (!index) continue;
        double dLat = (lat[index] - lat[index - 1]) * radians, dLon = remainder(lon[index] - lon[index - 1], 360.0) * radians;
        double s = sin(dLat / 2) * sin(dLat / 2) + cos(lat[index - 1] * radians) * cos(lat[index] * radians) * sin(dLon / 2) * sin(dLon / 2);
        along[index] = along[index - 1] + 2.0 * kLSRoadEarthRadius * atan2(sqrt(s), sqrt(fmax(0.0, 1.0 - s)));
    }
    double total = along[count - 1];
    if (!(total > 1.0)) return @[];
    NSUInteger parts = (NSUInteger)ceil(total / kLSPieceLength);
    NSMutableArray<LSRoadPiece *> *pieces = [NSMutableArray arrayWithCapacity:parts];
    for (NSUInteger part = 0; part < parts; part++) {
        LSRoadPiece *piece = [[self alloc] init];
        piece->_latitudes = [latitudes copy];
        piece->_longitudes = [longitudes copy];
        piece->_cumulative = [cumulative copy];
        piece->_count = count;
        piece->_from = total * part / parts;
        piece->_to = part + 1 == parts ? total : total * (part + 1) / parts;
        [pieces addObject:piece];
    }
    return pieces;
}

- (double)length { return _to - _from; }

- (NSData *)matchBody {
    const double *lat = _latitudes.bytes, *lon = _longitudes.bytes, *along = _cumulative.bytes;
    size_t count = LSRoadSamplePath(lat, lon, along, _count, _from, _to, kLSSampleStep, NULL, NULL, NULL);
    NSMutableData *at = [NSMutableData dataWithLength:count * sizeof(double)];
    NSMutableData *latitudes = [NSMutableData dataWithLength:count * sizeof(double)], *longitudes = [NSMutableData dataWithLength:count * sizeof(double)];
    LSRoadSamplePath(lat, lon, along, _count, _from, _to, kLSSampleStep, at.mutableBytes, latitudes.mutableBytes, longitudes.mutableBytes);
    _sampleDistances = [at copy];
    NSMutableData *text = [NSMutableData dataWithLength:count * 24 + 1];
    LSRoadEncodePolyline(latitudes.bytes, longitudes.bytes, count, text.mutableBytes, text.length);
    NSString *line = [NSString stringWithUTF8String:text.bytes] ?: @"";
    NSDictionary *body = @{
        @"encoded_polyline": line, @"costing": @"auto", @"shape_match": @"map_snap",
        @"filters": @{ @"action": @"include", @"attributes": @[ @"edge.length", @"edge.speed", @"edge.speed_limit", @"edge.tunnel",
            @"edge.traffic_signal", @"edge.way_id", @"node.traffic_signal", @"matched.type", @"matched.edge_index", @"matched.distance_along_edge" ] } };
    return [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL] ?: [NSData data];
}

- (BOOL)readMatch:(id)json {
    NSArray *edges = LSRoadArray(LSRoadValue(json, @"edges")), *points = LSRoadArray(LSRoadValue(json, @"matched_points"));
    NSUInteger edgeCount = edges.count, pointCount = points.count;
    // One answer per point asked for, or there is no telling where along the route they lie.
    if (!edgeCount || !pointCount || pointCount != _sampleDistances.length / sizeof(double)) return NO;
    double scale = [LSRoadValue(json, @"units") isEqual:@"miles"] ? 1609.344 : 1000.0, speedScale = scale / 1000.0;
    NSMutableData *edgeData = [NSMutableData dataWithLength:edgeCount * sizeof(LSRoadEdge)];
    LSRoadEdge *values = edgeData.mutableBytes;
    NSMutableArray *ways = [NSMutableArray arrayWithCapacity:edgeCount];
    for (NSUInteger index = 0; index < edgeCount; index++) {
        id edge = [edges objectAtIndex:index];
        id length = LSRoadNumber(LSRoadValue(edge, @"length")), limit = LSRoadValue(edge, @"speed_limit"), speed = LSRoadNumber(LSRoadValue(edge, @"speed"));
        id way = LSRoadNumber(LSRoadValue(edge, @"way_id")), light = LSRoadValue(edge, @"traffic_signal"), node = LSRoadValue(LSRoadValue(edge, @"end_node"), @"traffic_signal");
        id tunnel = LSRoadValue(edge, @"tunnel");
        LSRoadEdge value = {length ? [length doubleValue] * scale : 0, NAN, speed ? [speed doubleValue] * speedScale : NAN, NO, NO};
        // "unlimited" is a limit too: none.
        if ([limit isKindOfClass:NSString.class] && [limit isEqual:@"unlimited"]) value.limit = 1000;
        else if (LSRoadNumber(limit) && [limit doubleValue] > 0) value.limit = [limit doubleValue] * speedScale;
        value.tunnel = [tunnel isKindOfClass:NSNumber.class] && [tunnel boolValue];
        value.light = ([light isKindOfClass:NSNumber.class] && [light boolValue]) || ([node isKindOfClass:NSNumber.class] && [node boolValue]);
        values[index] = value;
        [ways addObject:way ?: @0];
    }
    NSMutableData *sampleData = [NSMutableData dataWithLength:pointCount * sizeof(LSRoadSample)];
    LSRoadSample *samples = sampleData.mutableBytes;
    const double *at = _sampleDistances.bytes;
    for (NSUInteger index = 0; index < pointCount; index++) {
        id point = [points objectAtIndex:index];
        id edge = LSRoadNumber(LSRoadValue(point, @"edge_index")), along = LSRoadNumber(LSRoadValue(point, @"distance_along_edge"));
        BOOL unmatched = [LSRoadValue(point, @"type") isEqual:@"unmatched"];
        double number = edge ? [edge doubleValue] : -1;
        samples[index] = (LSRoadSample){at[index], !unmatched && number >= 0 && number < edgeCount ? (long)number : -1, along ? [along doubleValue] : 0};
    }
    NSMutableData *starts = [NSMutableData dataWithLength:edgeCount * sizeof(double)], *ends = [NSMutableData dataWithLength:edgeCount * sizeof(double)];
    LSRoadPlaceEdges(samples, pointCount, values, edgeCount, starts.mutableBytes, ends.mutableBytes);
    const double *startValues = starts.bytes;
    BOOL any = NO;
    for (NSUInteger index = 0; index < edgeCount && !any; index++) any = isfinite(startValues[index]);
    if (!any) return NO;
    _edges = [edgeData copy];
    _starts = [starts copy];
    _ends = [ends copy];
    _ways = [ways copy];
    return YES;
}

- (NSString *)nodeQuery {
    NSMutableSet *seen = [NSMutableSet set];
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    const double *starts = _starts.bytes, *ends = _ends.bytes;
    for (NSUInteger index = 0; index < _ways.count; index++) {
        NSNumber *way = [_ways objectAtIndex:index];
        if (way.longLongValue <= 0 || !(ends[index] > starts[index]) || [seen containsObject:way]) continue;
        [seen addObject:way];
        [ids addObject:[NSString stringWithFormat:@"%lld", way.longLongValue]];
    }
    if (!ids.count) return nil;
    return [NSString stringWithFormat:@"[out:json][timeout:20];way(id:%@);node(w)[~\"^(highway|barrier)$\"~\"^(traffic_signals|stop|gate|lift_gate|swing_gate|sliding_gate)$\"];out;",
            [ids componentsJoinedByString:@","]];
}

// What a node asks of a driver, or NO when it asks nothing.
static BOOL LSRoadReadNode(id element, LSRoadNode *node) {
    id lat = LSRoadNumber(LSRoadValue(element, @"lat")), lon = LSRoadNumber(LSRoadValue(element, @"lon")), tags = LSRoadValue(element, @"tags");
    if (!lat || !lon || ![tags isKindOfClass:NSDictionary.class]) return NO;
    id highway = [tags objectForKey:@"highway"], direction = nil;
    node->latitude = [lat doubleValue];
    node->longitude = [lon doubleValue];
    if ([highway isEqual:@"traffic_signals"]) {
        // Lights that hold nobody up in normal traffic.
        NSArray *others = @[ @"ramp_meter", @"emergency", @"blinker", @"blink_mode", @"bus_priority", @"continuous_green" ];
        id type = [tags objectForKey:@"traffic_signals"];
        if (type && [others containsObject:type]) return NO;
        node->kind = LSMotionHaltLight;
        direction = [tags objectForKey:@"traffic_signals:direction"] ?: [tags objectForKey:@"direction"];
    } else if ([highway isEqual:@"stop"]) {
        node->kind = LSMotionHaltStopSign;
        direction = [tags objectForKey:@"direction"];
        // On the junction without a side, "minor" means the street that crosses.
        if (!direction && [[tags objectForKey:@"stop"] isEqual:@"minor"]) return NO;
    } else if ([tags objectForKey:@"barrier"]) {
        node->kind = LSMotionHaltGate;
        // One that stands open is just a gateway.
        if ([[tags objectForKey:@"open"] isEqual:@"yes"] || [[tags objectForKey:@"locked"] isEqual:@"no"]) return NO;
    } else {
        return NO;
    }
    node->oneWay = [direction isEqual:@"forward"] || [direction isEqual:@"backward"];
    return YES;
}

- (BOOL)readNodes:(id)json {
    NSArray *elements = LSRoadValue(json, @"elements");
    // A server that ran out of time answers with a remark instead.
    if (![elements isKindOfClass:NSArray.class] || !_edges || (!elements.count && LSRoadValue(json, @"remark"))) return NO;
    NSMutableData *nodes = [NSMutableData data];
    for (id element in elements) {
        LSRoadNode node = {0, 0, 0, NO};
        if (LSRoadReadNode(element, &node)) [nodes appendBytes:&node length:sizeof node];
    }
    NSUInteger edgeCount = _edges.length / sizeof(LSRoadEdge);
    NSMutableData *junctions = [NSMutableData data];
    const double *ends = _ends.bytes;
    double last = -INFINITY;
    for (NSUInteger index = 0; index < edgeCount; index++) {
        if (!isfinite(ends[index]) || ends[index] <= last) continue;
        last = ends[index];
        [junctions appendBytes:&last length:sizeof last];
    }
    NSUInteger maximum = nodes.length / sizeof(LSRoadNode) * 4;
    NSMutableData *marks = [NSMutableData dataWithLength:maximum * sizeof(LSRoadMark)];
    size_t count = LSRoadPlaceNodes(nodes.bytes, nodes.length / sizeof(LSRoadNode), _latitudes.bytes, _longitudes.bytes, _cumulative.bytes, _count,
                                    _from, _to, junctions.bytes, junctions.length / sizeof(double), marks.mutableBytes, maximum);
    marks.length = count * sizeof(LSRoadMark);
    _nodeMarks = [marks copy];
    return YES;
}

- (LSRoadData *)roadData {
    NSUInteger edgeCount = _edges.length / sizeof(LSRoadEdge);
    NSMutableData *limits = [NSMutableData dataWithLength:edgeCount * sizeof(LSRoadLimit)];
    NSMutableData *tunnels = [NSMutableData dataWithLength:edgeCount * sizeof(LSRoadTunnel)];
    NSMutableData *marks;
    limits.length = LSRoadLimits(_edges.bytes, _starts.bytes, _ends.bytes, edgeCount, limits.mutableBytes) * sizeof(LSRoadLimit);
    tunnels.length = LSRoadTunnels(_edges.bytes, _starts.bytes, _ends.bytes, edgeCount, tunnels.mutableBytes) * sizeof(LSRoadTunnel);
    if (_nodeMarks) {
        marks = [_nodeMarks mutableCopy];
    } else {
        marks = [NSMutableData dataWithLength:edgeCount * sizeof(LSRoadMark)];
        marks.length = LSRoadLights(_edges.bytes, _starts.bytes, _ends.bytes, edgeCount, marks.mutableBytes) * sizeof(LSRoadMark);
    }
    const double *along = _cumulative.bytes;
    marks.length = LSRoadTidyMarks(marks.mutableBytes, marks.length / sizeof(LSRoadMark), along[_count - 1]) * sizeof(LSRoadMark);
    return [LSRoadData dataWithLimits:limits marks:marks tunnels:tunnels signs:_nodeMarks != nil date:nil];
}
@end
