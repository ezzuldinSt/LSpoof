#include "LSRoadMatch.h"
#include <math.h>
#include <stdint.h>
#include <stdlib.h>

static const double kLSPi = 3.14159265358979323846;
static const double kLSMetersPerDegree = 111194.9;
// A road without any limit, such as parts of the Autobahn, is driven at the advised speed.
static const double kLSUnlimitedKmh = 130.0;
// A section shorter than this is no reason to speed up, nor, without a sign, to slow down.
static const double kLSShortSection = 60.0;
static const double kLSShortestTunnel = 80.0, kLSTunnelGap = 60.0;
// How far off the line a light can be drawn, e.g. at the kerb.
static const double kLSNodeReach = 15.0;
static const double kLSAtJunction = 3.0, kLSNearJunction = 60.0;
static const double kLSSameLights = 60.0, kLSSameSign = 25.0, kLSSameGate = 120.0;

size_t LSRoadSamplePath(const double *latitude, const double *longitude, const double *cumulative, size_t count,
                        double from, double to, double step, double *at, double *latitudeOut, double *longitudeOut) {
    if (!latitude || !longitude || !cumulative || count < 2 || !(step > 0.0)) return 0;
    from = fmax(0.0, from);
    to = fmin(to, cumulative[count - 1]);
    if (!(to > from)) return 0;
    size_t parts = (size_t)ceil((to - from) / step - 1e-9);
    if (parts < 1) parts = 1;
    if (!at || !latitudeOut || !longitudeOut) return parts + 1;
    size_t segment = 1;
    for (size_t index = 0; index <= parts; index++) {
        double distance = index == parts ? to : from + (to - from) * (double)index / (double)parts;
        while (segment + 1 < count && cumulative[segment] < distance) segment++;
        double length = cumulative[segment] - cumulative[segment - 1];
        double share = length > 0.0 ? (distance - cumulative[segment - 1]) / length : 0.0;
        share = share < 0.0 ? 0.0 : (share > 1.0 ? 1.0 : share);
        double turn = remainder(longitude[segment] - longitude[segment - 1], 360.0);
        at[index] = distance;
        latitudeOut[index] = latitude[segment - 1] + (latitude[segment] - latitude[segment - 1]) * share;
        longitudeOut[index] = remainder(longitude[segment - 1] + turn * share, 360.0);
    }
    return parts + 1;
}

static size_t LSRoadEncodeValue(int64_t value, char *out) {
    uint64_t bits = value < 0 ? ~((uint64_t)value << 1) : (uint64_t)value << 1;
    size_t length = 0;
    while (bits >= 0x20) { out[length++] = (char)((0x20 | (bits & 0x1f)) + 63); bits >>= 5; }
    out[length++] = (char)(bits + 63);
    return length;
}

size_t LSRoadEncodePolyline(const double *latitude, const double *longitude, size_t count, char *out, size_t size) {
    if (!latitude || !longitude || !out || size < count * 24 + 1) return 0;
    int64_t lastLatitude = 0, lastLongitude = 0;
    size_t length = 0;
    for (size_t index = 0; index < count; index++) {
        int64_t lat = llround(latitude[index] * 1e6), lon = llround(longitude[index] * 1e6);
        length += LSRoadEncodeValue(lat - lastLatitude, out + length);
        length += LSRoadEncodeValue(lon - lastLongitude, out + length);
        lastLatitude = lat;
        lastLongitude = lon;
    }
    out[length] = 0;
    return length;
}

static double LSRoadShare(double value) { return value < 0.0 || !isfinite(value) ? 0.0 : (value > 1.0 ? 1.0 : value); }

void LSRoadPlaceEdges(const LSRoadSample *samples, size_t sampleCount, const LSRoadEdge *edges, size_t edgeCount,
                      double *starts, double *ends) {
    if (!edges || !starts || !ends) return;
    for (size_t index = 0; index < edgeCount; index++) starts[index] = ends[index] = NAN;
    long last = -1;
    for (size_t index = 0; index < sampleCount; index++) {
        const LSRoadSample *here = &samples[index];
        if (here->edge < 0 || (size_t)here->edge >= edgeCount) { last = -1; continue; }
        const LSRoadSample *before = last >= 0 ? &samples[last] : NULL;
        if (!before || here->edge < before->edge) {
            // The first point after a part the map does not know.
            if (!isfinite(starts[here->edge])) starts[here->edge] = here->at;
        } else if (here->edge > before->edge) {
            // Between the two points lie the rest of one edge, any whole edges, and a part of the
            // next; the route's own meters are shared out by their lengths.
            double rest = edges[before->edge].length * (1.0 - LSRoadShare(before->along)), total = rest;
            for (long edge = before->edge + 1; edge < here->edge; edge++) total += edges[edge].length;
            total += edges[here->edge].length * LSRoadShare(here->along);
            double covered = rest;
            for (long edge = before->edge; edge < here->edge; edge++) {
                double share = total > 0.0 ? covered / total : 1.0;
                double boundary = before->at + (here->at - before->at) * LSRoadShare(share);
                ends[edge] = boundary;
                starts[edge + 1] = boundary;
                covered += edges[edge + 1].length;
            }
        }
        if (!isfinite(ends[here->edge]) || ends[here->edge] < here->at) ends[here->edge] = here->at;
        last = (long)index;
    }
}

static bool LSRoadPlaced(const double *starts, const double *ends, size_t index) {
    return isfinite(starts[index]) && isfinite(ends[index]) && ends[index] > starts[index];
}

static size_t LSRoadJoinLimits(LSRoadLimit *limits, size_t count) {
    size_t kept = 0;
    for (size_t index = 0; index < count; index++) {
        LSRoadLimit *last = kept ? &limits[kept - 1] : NULL;
        if (last && fabs(last->kmh - limits[index].kmh) < 0.5 && limits[index].start - last->end < 1.0) {
            // Mostly posted counts as posted.
            if (limits[index].posted && limits[index].end - limits[index].start > last->end - last->start) last->posted = true;
            last->end = limits[index].end;
        } else {
            limits[kept++] = limits[index];
        }
    }
    return kept;
}

size_t LSRoadLimits(const LSRoadEdge *edges, const double *starts, const double *ends, size_t edgeCount, LSRoadLimit *out) {
    if (!edges || !starts || !ends || !out) return 0;
    size_t count = 0;
    for (size_t index = 0; index < edgeCount; index++) {
        if (!LSRoadPlaced(starts, ends, index)) continue;
        double limit = edges[index].limit, speed = edges[index].speed;
        bool posted = limit > 0.0;
        double kmh = posted ? fmin(limit, kLSUnlimitedKmh) : (speed > 0.0 && isfinite(speed) ? fmax(10.0, fmin(speed, 110.0)) : NAN);
        if (!isfinite(kmh)) continue;
        out[count++] = (LSRoadLimit){starts[index], ends[index], kmh, posted};
    }
    count = LSRoadJoinLimits(out, count);
    for (size_t index = 1; index + 1 < count; index++) {
        if (out[index].end - out[index].start >= kLSShortSection) continue;
        if (out[index].start - out[index - 1].end >= 1.0 || out[index + 1].start - out[index].end >= 1.0) continue;
        double before = out[index - 1].kmh, after = out[index + 1].kmh;
        if (out[index].kmh > fmax(before, after)) out[index].kmh = fmax(before, after);
        else if (!out[index].posted && out[index].kmh < fmin(before, after)) out[index].kmh = fmin(before, after);
    }
    return LSRoadJoinLimits(out, count);
}

size_t LSRoadTunnels(const LSRoadEdge *edges, const double *starts, const double *ends, size_t edgeCount, LSRoadTunnel *out) {
    if (!edges || !starts || !ends || !out) return 0;
    size_t count = 0;
    for (size_t index = 0; index < edgeCount; index++) {
        if (!edges[index].tunnel || !LSRoadPlaced(starts, ends, index)) continue;
        // A gap of a few car lengths is not enough for a new fix.
        if (count && starts[index] - out[count - 1].end < kLSTunnelGap) out[count - 1].end = ends[index];
        else out[count++] = (LSRoadTunnel){starts[index], ends[index]};
    }
    size_t kept = 0;
    for (size_t index = 0; index < count; index++) if (out[index].end - out[index].start >= kLSShortestTunnel) out[kept++] = out[index];
    return kept;
}

// The line to wait at lies before the junction, not on it.
static double LSRoadSetback(int kind) { return kind == LSMotionHaltLight ? 12.0 : (kind == LSMotionHaltStopSign ? 6.0 : 3.0); }

size_t LSRoadLights(const LSRoadEdge *edges, const double *starts, const double *ends, size_t edgeCount, LSRoadMark *out) {
    if (!edges || !starts || !ends || !out) return 0;
    size_t count = 0;
    for (size_t index = 0; index < edgeCount; index++) {
        if (!edges[index].light || !LSRoadPlaced(starts, ends, index)) continue;
        out[count++] = (LSRoadMark){fmax(0.0, ends[index] - LSRoadSetback(LSMotionHaltLight)), LSMotionHaltLight};
    }
    return count;
}

// Whether a node at a distance along the route is one to obey, and where to wait for it.
static bool LSRoadFaces(LSRoadNode node, double at, const double *junctions, size_t junctionCount, double *wait) {
    double behind = INFINITY, ahead = INFINITY, nearest = INFINITY;
    size_t low = 0, high = junctionCount;
    while (low < high) {
        size_t middle = (low + high) / 2;
        if (junctions[middle] < at) low = middle + 1; else high = middle;
    }
    if (low > 0) behind = at - junctions[low - 1];
    if (low < junctionCount) ahead = junctions[low] - at;
    nearest = fmin(behind, ahead);
    // On the junction itself it stands for all sides.
    if (nearest <= kLSAtJunction) { *wait = at - LSRoadSetback(node.kind); return true; }
    // One side's sign stands where that side reaches the junction. Just past a junction it is
    // for those coming the other way.
    if (node.oneWay && behind < ahead && behind < kLSNearJunction) return false;
    *wait = at - (node.kind == LSMotionHaltGate ? LSRoadSetback(node.kind) : 1.0);
    return true;
}

size_t LSRoadPlaceNodes(const LSRoadNode *nodes, size_t nodeCount, const double *latitude, const double *longitude,
                        const double *cumulative, size_t count, double from, double to,
                        const double *junctions, size_t junctionCount, LSRoadMark *out, size_t maximum) {
    if (!nodes || !latitude || !longitude || !cumulative || !out || count < 2) return 0;
    size_t first = 1, last = count - 1, written = 0;
    while (first < last && cumulative[first] < from) first++;
    while (last > first && cumulative[last - 1] > to) last--;
    for (size_t index = 0; index < nodeCount; index++) {
        double lat = nodes[index].latitude, lon = nodes[index].longitude;
        if (!isfinite(lat) || !isfinite(lon)) continue;
        double east = kLSMetersPerDegree * cos(lat * kLSPi / 180.0);
        // Each time the route passes it: a drive around the block meets the same light twice.
        double best = INFINITY, bestAt = NAN;
        for (size_t segment = first; segment <= last + 1; segment++) {
            double distance = INFINITY, at = NAN;
            if (segment <= last) {
                double ax = remainder(longitude[segment - 1] - lon, 360.0) * east, ay = (latitude[segment - 1] - lat) * kLSMetersPerDegree;
                double bx = remainder(longitude[segment] - lon, 360.0) * east, by = (latitude[segment] - lat) * kLSMetersPerDegree;
                double dx = bx - ax, dy = by - ay, square = dx * dx + dy * dy;
                double share = square > 0.0 ? LSRoadShare(-(ax * dx + ay * dy) / square) : 0.0;
                distance = hypot(ax + dx * share, ay + dy * share);
                at = cumulative[segment - 1] + (cumulative[segment] - cumulative[segment - 1]) * share;
            }
            bool near = distance <= kLSNodeReach;
            if (isfinite(bestAt) && (!near || at - bestAt > 5.0 * kLSNodeReach)) {
                double wait = bestAt;
                if (bestAt >= from && bestAt <= to && written < maximum && LSRoadFaces(nodes[index], bestAt, junctions, junctionCount, &wait)) {
                    out[written++] = (LSRoadMark){fmax(0.0, wait), nodes[index].kind};
                }
                best = INFINITY;
                bestAt = NAN;
            }
            if (near && distance < best) { best = distance; bestAt = at; }
        }
    }
    return written;
}

static int LSRoadCompareMarks(const void *a, const void *b) {
    const LSRoadMark *left = a, *right = b;
    return left->at < right->at ? -1 : (left->at > right->at ? 1 : left->kind - right->kind);
}

size_t LSRoadTidyMarks(LSRoadMark *marks, size_t count, double total) {
    if (!marks || !count) return 0;
    qsort(marks, count, sizeof *marks, LSRoadCompareMarks);
    double light = -INFINITY, sign = -INFINITY, gate = -INFINITY;
    size_t kept = 0;
    for (size_t index = 0; index < count; index++) {
        LSRoadMark mark = marks[index];
        // Not where the trip begins or ends anyway.
        if (!isfinite(mark.at) || mark.at < 5.0 || mark.at > total - 10.0) continue;
        if (mark.kind == LSMotionHaltLight) {
            if (mark.at - light < kLSSameLights) continue;
            light = mark.at;
        } else if (mark.kind == LSMotionHaltStopSign) {
            if (mark.at - sign < kLSSameSign || mark.at - light < kLSSameSign) continue;
            sign = mark.at;
        } else if (mark.kind == LSMotionHaltGate) {
            if (mark.at - gate < kLSSameGate) continue;
            gate = mark.at;
        } else {
            continue;
        }
        marks[kept++] = mark;
    }
    // A sign just before lights is for when they are out.
    size_t left = 0;
    for (size_t index = 0; index < kept; index++) {
        bool lightsNext = index + 1 < kept && marks[index + 1].kind == LSMotionHaltLight && marks[index + 1].at - marks[index].at < kLSSameSign;
        if (marks[index].kind == LSMotionHaltStopSign && lightsNext) continue;
        marks[left++] = marks[index];
    }
    return left;
}
