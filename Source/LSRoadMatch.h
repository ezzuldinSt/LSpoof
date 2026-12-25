#ifndef LS_ROAD_MATCH_H
#define LS_ROAD_MATCH_H

#include <stdbool.h>
#include <stddef.h>
#include "RouteMotion.h"

// Lays what a map knows about the streets (limits, tunnels, lights, signs) along a route's own
// line (#34). Plain C, so it can be tested on Linux; LSRoadData reads the answers of the map
// servers into these.

typedef struct { double start, end; double kmh; bool posted; } LSRoadLimit;   // Meters along the route. Not posted: how fast the map expects traffic to go.
typedef struct { double start, end; } LSRoadTunnel;
typedef struct { double at; int kind; } LSRoadMark;                           // kind is an LSMotionHaltKind.

// A stretch of street between two junctions, in the order driven.
typedef struct {
    double length;     // Meters.
    double limit;      // km/h, NAN when no limit is known.
    double speed;      // km/h the map expects, NAN when unknown.
    bool tunnel;
    bool light;        // Traffic lights at its end.
} LSRoadEdge;
// A point of the route and where the map puts it.
typedef struct {
    double at;         // Meters along the route.
    long edge;         // -1 where the map has no street.
    double along;      // Share of the edge, 0 to 1.
} LSRoadSample;
// A light, sign or gate as the map has it.
typedef struct {
    double latitude, longitude;
    int kind;
    bool oneWay;       // It is meant for one direction of the street; which, its place tells.
} LSRoadNode;

// Even points along a line from `from` to `to` meters, no further apart than step. Returns how
// many; the outputs may be NULL to count them.
size_t LSRoadSamplePath(const double *latitude, const double *longitude, const double *cumulative, size_t count,
                        double from, double to, double step, double *at, double *latitudeOut, double *longitudeOut);
// Google's polyline encoding with six decimals. Writes a terminated string and returns its length,
// or 0 when size is too small: at most 24 bytes a point, plus one.
size_t LSRoadEncodePolyline(const double *latitude, const double *longitude, size_t count, char *out, size_t size);
// Where each edge starts and ends along the route, NAN for edges the route never shows.
void LSRoadPlaceEdges(const LSRoadSample *samples, size_t sampleCount, const LSRoadEdge *edges, size_t edgeCount,
                      double *starts, double *ends);
// The speed sections, joined where they agree. out needs room for edgeCount.
size_t LSRoadLimits(const LSRoadEdge *edges, const double *starts, const double *ends, size_t edgeCount, LSRoadLimit *out);
// The tunnels long enough to lose the signal in.
size_t LSRoadTunnels(const LSRoadEdge *edges, const double *starts, const double *ends, size_t edgeCount, LSRoadTunnel *out);
// Lights as the edges know them, for when the nodes themselves could not be had.
size_t LSRoadLights(const LSRoadEdge *edges, const double *starts, const double *ends, size_t edgeCount, LSRoadMark *out);
// Puts nodes on the part of the line between from and to where it passes them, leaving out those
// that face the other way. junctions are the edges' ends, increasing. Writes up to maximum marks.
size_t LSRoadPlaceNodes(const LSRoadNode *nodes, size_t nodeCount, const double *latitude, const double *longitude,
                        const double *cumulative, size_t count, double from, double to,
                        const double *junctions, size_t junctionCount, LSRoadMark *out, size_t maximum);
// Sorts marks and leaves one where a junction has several: two sets of lights a few meters apart
// turn red together. total is the length of the route. Returns how many are left.
size_t LSRoadTidyMarks(LSRoadMark *marks, size_t count, double total);

#endif
