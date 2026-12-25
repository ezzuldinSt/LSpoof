// Host tests for the route recorder's filter and file format. Run with Tests/run.sh.
#include "../Source/LSRecordLog.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failures = 0, checks = 0;
#define CHECK(cond, ...) do { checks++; if (!(cond)) { failures++; printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

static const double kLat = 48.0, kLon = 11.0;
static LSRecordFix at(double time, double east, double north, double speed, double accuracy) {
    double perLat = 111195.0, perLon = 111195.0 * cos(kLat * 3.14159265358979323846 / 180.0);
    return (LSRecordFix){1.8e9 + time, kLat + north / perLat, kLon + east / perLon, 500, speed, accuracy};
}
typedef struct { LSRecordFix *points; size_t count; LSRecordState state; } Log;
static Log start(void) { Log log; memset(&log, 0, sizeof log); log.points = calloc(20000, sizeof(LSRecordFix)); LSRecordReset(&log.state); return log; }
static size_t add(Log *log, LSRecordFix fix) {
    LSRecordFix out[2];
    size_t count = LSRecordAdd(&log->state, fix, out);
    for (size_t i = 0; i < count; i++) log->points[log->count++] = out[i];
    return count;
}
static double noise(unsigned *seed) { *seed = *seed * 1103515245u + 12345u; return ((*seed >> 16) & 0x7fff) / 16383.5 - 1.0; }

static void testWalkWithStop(void) {
    Log log = start();
    unsigned seed = 7;
    double t = 0, x = 0;
    for (int i = 0; i < 200; i++, t++) { add(&log, at(t, x + noise(&seed), noise(&seed), 1.4, 5)); x += 1.4; }
    double walked = log.state.distance;
    CHECK(fabs(walked - 280) < 20, "a 280 m walk measures %.0f m", walked);
    // Two minutes at a shop window, with positions wandering by a few meters.
    size_t before = log.count;
    for (int i = 0; i < 120; i++, t++) add(&log, at(t, x + 3 * noise(&seed), 3 * noise(&seed), 0.1, 12));
    CHECK(log.count - before <= 2, "standing still adds no trail of jitter (%zu points)", log.count - before);
    CHECK(log.state.distance - walked < 12, "and no distance (%.1f m)", log.state.distance - walked);
    for (int i = 0; i < 60; i++, t++) { x += 1.4; add(&log, at(t, x, 0, 1.4, 5)); }
    double longest = 0; size_t pause = 0;
    for (size_t i = 1; i < log.count; i++) {
        double gap = log.points[i].time - log.points[i - 1].time;
        if (gap > longest) { longest = gap; pause = i; }
    }
    CHECK(longest > 100 && log.points[pause].latitude == log.points[pause - 1].latitude && log.points[pause].longitude == log.points[pause - 1].longitude,
          "the stay is one place twice, %.0f s apart", longest);
    CHECK(log.points[pause].speed == 0, "and leaves from standing");
    double typical = LSRecordTypicalKmh(log.points, log.count);
    CHECK(typical > 3.5 && typical < 7, "it reads as a walk (%.1f km/h)", typical);
    free(log.points);
}

static void testBadFixes(void) {
    Log log = start();
    CHECK(add(&log, at(0, 0, 0, -1, 200)) == 0, "a very rough position does not start a recording");
    CHECK(add(&log, at(0, 0, 0, -1, -1)) == 0, "nor does an invalid one");
    CHECK(add(&log, at(1, 0, 0, -1, 10)) == 1, "a good one does");
    CHECK(isnan(log.points[0].speed), "an invalid speed is kept as unknown");
    CHECK(add(&log, at(1.2, 30, 0, 10, 5)) == 0, "two positions in one moment count once");
    CHECK(add(&log, at(0.5, 30, 0, 10, 5)) == 0, "an older position is dropped");
    CHECK(add(&log, at(3, 90000, 0, 10, 5)) == 0, "a jump no plane could make is dropped");
    CHECK(add(&log, at(4, 40, 0, 13, 5)) == 1, "and the recording goes on after it");
    LSRecordFix lost = at(5, 60, 0, 13, 5); lost.latitude = NAN;
    CHECK(add(&log, lost) == 0, "a position that is no number is dropped");
    CHECK(add(&log, at(4000, 60000, 0, 20, 10)) == 1, "after a gap, a far place is believable");
    free(log.points);
}

static void testDrive(void) {
    Log log = start();
    double x = 0;
    for (int i = 0; i < 300; i++) {
        // Half the time at 14 m/s, half waiting at lights.
        double speed = i % 60 < 30 ? 14 : 0;
        x += speed;
        add(&log, at(i, x, 0, speed, 6));
    }
    double typical = LSRecordTypicalKmh(log.points, log.count);
    CHECK(typical > 45 && typical < 55, "a drive with lights reads as a drive (%.1f km/h)", typical);
    CHECK(fabs(log.state.distance - x) < 20, "distance %.0f of %.0f m", log.state.distance, x);
    CHECK(isnan(LSRecordTypicalKmh(log.points, 1)), "one point has no speed");
    free(log.points);
}

static void testFinish(void) {
    Log log = start();
    LSRecordFix end;
    CHECK(LSRecordFinish(&log.state, &end) == 0, "nothing to end in an empty recording");
    add(&log, at(0, 0, 0, 0, 5));
    for (int i = 1; i < 40; i++) add(&log, at(i, 0.5, 0, 0, 5));
    CHECK(LSRecordFinish(&log.state, &end) == 1 && fabs(end.time - 1.8e9 - 39) < 1e-6, "stopping while standing keeps the time stood");
    CHECK(LSRecordFinish(&log.state, &end) == 0, "once");
    free(log.points);
}

static void testFile(void) {
    LSRecordFix points[3] = {at(0, 0, 0, 1, 5), at(10, 20, 0, NAN, 6), at(20, 40, 5, 2, 7)};
    points[1].altitude = NAN;
    uint8_t file[LSRecordHeaderSize + 3 * LSRecordFixSize];
    LSRecordPackHeader(file);
    for (int i = 0; i < 3; i++) LSRecordPackFix(&points[i], file + LSRecordHeaderSize + i * LSRecordFixSize);
    LSRecordFix back[3];
    CHECK(LSRecordUnpack(file, sizeof file, NULL, 100) == 3, "points are counted");
    CHECK(LSRecordUnpack(file, sizeof file, back, 3) == 3, "and read");
    CHECK(back[2].latitude == points[2].latitude && back[2].time == points[2].time && back[0].speed == 1, "bit for bit");
    CHECK(isnan(back[1].altitude) && isnan(back[1].speed), "unknown stays unknown");
    CHECK(LSRecordUnpack(file, sizeof file - 20, back, 3) == 2, "a write cut short costs one point");
    CHECK(LSRecordUnpack(file, sizeof file, back, 2) == 2, "never more than there is room for");
    memset(file + LSRecordHeaderSize + LSRecordFixSize, 0xff, 8);
    CHECK(LSRecordUnpack(file, sizeof file, back, 3) == 2 && back[1].time == points[2].time, "a damaged point is left out, the next is read");
    file[8] = 9;
    CHECK(LSRecordUnpack(file, sizeof file, back, 3) == 0, "another version is not guessed at");
    CHECK(LSRecordUnpack((const uint8_t *)"nonsense", 8, back, 3) == 0, "nor is another file");
    LSRecordState state;
    LSRecordReset(&state);
    for (int i = 0; i < 3; i++) LSRecordRestore(&state, points[i]);
    CHECK(state.count == 3 && fabs(state.distance - 40.6) < 0.5, "a recording read back goes on with its distance (%.1f)", state.distance);
    LSRecordFix out[2];
    CHECK(LSRecordAdd(&state, at(15, 80, 5, 2, 5), out) == 0 && LSRecordAdd(&state, at(30, 60, 5, 2, 5), out) == 1, "and with its clock");
}

int main(void) {
    testWalkWithStop();
    testBadFixes();
    testDrive();
    testFinish();
    testFile();
    printf("record: %d checks, %d failures\n", checks, failures);
    return failures ? 1 : 0;
}
