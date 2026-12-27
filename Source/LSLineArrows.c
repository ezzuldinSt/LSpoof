#include "LSLineArrows.h"
#include <math.h>

double LSArrowGap(double length, double wanted, double shortest) {
    if (!isfinite(length) || !(wanted > 0) || length < shortest) return 0;
    double count = fmax(1, round(length / wanted));
    return length / count;
}

static LSLinePoint LSPointAt(const LSLinePoint *points, const double *along, size_t count, double at) {
    size_t low = 0, high = count - 1;
    if (at <= along[0]) return points[0];
    if (at >= along[high]) return points[high];
    while (high - low > 1) {
        size_t middle = (low + high) / 2;
        if (along[middle] <= at) low = middle; else high = middle;
    }
    double span = along[high] - along[low], t = span > 0 ? (at - along[low]) / span : 0;
    return (LSLinePoint){points[low].x + (points[high].x - points[low].x) * t, points[low].y + (points[high].y - points[low].y) * t};
}

static bool LSArrowAt(const LSLinePoint *points, const double *along, size_t count, double at, double reach, LSLineArrow *out) {
    LSLinePoint middle = LSPointAt(points, along, count, at);
    LSLinePoint before = LSPointAt(points, along, count, at - reach), after = LSPointAt(points, along, count, at + reach);
    double ix = middle.x - before.x, iy = middle.y - before.y, ox = after.x - middle.x, oy = after.y - middle.y;
    double in = hypot(ix, iy), away = hypot(ox, oy), dx = after.x - before.x, dy = after.y - before.y, length = hypot(dx, dy);
    if (!(in > 0) || !(away > 0) || !(length > 0)) return false;
    // More than about 35 degrees: an arrow there points along neither street.
    if ((ix * ox + iy * oy) / (in * away) < 0.82) return false;
    *out = (LSLineArrow){middle.x, middle.y, dx / length, dy / length};
    return true;
}

// The part of a straight piece that is inside the rect, as 0 to 1 along it.
static bool LSClip(LSLinePoint a, LSLinePoint b, LSLineRect rect, double *from, double *to) {
    double t0 = 0, t1 = 1, dx = b.x - a.x, dy = b.y - a.y;
    double p[] = {-dx, dx, -dy, dy}, q[] = {a.x - rect.x, rect.x + rect.width - a.x, a.y - rect.y, rect.y + rect.height - a.y};
    for (int i = 0; i < 4; i++) {
        if (p[i] == 0) { if (q[i] < 0) return false; continue; }
        double r = q[i] / p[i];
        if (p[i] < 0) t0 = fmax(t0, r); else t1 = fmin(t1, r);
        if (t0 > t1) return false;
    }
    *from = t0; *to = t1;
    return true;
}

size_t LSArrowsInRect(const LSLinePoint *points, const double *along, size_t count, double gap, double reach,
                      LSLineRect rect, LSLineArrow *out, size_t most) {
    size_t found = 0;
    if (!points || !along || count < 2 || !(gap > 0)) return 0;
    double last = round(along[count - 1] / gap) - 1; // The number of the last arrow.
    double done = -1;
    for (size_t i = 1; i < count && found < most; i++) {
        double from, to, start = along[i - 1], span = along[i] - start;
        if (!(span > 0) || !LSClip(points[i - 1], points[i], rect, &from, &to)) continue;
        double first = ceil((start + span * from) / gap - 0.5), end = floor((start + span * to) / gap - 0.5);
        for (double k = fmax(first, done + 1); k <= end && k <= last && found < most; k++) {
            done = k;
            if (LSArrowAt(points, along, count, (k + 0.5) * gap, reach, &out[found])) found++;
        }
    }
    return found;
}
