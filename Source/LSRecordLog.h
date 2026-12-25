#ifndef LS_RECORD_LOG_H
#define LS_RECORD_LOG_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// What the route recorder keeps of the phone's positions, and how it keeps them on disk (#34).
// Plain C, so it can be tested on Linux.

typedef struct {
    double time;       // Unix seconds.
    double latitude;
    double longitude;
    double altitude;   // Meters, NAN when unknown.
    double speed;      // m/s, NAN when unknown.
    double accuracy;   // Meters, horizontal.
} LSRecordFix;

typedef struct {
    LSRecordFix last;       // The last point kept.
    double newest;          // Time of the newest usable fix, kept or not.
    double stillUntil;      // How long the phone has been standing at `last`; NAN when it is not.
    double distance;        // Meters along the points kept.
    size_t count;           // Points kept.
} LSRecordState;

void LSRecordReset(LSRecordState *state);
// Takes the next fix and writes the points to keep, 0 to 2, to out. Positions that are wrong or
// very rough are dropped, and so is the jitter of a phone that lies still: a stay becomes the
// same point twice, when it began and when it ended, which plays back as a pause.
size_t LSRecordAdd(LSRecordState *state, LSRecordFix fix, LSRecordFix out[2]);
// The point that ends a stay still going on, 0 or 1, for when the recording stops.
size_t LSRecordFinish(LSRecordState *state, LSRecordFix *out);
// Takes a point already kept, to go on with a recording read back from disk.
void LSRecordRestore(LSRecordState *state, LSRecordFix point);

// The speed most of the way was covered at, in km/h, which says walk, ride or drive better than
// an average with its stops. NAN without movement.
double LSRecordTypicalKmh(const LSRecordFix *points, size_t count);

// The file: a header, then one record per point, appended as they come. A write cut short by a
// crash loses that point only.
enum { LSRecordHeaderSize = 16, LSRecordFixSize = 48 };
void LSRecordPackHeader(uint8_t out[LSRecordHeaderSize]);
void LSRecordPackFix(const LSRecordFix *fix, uint8_t out[LSRecordFixSize]);
// Reads up to maximum points; out may be NULL to count them. 0 when it is no recording.
size_t LSRecordUnpack(const uint8_t *data, size_t length, LSRecordFix *out, size_t maximum);

#endif
