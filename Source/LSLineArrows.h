#ifndef LS_LINE_ARROWS_H
#define LS_LINE_ARROWS_H

#include <stdbool.h>
#include <stddef.h>

// Where the arrows along the route line go, in any flat unit (map points on the map).
typedef struct { double x, y; } LSLinePoint;
typedef struct { double x, y, dx, dy; } LSLineArrow; // The middle, and the direction with length 1.
typedef struct { double x, y, width, height; } LSLineRect;

// The distance from one arrow to the next, as close to `wanted` as an even spread allows: arrows sit
// at (k + 0.5) times it. 0 for a line shorter than `shortest`, which gets none.
double LSArrowGap(double length, double wanted, double shortest);
// The arrows in a rect, at most `most` of them. `along` is how far along the line each point is, and
// `reach` how far to both sides the direction is read. An arrow in a sharp bend is left out.
size_t LSArrowsInRect(const LSLinePoint *points, const double *along, size_t count, double gap, double reach,
                      LSLineRect rect, LSLineArrow *out, size_t most);

#endif
