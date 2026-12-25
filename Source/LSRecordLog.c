#include "LSRecordLog.h"
#include <math.h>
#include <string.h>

static const double kLSPi = 3.14159265358979323846;
static const double kLSEarthRadius = 6371008.8;
// Rougher than this, a position says little about the way taken.
static const double kLSWorstAccuracy = 100.0;
// Faster than any airliner: a jump like that is a wrong position.
static const double kLSFastestMove = 340.0;
static const double kLSShortestInterval = 0.5;
// A stay shorter than this is just slow going, and needs no point of its own.
static const double kLSShortestStay = 10.0;

static double LSRecordMeters(LSRecordFix a, LSRecordFix b) {
    double radians = kLSPi / 180.0;
    double dLat = (b.latitude - a.latitude) * radians, dLon = remainder(b.longitude - a.longitude, 360.0) * radians;
    double s = sin(dLat / 2) * sin(dLat / 2) + cos(a.latitude * radians) * cos(b.latitude * radians) * sin(dLon / 2) * sin(dLon / 2);
    return 2.0 * kLSEarthRadius * atan2(sqrt(s), sqrt(fmax(0.0, 1.0 - s)));
}

static bool LSRecordUsable(LSRecordFix fix) {
    return isfinite(fix.time) && isfinite(fix.latitude) && isfinite(fix.longitude) &&
        fabs(fix.latitude) <= 90.0 && fabs(fix.longitude) <= 180.0;
}

void LSRecordReset(LSRecordState *state) {
    if (!state) return;
    memset(state, 0, sizeof *state);
    state->newest = -INFINITY;
    state->stillUntil = NAN;
}

static void LSRecordKeep(LSRecordState *state, LSRecordFix point) {
    if (state->count) state->distance += LSRecordMeters(state->last, point);
    state->last = point;
    state->count++;
    state->newest = fmax(state->newest, point.time);
}

size_t LSRecordAdd(LSRecordState *state, LSRecordFix fix, LSRecordFix out[2]) {
    if (!state || !out || !LSRecordUsable(fix)) return 0;
    if (!(fix.accuracy >= 0.0) || fix.accuracy > kLSWorstAccuracy) return 0;
    if (fix.time < state->newest + kLSShortestInterval) return 0;
    if (!isfinite(fix.altitude)) fix.altitude = NAN;
    if (!(fix.speed >= 0.0) || !isfinite(fix.speed)) fix.speed = NAN;
    if (state->count == 0) {
        LSRecordKeep(state, fix);
        out[0] = fix;
        return 1;
    }
    double meters = LSRecordMeters(state->last, fix);
    double elapsed = fix.time - state->last.time;
    if (meters > kLSFastestMove * elapsed + fix.accuracy + state->last.accuracy) return 0;
    // Standing still, positions wander by about their accuracy. A speed measured by the
    // satellites themselves is a better sign of movement, so then a shorter way counts.
    bool moving = fix.speed > 0.7;
    double needed = moving ? fmax(3.0, fmin(10.0, 0.2 * fix.accuracy)) : fmax(4.0, fmin(25.0, 0.7 * fix.accuracy));
    state->newest = fix.time;
    if (meters < needed) {
        state->stillUntil = fix.time;
        return 0;
    }
    size_t count = 0;
    if (isfinite(state->stillUntil) && state->stillUntil - state->last.time >= kLSShortestStay) {
        LSRecordFix leaving = state->last;
        leaving.time = state->stillUntil;
        leaving.speed = 0.0;
        LSRecordKeep(state, leaving);
        out[count++] = leaving;
    }
    state->stillUntil = NAN;
    LSRecordKeep(state, fix);
    out[count++] = fix;
    return count;
}

size_t LSRecordFinish(LSRecordState *state, LSRecordFix *out) {
    if (!state || !out || state->count == 0 || !isfinite(state->stillUntil)) return 0;
    double until = state->stillUntil;
    state->stillUntil = NAN;
    if (until - state->last.time < kLSShortestStay) return 0;
    LSRecordFix end = state->last;
    end.time = until;
    end.speed = 0.0;
    LSRecordKeep(state, end);
    *out = end;
    return 1;
}

void LSRecordRestore(LSRecordState *state, LSRecordFix point) {
    if (state && LSRecordUsable(point)) LSRecordKeep(state, point);
}

double LSRecordTypicalKmh(const LSRecordFix *points, size_t count) {
    enum { kBins = 1000 };
    double meters[kBins] = {0}, total = 0.0;
    for (size_t index = 1; index < count; index++) {
        double elapsed = points[index].time - points[index - 1].time;
        double length = LSRecordMeters(points[index - 1], points[index]);
        if (!(elapsed > 0.0) || !(length > 0.0)) continue;
        size_t bin = (size_t)fmin(kBins - 1, length / elapsed * 3.6);
        meters[bin] += length;
        total += length;
    }
    if (!(total > 0.0)) return NAN;
    double covered = 0.0;
    for (size_t bin = 0; bin < kBins; bin++) {
        covered += meters[bin];
        if (covered >= total / 2.0) return (double)bin + 0.5;
    }
    return NAN;
}

static const uint8_t kLSRecordMagic[8] = {'L', 'S', 'R', 'E', 'C', 'O', 'R', 'D'};

// Little-endian whatever the machine, like the route archive.
static void LSRecordPutDouble(double value, uint8_t *out) {
    uint64_t bits;
    memcpy(&bits, &value, sizeof bits);
    for (unsigned index = 0; index < 8; index++) out[index] = (uint8_t)(bits >> (8 * index));
}

static double LSRecordGetDouble(const uint8_t *in) {
    uint64_t bits = 0;
    for (unsigned index = 0; index < 8; index++) bits |= (uint64_t)in[index] << (8 * index);
    double value;
    memcpy(&value, &bits, sizeof value);
    return value;
}

void LSRecordPackHeader(uint8_t out[LSRecordHeaderSize]) {
    memset(out, 0, LSRecordHeaderSize);
    memcpy(out, kLSRecordMagic, sizeof kLSRecordMagic);
    out[8] = 1;                  // Version.
    out[12] = LSRecordFixSize;
}

void LSRecordPackFix(const LSRecordFix *fix, uint8_t out[LSRecordFixSize]) {
    const double values[6] = {fix->time, fix->latitude, fix->longitude, fix->altitude, fix->speed, fix->accuracy};
    for (unsigned index = 0; index < 6; index++) LSRecordPutDouble(values[index], out + 8 * index);
}

size_t LSRecordUnpack(const uint8_t *data, size_t length, LSRecordFix *out, size_t maximum) {
    if (!data || length < LSRecordHeaderSize || memcmp(data, kLSRecordMagic, sizeof kLSRecordMagic) != 0) return 0;
    if (data[8] != 1 || data[12] != LSRecordFixSize) return 0;
    size_t records = (length - LSRecordHeaderSize) / LSRecordFixSize, count = 0;
    double newest = -INFINITY;
    for (size_t index = 0; index < records && count < maximum; index++) {
        const uint8_t *in = data + LSRecordHeaderSize + index * LSRecordFixSize;
        LSRecordFix fix = {LSRecordGetDouble(in), LSRecordGetDouble(in + 8), LSRecordGetDouble(in + 16),
                           LSRecordGetDouble(in + 24), LSRecordGetDouble(in + 32), LSRecordGetDouble(in + 40)};
        // A damaged record is left out; the ones after it still line up.
        if (!LSRecordUsable(fix) || fix.time < newest) continue;
        newest = fix.time;
        if (out) out[count] = fix;
        count++;
    }
    return count;
}
