#ifndef LS_MANOEUVRE_H
#define LS_MANOEUVRE_H

#include <stdbool.h>
#include <stddef.h>
#include "RouteGeometry.h"

// What a car does at a place once the streets end (#34): the climb in a parking garage, the lane
// of a drive-thru. The points become part of the route itself. Plain C, so it can be tested on Linux.

typedef enum { LSVisitPlain = 0, LSVisitGarage = 1, LSVisitDriveThru = 2, LSVisitGate = 3 } LSVisitKind;

enum { LSGarageMostFloors = 10 };

// A part of the route off the streets, in meters along it.
typedef struct {
    int place;                      // Number of the waypoint it belongs to.
    int kind;                       // LSVisitGarage or LSVisitDriveThru; LSVisitPlain for walking out to the street.
    double start, end;
    double climbStart, climbEnd;    // The height changes evenly between these two.
    double heightStart, heightEnd;  // Meters above the street.
    double speaker, window;         // Where a drive-thru takes the order and hands it out; NAN elsewhere.
} LSManoeuvre;

// The way up a garage: once around for each floor, a little tighter each time so the turns stay
// apart on a map. It keeps inside the walls, also of a building with corners cut out. outline is the building's, count 0 for a common size around the place. It begins
// at the point nearest to entry, where the street ends. Returns the number of points, or how many
// there would be when out is NULL.
size_t LSGarageSpiral(LSRouteCoordinate place, const LSRouteCoordinate *outline, size_t count, LSRouteCoordinate entry,
                      int floors, bool clockwise, LSRouteCoordinate *out, size_t maximum);
// The lane of a drive-thru, from the street's end on. lane is the real one when it is known, in
// the direction driven when oneWay; otherwise it runs around the outline, or around a building of
// a common size. *speaker and *window are the numbers of the points to stop at.
size_t LSDriveThruLane(LSRouteCoordinate place, const LSRouteCoordinate *lane, size_t laneCount, bool oneWay,
                       const LSRouteCoordinate *outline, size_t count, LSRouteCoordinate entry, bool clockwise,
                       LSRouteCoordinate *out, size_t maximum, size_t *speaker, size_t *window);

// Whether a lane is one to drive along: neither a stub nor half a mall's parking lot.
bool LSLaneIsUsable(const LSRouteCoordinate *lane, size_t count);
// Whether an outline is small enough for a drive-thru to go around it.
bool LSOutlineIsSmall(const LSRouteCoordinate *outline, size_t count);

// Meters above the street at a distance along the route; 0 on the street.
double LSManoeuvreHeight(const LSManoeuvre *parts, size_t count, double covered);
// The part a distance lies in, or NULL.
const LSManoeuvre *LSManoeuvreAt(const LSManoeuvre *parts, size_t count, double covered);
// The floor of a garage at a height, from 1.
int LSGarageFloor(double height);
double LSGarageHeight(int floor);
// How far off a position is with concrete around it, in meters. Wanders along the way.
double LSGarageAccuracy(double covered);
// The most a car does on such a part, in m/s; INFINITY where the leg's own speed holds.
double LSManoeuvreSpeed(int kind);

// Whether a place lies inside an outline, and how far it is from its walls, in meters.
bool LSOutlineContains(const LSRouteCoordinate *outline, size_t count, LSRouteCoordinate place);
double LSOutlineDistance(const LSRouteCoordinate *outline, size_t count, LSRouteCoordinate place);

#endif
