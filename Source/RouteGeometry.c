#include "RouteGeometry.h"
#include <math.h>

static double LSNormalizeLongitude(double longitude) {
    double normalized = fmod(longitude + 180.0, 360.0);
    if (normalized < 0.0) normalized += 360.0;
    return normalized - 180.0;
}

bool LSRouteCoordinateIsValid(LSRouteCoordinate coordinate) {
    return isfinite(coordinate.latitude) && isfinite(coordinate.longitude) &&
        fabs(coordinate.latitude) <= 90.0 && fabs(coordinate.longitude) <= 180.0;
}

LSRouteCoordinate LSRouteInterpolate(LSRouteCoordinate from, LSRouteCoordinate to, double progress) {
    if (!LSRouteCoordinateIsValid(from) || !LSRouteCoordinateIsValid(to) || !isfinite(progress))
        return (LSRouteCoordinate){NAN, NAN};
    progress = fmax(0.0, fmin(1.0, progress));
    double delta = LSNormalizeLongitude(to.longitude - from.longitude);
    return (LSRouteCoordinate){
        from.latitude + (to.latitude - from.latitude) * progress,
        LSNormalizeLongitude(from.longitude + delta * progress)
    };
}

double LSRouteBearing(LSRouteCoordinate from, LSRouteCoordinate to) {
    if (!LSRouteCoordinateIsValid(from) || !LSRouteCoordinateIsValid(to)) return NAN;
    const double radians = 3.14159265358979323846 / 180.0;
    double latitude1 = from.latitude * radians;
    double latitude2 = to.latitude * radians;
    double delta = LSNormalizeLongitude(to.longitude - from.longitude) * radians;
    double y = sin(delta) * cos(latitude2);
    double x = cos(latitude1) * sin(latitude2) - sin(latitude1) * cos(latitude2) * cos(delta);
    if (fabs(x) < 1e-15 && fabs(y) < 1e-15) return 0.0;
    return fmod(atan2(y, x) / radians + 360.0, 360.0);
}

double LSRouteAdvanceDistance(double covered, double speed, double elapsed, double total) {
    if (!isfinite(covered) || !isfinite(speed) || !isfinite(elapsed) || !isfinite(total) ||
        covered < 0.0 || speed < 0.0 || elapsed < 0.0 || total <= 0.0) return NAN;
    return fmin(total, covered + speed * elapsed);
}

// Meters east and north of an origin. Flat, which is exact enough around one place.
static void LSFlatten(LSRouteCoordinate at, LSRouteCoordinate origin, double *east, double *north) {
    const double meters = 111194.93; // per degree of latitude
    *east = LSNormalizeLongitude(at.longitude - origin.longitude) * meters * cos(origin.latitude * 3.14159265358979323846 / 180.0);
    *north = (at.latitude - origin.latitude) * meters;
}

double LSRouteMetersToLine(const LSRouteCoordinate *line, size_t count, LSRouteCoordinate point, size_t *part) {
    double best = INFINITY;
    if (part) *part = 0;
    if (!line || count < 2 || !LSRouteCoordinateIsValid(point)) return best;
    double ax, ay, bx, by;
    LSFlatten(line[0], point, &ax, &ay);
    for (size_t i = 1; i < count; i++, ax = bx, ay = by) {
        LSFlatten(line[i], point, &bx, &by);
        double dx = bx - ax, dy = by - ay, length = dx * dx + dy * dy;
        double t = length > 0 ? fmax(0, fmin(1, -(ax * dx + ay * dy) / length)) : 0;
        double off = hypot(ax + dx * t, ay + dy * t);
        if (off < best) { best = off; if (part) *part = i - 1; }
    }
    return best;
}

size_t LSRouteLegForStop(const LSRouteCoordinate *places, size_t count, const double *offLine, double near, LSRouteCoordinate stop) {
    if (!places || count < 2) return 0;
    double closest = INFINITY;
    for (size_t leg = 0; offLine && leg + 1 < count; leg++) if (offLine[leg] < closest) closest = offLine[leg];
    // Out and back along one street, both legs are as close; then the detour decides between them.
    double limit = closest <= near ? closest + 15 : INFINITY;
    size_t best = count - 2;
    double least = INFINITY;
    double ax, ay, bx, by;
    LSFlatten(places[0], stop, &ax, &ay);
    for (size_t leg = 0; leg + 1 < count; leg++, ax = bx, ay = by) {
        LSFlatten(places[leg + 1], stop, &bx, &by);
        if (offLine && !(offLine[leg] <= limit) && isfinite(limit)) continue;
        double longer = hypot(ax, ay) + hypot(bx, by) - hypot(bx - ax, by - ay);
        if (longer < least - 0.01) { least = longer; best = leg; }
    }
    return best;
}
