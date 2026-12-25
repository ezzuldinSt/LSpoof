#include "LSManoeuvre.h"
#include <math.h>
#include <stdint.h>

static const double kLSPi = 3.14159265358979323846;
static const double kLSMetersPerDegree = 111194.9;
static const double kLSPointSpacing = 3.0;
static const double kLSFloorHeight = 3.0;
// From the outer wall to the middle of the aisle a car goes around in.
static const double kLSAisle = 7.0;
static const double kLSClear = 2.5;       // At least this far from any wall.
static const double kLSLargestShop = 45.0;  // Half its length, in meters.
static const double kLSLaneGap = 4.0;     // Between a drive-thru's wall and the middle of its lane.
static const double kLSTurn = 6.0;        // The tightest a car goes around a corner.
static const double kLSTighter = 0.4;     // Each floor's loop is this much smaller.

// Meters east and north of a place.
typedef struct { double x, y; } LSSpot;
// A building as the rectangle around it: middle, direction of the long side, half sizes.
typedef struct { LSSpot middle; double ux, uy, a, b; } LSBlock;

static LSSpot LSToSpot(LSRouteCoordinate origin, LSRouteCoordinate point) {
    return (LSSpot){remainder(point.longitude - origin.longitude, 360.0) * kLSMetersPerDegree * cos(origin.latitude * kLSPi / 180.0),
                    (point.latitude - origin.latitude) * kLSMetersPerDegree};
}
static LSRouteCoordinate LSFromSpot(LSRouteCoordinate origin, LSSpot spot) {
    double east = kLSMetersPerDegree * fmax(1e-3, cos(origin.latitude * kLSPi / 180.0));
    return (LSRouteCoordinate){origin.latitude + spot.y / kLSMetersPerDegree, remainder(origin.longitude + spot.x / east, 360.0)};
}
static double LSClampTo(double value, double low, double high) { return value < low ? low : (value > high ? high : value); }

// The smallest rectangle along one of the walls that holds the whole outline.
static bool LSBlockAround(LSRouteCoordinate origin, const LSRouteCoordinate *outline, size_t count, LSBlock *block) {
    if (!outline || count < 3) return false;
    double best = INFINITY;
    for (size_t wall = 0; wall < count; wall++) {
        LSSpot from = LSToSpot(origin, outline[wall]), to = LSToSpot(origin, outline[(wall + 1) % count]);
        double dx = to.x - from.x, dy = to.y - from.y, length = hypot(dx, dy);
        if (!(length > 0.5) || !isfinite(length)) continue;
        double ux = dx / length, uy = dy / length, lowU = INFINITY, highU = -INFINITY, lowV = INFINITY, highV = -INFINITY;
        for (size_t index = 0; index < count; index++) {
            LSSpot spot = LSToSpot(origin, outline[index]);
            double u = spot.x * ux + spot.y * uy, v = -spot.x * uy + spot.y * ux;
            lowU = fmin(lowU, u); highU = fmax(highU, u);
            lowV = fmin(lowV, v); highV = fmax(highV, v);
        }
        double area = (highU - lowU) * (highV - lowV);
        if (!(area < best)) continue;
        best = area;
        double u = (lowU + highU) / 2.0, v = (lowV + highV) / 2.0, a = (highU - lowU) / 2.0, b = (highV - lowV) / 2.0;
        block->middle = (LSSpot){u * ux - v * uy, u * uy + v * ux};
        if (a >= b) { block->ux = ux; block->uy = uy; block->a = a; block->b = b; }
        else { block->ux = -uy; block->uy = ux; block->a = b; block->b = a; }
    }
    return isfinite(best) && block->a > 1.0 && block->b > 1.0;
}

// A common building, long side along the street it is entered from.
static LSBlock LSCommonBlock(double a, double b, LSSpot entry) {
    double length = hypot(entry.x, entry.y);
    LSBlock block = {{0, 0}, 1, 0, a, b};
    // The street passes in front, so the way in from it points at the long side.
    if (length > 1.0) { block.ux = -entry.y / length; block.uy = entry.x / length; }
    return block;
}

// A rectangle with round corners, counterclockwise from the middle of its right side.
static double LSRingLength(double a, double b, double r) { return 4.0 * (a + b) - 8.0 * r + 2.0 * kLSPi * r; }
static LSSpot LSRingSpot(const LSBlock *block, double a, double b, double r, double along) {
    double length = LSRingLength(a, b, r), x = 0, y = 0, arc = kLSPi * r / 2.0;
    double s = fmod(along, length);
    if (s < 0.0) s += length;
    double sides[4] = {2.0 * (b - r), 2.0 * (a - r), 2.0 * (b - r), 2.0 * (a - r)};
    s += b - r;       // From the lower end of the right side.
    if (s >= length) s -= length;
    for (int side = 0; side < 4; side++) {
        double local = 0, across = 0;
        bool here = false;
        double half = side % 2 ? a : b, other = side % 2 ? b : a;
        if (s < sides[side]) { local = s - (half - r); across = other; here = true; }
        else {
            s -= sides[side];
            if (s < arc || side == 3) {
                double turn = fmin(s, arc) / fmax(r, 1e-9);
                local = half - r + r * sin(turn);
                across = other - r + r * cos(turn);
                here = true;
            } else {
                s -= arc;
            }
        }
        if (!here) continue;
        // Each side is the one before, a quarter turn on.
        switch (side) {
            case 0: x = across; y = local; break;
            case 1: x = -local; y = across; break;
            case 2: x = -across; y = -local; break;
            default: x = local; y = -across; break;
        }
        break;
    }
    return (LSSpot){block->middle.x + x * block->ux - y * block->uy, block->middle.y + x * block->uy + y * block->ux};
}
static double LSRingNearest(const LSBlock *block, double a, double b, double r, LSSpot to) {
    double length = LSRingLength(a, b, r), best = INFINITY, at = 0.0;
    for (double along = 0.0; along < length; along += 1.0) {
        LSSpot spot = LSRingSpot(block, a, b, r, along);
        double distance = hypot(spot.x - to.x, spot.y - to.y);
        if (distance < best) { best = distance; at = along; }
    }
    return at;
}

// Whether a ring keeps clear of the walls all the way.
static bool LSRingFits(LSRouteCoordinate origin, const LSRouteCoordinate *outline, size_t count, const LSBlock *block, double a, double b) {
    double length = LSRingLength(a, b, kLSTurn);
    LSRouteCoordinate spots[32];
    for (int index = 0; index < 32; index++) {
        spots[index] = LSFromSpot(origin, LSRingSpot(block, a, b, kLSTurn, length * index / 32.0));
        if (!LSOutlineContains(outline, count, spots[index])) return false;
    }
    for (int index = 0; index < 32; index++) if (LSOutlineDistance(outline, count, spots[index]) < kLSClear) return false;
    return true;
}

// Few garages are plain rectangles. Moves and shrinks the ring to the largest that stays inside.
static void LSFitRing(LSRouteCoordinate origin, const LSRouteCoordinate *outline, size_t count, LSBlock *block, double *a, double *b) {
    static const int order[] = {0, 1, -1, 2, -2, 3, -3, 4, -4};
    LSBlock whole = *block, best = *block;
    double fullA = *a, fullB = *b, area = 0.0;
    for (int i = 0; i < 9; i++) for (int j = 0; j < 9; j++) {
        LSBlock moved = whole;
        double u = order[i] * whole.a * 0.18, v = order[j] * whole.b * 0.18;
        moved.middle = (LSSpot){whole.middle.x + u * whole.ux - v * whole.uy, whole.middle.y + u * whole.uy + v * whole.ux};
        for (double wide = fullA; wide >= 10.0; wide -= 2.0) for (double deep = fullB; deep >= 8.0; deep -= 2.0) {
            if (wide * deep <= area + 1e-6) break;
            if (!LSRingFits(origin, outline, count, &moved, wide, deep)) continue;
            area = wide * deep;
            best = moved;
            *a = wide;
            *b = deep;
        }
    }
    // Nothing fits a kiosk: then around it as it is.
    if (area > 0.0) *block = best;
}

size_t LSGarageSpiral(LSRouteCoordinate place, const LSRouteCoordinate *outline, size_t count, LSRouteCoordinate entry,
                      int floors, bool clockwise, LSRouteCoordinate *out, size_t maximum) {
    if (!LSRouteCoordinateIsValid(place) || !LSRouteCoordinateIsValid(entry)) return 0;
    floors = floors < 1 ? 1 : (floors > LSGarageMostFloors ? LSGarageMostFloors : floors);
    LSSpot from = LSToSpot(place, entry);
    LSBlock block;
    bool real = LSBlockAround(place, outline, count, &block);
    if (!real) block = LSCommonBlock(32.0, 20.0, from);
    double a = LSClampTo(block.a - kLSAisle, 14.0, 45.0), b = LSClampTo(block.b - kLSAisle, 10.0, 30.0);
    if (real) LSFitRing(place, outline, count, &block, &a, &b);
    double begin = LSRingNearest(&block, a, b, kLSTurn, from);
    size_t perFloor = (size_t)ceil(LSRingLength(a, b, kLSTurn) / kLSPointSpacing), points = perFloor * (size_t)floors + 1;
    if (!out) return points;
    if (maximum < points) return 0;
    for (size_t index = 0; index < points; index++) {
        double turns = (double)index / (double)perFloor, less = kLSTighter * turns;
        double length = LSRingLength(a - less, b - less, kLSTurn), share = begin / LSRingLength(a, b, kLSTurn);
        out[index] = LSFromSpot(place, LSRingSpot(&block, a - less, b - less, kLSTurn, (share + (clockwise ? -turns : turns)) * length));
    }
    return points;
}

static double LSLaneLength(LSRouteCoordinate origin, const LSRouteCoordinate *lane, size_t count) {
    double length = 0.0;
    for (size_t index = 1; lane && index < count; index++) {
        LSSpot before = LSToSpot(origin, lane[index - 1]), here = LSToSpot(origin, lane[index]);
        length += hypot(here.x - before.x, here.y - before.y);
    }
    return length;
}
bool LSLaneIsUsable(const LSRouteCoordinate *lane, size_t count) {
    double length = lane && count >= 2 ? LSLaneLength(lane[0], lane, count) : 0.0;
    return length >= 15.0 && length <= 600.0;
}
bool LSOutlineIsSmall(const LSRouteCoordinate *outline, size_t count) {
    LSBlock block;
    return outline && count >= 3 && LSBlockAround(outline[0], outline, count, &block) && block.a <= kLSLargestShop;
}

size_t LSDriveThruLane(LSRouteCoordinate place, const LSRouteCoordinate *lane, size_t laneCount, bool oneWay,
                       const LSRouteCoordinate *outline, size_t count, LSRouteCoordinate entry, bool clockwise,
                       LSRouteCoordinate *out, size_t maximum, size_t *speaker, size_t *window) {
    if (!LSRouteCoordinateIsValid(place) || !LSRouteCoordinateIsValid(entry)) return 0;
    LSSpot from = LSToSpot(place, entry);
    double length = LSLaneLength(place, lane, laneCount);
    bool real = LSLaneIsUsable(lane, laneCount), backward = false;
    LSBlock block;
    double a = 0, b = 0, begin = 0;
    if (real) {
        LSSpot first = LSToSpot(place, lane[0]), last = LSToSpot(place, lane[laneCount - 1]);
        // Without a direction on the map it is entered at the end nearer to the street.
        backward = !oneWay && hypot(last.x - from.x, last.y - from.y) < hypot(first.x - from.x, first.y - from.y);
    } else {
        // Something as big as a mall is not what the lane goes around.
        if (!LSBlockAround(place, outline, count, &block) || block.a > kLSLargestShop) block = LSCommonBlock(13.0, 8.0, from);
        a = block.a + kLSLaneGap;
        b = block.b + kLSLaneGap;
        begin = LSRingNearest(&block, a, b, kLSTurn, from);
        // Once past the windows it leaves; it does not come all the way around.
        length = LSRingLength(a, b, kLSTurn) * 0.8;
    }
    size_t parts = (size_t)ceil(length / kLSPointSpacing), points = parts + 1;
    if (parts < 4) return 0;
    if (speaker) *speaker = (size_t)lround(0.45 * (double)parts);
    if (window) *window = (size_t)lround(0.75 * (double)parts);
    if (!out) return points;
    if (maximum < points) return 0;
    size_t segment = 1;
    double covered = 0.0;
    for (size_t index = 0; index < points; index++) {
        double along = length * (double)index / (double)parts;
        if (!real) {
            out[index] = LSFromSpot(place, LSRingSpot(&block, a, b, kLSTurn, begin + (clockwise ? -along : along)));
            continue;
        }
        for (;;) {
            size_t one = backward ? laneCount - segment : segment - 1, two = backward ? laneCount - 1 - segment : segment;
            LSSpot p = LSToSpot(place, lane[one]), q = LSToSpot(place, lane[two]);
            double step = hypot(q.x - p.x, q.y - p.y);
            if (covered + step < along - 1e-9 && segment + 1 < laneCount) { covered += step; segment++; continue; }
            double share = step > 0.0 ? LSClampTo((along - covered) / step, 0.0, 1.0) : 0.0;
            out[index] = LSFromSpot(place, (LSSpot){p.x + (q.x - p.x) * share, p.y + (q.y - p.y) * share});
            break;
        }
    }
    return points;
}

const LSManoeuvre *LSManoeuvreAt(const LSManoeuvre *parts, size_t count, double covered) {
    for (size_t index = 0; parts && index < count; index++) {
        if (covered >= parts[index].start && covered <= parts[index].end) return &parts[index];
    }
    return NULL;
}

double LSManoeuvreHeight(const LSManoeuvre *parts, size_t count, double covered) {
    // Where one ends and the next begins, both are at the same height.
    const LSManoeuvre *part = LSManoeuvreAt(parts, count, covered);
    if (!part) return 0.0;
    double span = part->climbEnd - part->climbStart;
    double share = span > 0.0 ? LSClampTo((covered - part->climbStart) / span, 0.0, 1.0) : 1.0;
    return part->heightStart + (part->heightEnd - part->heightStart) * share;
}

double LSGarageHeight(int floor) { return kLSFloorHeight * (double)((floor < 1 ? 1 : floor) - 1); }
int LSGarageFloor(double height) { return 1 + (int)lround(fmax(0.0, height) / kLSFloorHeight); }

double LSGarageAccuracy(double covered) {
    // Three slow waves that do not repeat together.
    double wave = sin(covered / 17.0) + sin(covered / 29.0 + 1.0) + sin(covered / 53.0 + 2.0);
    return 26.0 + 4.0 * wave;
}

double LSManoeuvreSpeed(int kind) { return kind == LSVisitDriveThru ? 8.0 / 3.6 : (kind == LSVisitGarage ? 12.0 / 3.6 : INFINITY); }

bool LSOutlineContains(const LSRouteCoordinate *outline, size_t count, LSRouteCoordinate place) {
    bool inside = false;
    for (size_t index = 0, before = count ? count - 1 : 0; outline && index < count; before = index++) {
        LSSpot p = LSToSpot(place, outline[index]), q = LSToSpot(place, outline[before]);
        if ((p.y > 0.0) != (q.y > 0.0) && p.x + (q.x - p.x) * (0.0 - p.y) / (q.y - p.y) > 0.0) inside = !inside;
    }
    return inside;
}

double LSOutlineDistance(const LSRouteCoordinate *outline, size_t count, LSRouteCoordinate place) {
    double best = INFINITY;
    for (size_t index = 0, before = count ? count - 1 : 0; outline && index < count; before = index++) {
        LSSpot p = LSToSpot(place, outline[before]), q = LSToSpot(place, outline[index]);
        double dx = q.x - p.x, dy = q.y - p.y, square = dx * dx + dy * dy;
        double share = square > 0.0 ? LSClampTo(-(p.x * dx + p.y * dy) / square, 0.0, 1.0) : 0.0;
        best = fmin(best, hypot(p.x + dx * share, p.y + dy * share));
    }
    return best;
}
