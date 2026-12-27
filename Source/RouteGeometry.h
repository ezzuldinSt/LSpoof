#ifndef LS_ROUTE_GEOMETRY_H
#define LS_ROUTE_GEOMETRY_H

#include <stdbool.h>
#include <stddef.h>

typedef struct {
    double latitude;
    double longitude;
} LSRouteCoordinate;

bool LSRouteCoordinateIsValid(LSRouteCoordinate coordinate);
LSRouteCoordinate LSRouteInterpolate(LSRouteCoordinate from, LSRouteCoordinate to, double progress);
double LSRouteBearing(LSRouteCoordinate from, LSRouteCoordinate to);
double LSRouteAdvanceDistance(double covered, double speed, double elapsed, double total);

// Meters from a point to a line, and the part of the line it is closest to (0 is the one between the
// first two points). INFINITY for a line without a part.
double LSRouteMetersToLine(const LSRouteCoordinate *line, size_t count, LSRouteCoordinate point, size_t *part);
// The leg a new stop belongs to, so that it is on the way: 0 is the one leaving the first place.
// offLine holds the meters from the stop to each leg's streets, or is NULL while they are not known.
// Within `near` of them that decides; otherwise the leg that gets the least longer.
size_t LSRouteLegForStop(const LSRouteCoordinate *places, size_t count, const double *offLine, double near, LSRouteCoordinate stop);

#endif
