#import "LSRecorder.h"
#import "LSRecordLog.h"
#import "LSTrackCodec.h"
#import "LocationSpoofer.h"
#import "RouteMotion.h"

NSNotificationName const LSRecorderDidChangeNotification = @"LSRecorderDidChange";
// Without a usable position for this long, the card says so.
static const NSTimeInterval kLSSignalPatience = 20.0;
// Set once a recording was stopped, so the next launch does not take it for one cut short.
static NSString *const kLSStoppedKey = @"LSRecordingStopped";
static NSUserDefaults *LSRecorderDefaults(void) { return [[NSUserDefaults alloc] initWithSuiteName:@"com.locationspoofer.dylib"]; }

@interface LSRecorder () <CLLocationManagerDelegate> {
    LSRecordState _log;
}
@property (nonatomic) LSRecorderState state;
@property (nonatomic) BOOL interrupted;
@property (nonatomic) BOOL runsInBackground;
@property (nonatomic, strong, nullable) NSDate *startDate;
@property (nonatomic, strong, nullable) CLLocationManager *manager;
@property (nonatomic, strong) NSMutableData *points;       // LSRecordFix values.
@property (nonatomic, strong) NSURL *fileURL;
@property (nonatomic, strong, nullable) NSFileHandle *file;
@property (nonatomic, strong) dispatch_queue_t fileQueue;
@property (nonatomic, strong, nullable) NSTimer *timer;
@property (nonatomic) NSTimeInterval lastUsable;           // System uptime of the newest usable fix.
@property (nonatomic) double lastSpeed;
@property (nonatomic, copy, nullable) NSString *failure;
@property (nonatomic) BOOL restored;
@property (nonatomic) BOOL fileBroken;                    // The last write failed; the next one writes it all again.
@property (nonatomic) BOOL restoring;                     // The last launch's file is still being read.
@end

@implementation LSRecorder

+ (instancetype)shared {
    static LSRecorder *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[self alloc] init]; });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        LSRecordReset(&_log);
        _points = [NSMutableData data];
        _lastSpeed = NAN;
        _fileQueue = dispatch_queue_create("com.locationspoofer.recorder", DISPATCH_QUEUE_SERIAL);
        NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject ?: NSTemporaryDirectory();
        _fileURL = [NSURL fileURLWithPath:[[support stringByAppendingPathComponent:@"LSpoof"] stringByAppendingPathComponent:@"Recording.lsrec"]];
    }
    return self;
}

- (double)distance { return _log.distance; }
- (NSUInteger)pointCount { return _log.count; }
- (double)currentSpeed { return self.state == LSRecorderStateRecording ? self.lastSpeed : NAN; }
- (NSTimeInterval)duration {
    if (!self.startDate) return 0;
    NSTimeInterval end = self.state == LSRecorderStateRecording ? NSDate.date.timeIntervalSince1970 : MAX(_log.last.time, _log.newest);
    return MAX(0, end - self.startDate.timeIntervalSince1970);
}
- (NSString *)problem {
    if (self.state != LSRecorderStateRecording) return nil;
    if (self.failure) return self.failure;
    if (self.fileBroken) return @"The recording can’t be written to storage right now. Keep the app open until you stop it.";
    return NSProcessInfo.processInfo.systemUptime - self.lastUsable > kLSSignalPatience ? @"Waiting for a good GPS signal." : nil;
}

- (void)changed { [NSNotificationCenter.defaultCenter postNotificationName:LSRecorderDidChangeNotification object:self]; }

#pragma mark - Starting and stopping

- (void)restore {
    if (self.restored || self.state != LSRecorderStateIdle) return;
    self.restored = YES;
    self.restoring = YES;
    NSURL *url = self.fileURL;
    dispatch_async(self.fileQueue, ^{
        NSData *data = [NSData dataWithContentsOfURL:url options:0 error:NULL];
        size_t count = LSRecordUnpack(data.bytes, data.length, NULL, SIZE_MAX);
        NSMutableData *points = [NSMutableData dataWithLength:count * sizeof(LSRecordFix)];
        LSRecordUnpack(data.bytes, data.length, points.mutableBytes, count);
        // One point is no way to anywhere.
        if (data && count < 2) [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.restoring = NO;
            if (count < 2 || self.state != LSRecorderStateIdle) return;
            const LSRecordFix *fixes = points.bytes;
            LSRecordReset(&self->_log);
            for (size_t index = 0; index < count; index++) LSRecordRestore(&self->_log, fixes[index]);
            self.points = points;
            self.startDate = [NSDate dateWithTimeIntervalSince1970:fixes[0].time];
            self.interrupted = ![LSRecorderDefaults() boolForKey:kLSStoppedKey];
            self.state = LSRecorderStateStopped;
            [self changed];
        });
    });
}

- (BOOL)startWithReason:(NSString **)reason {
    if (self.state == LSRecorderStateRecording) return YES;
    if (self.state == LSRecorderStateStopped) {
        if (reason) *reason = @"Save or discard the last recording first.";
        return NO;
    }
    // A recording the last launch left must not be written over before it was read.
    [self restore];
    if (self.restoring) {
        if (reason) *reason = @"Still reading the last recording. Try again in a moment.";
        return NO;
    }
    LSRecordReset(&_log);
    self.points = [NSMutableData data];
    self.startDate = [NSDate date];
    if (![self beginUpdates:reason]) { self.startDate = nil; return NO; }
    // The first write makes the file.
    self.fileBroken = YES;
    [self write:NULL count:0];
    self.fileBroken = NO;
    return YES;
}

- (BOOL)carryOnWithReason:(NSString **)reason {
    if (self.state != LSRecorderStateStopped) return self.state == LSRecorderStateRecording;
    if (![self beginUpdates:reason]) return NO;
    dispatch_async(self.fileQueue, ^{ [self openFile]; });
    return YES;
}

- (BOOL)beginUpdates:(NSString **)reason {
    CLLocationManager *manager = [[CLLocationManager alloc] init];
    // Marked before anything else, so the hooks leave it alone and it gets real positions.
    LSMarkLibraryLocationManager(manager);
    CLAuthorizationStatus status = manager.authorizationStatus;
    if (status != kCLAuthorizationStatusAuthorizedAlways && status != kCLAuthorizationStatusAuthorizedWhenInUse) {
        if (reason) *reason = @"This app has no location access. Allow it in the app itself or in iOS Settings.";
        return NO;
    }
    if (manager.accuracyAuthorization == CLAccuracyAuthorizationReducedAccuracy) {
        if (reason) *reason = @"Precise Location is off for this app, so your route can't be recorded. Turn it on in iOS Settings.";
        return NO;
    }
    manager.delegate = self;
    manager.desiredAccuracy = kCLLocationAccuracyBest;
    manager.distanceFilter = kCLDistanceFilterNone;
    manager.activityType = CLActivityTypeOtherNavigation;
    manager.pausesLocationUpdatesAutomatically = NO;
    self.runsInBackground = [self allowBackground:manager];
    self.manager = manager;
    self.failure = nil;
    self.lastSpeed = NAN;
    self.lastUsable = NSProcessInfo.processInfo.systemUptime;
    self.interrupted = NO;
    self.wantsFinishing = NO;
    self.state = LSRecorderStateRecording;
    [LSRecorderDefaults() setBool:NO forKey:kLSStoppedKey];
    [manager startUpdatingLocation];
    [self.timer invalidate];
    self.timer = [NSTimer timerWithTimeInterval:1.0 target:self selector:@selector(changed) userInfo:nil repeats:YES];
    self.timer.tolerance = 0.2;
    [NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
    [self changed];
    return YES;
}

// Only an app built for background location may ask for it: CoreLocation throws in any other.
- (BOOL)allowBackground:(CLLocationManager *)manager {
    id modes = [NSBundle.mainBundle objectForInfoDictionaryKey:@"UIBackgroundModes"];
    if (![modes isKindOfClass:NSArray.class] || ![modes containsObject:@"location"]) return NO;
    // In a container app the Info.plist is not the one iOS goes by, so it can still refuse.
    @try {
        manager.allowsBackgroundLocationUpdates = YES;
        // The blue pill: recording in the background should never be a secret.
        manager.showsBackgroundLocationIndicator = YES;
        return YES;
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

- (void)stop {
    if (self.state != LSRecorderStateRecording) return;
    [self.manager stopUpdatingLocation];
    self.manager.delegate = nil;
    self.manager = nil;
    [self.timer invalidate];
    self.timer = nil;
    LSRecordFix end;
    if (LSRecordFinish(&_log, &end)) [self write:&end count:1];
    else [self write:NULL count:0];
    [self closeFile];
    self.lastSpeed = NAN;
    self.failure = nil;
    if (_log.count < 2) { [self discard]; return; }
    self.state = LSRecorderStateStopped;
    [LSRecorderDefaults() setBool:YES forKey:kLSStoppedKey];
    [self changed];
}

- (void)discard {
    [self.manager stopUpdatingLocation];
    self.manager.delegate = nil;
    self.manager = nil;
    [self.timer invalidate];
    self.timer = nil;
    [self closeFile];
    NSURL *url = self.fileURL;
    dispatch_async(self.fileQueue, ^{ [NSFileManager.defaultManager removeItemAtURL:url error:NULL]; });
    LSRecordReset(&_log);
    self.points = [NSMutableData data];
    self.fileBroken = NO;
    self.startDate = nil;
    self.interrupted = NO;
    self.wantsFinishing = NO;
    self.failure = nil;
    self.state = LSRecorderStateIdle;
    [self changed];
}

#pragma mark - The file

// On the file's queue, to append to what is there.
- (void)openFile {
    [self.file closeAndReturnError:NULL];
    self.file = [NSFileHandle fileHandleForWritingToURL:self.fileURL error:NULL];
    [self endAtWholeRecord];
}

// A record cut short, by a crash or a full disk, would shift every later one.
- (void)endAtWholeRecord {
    unsigned long long length = 0;
    if (![self.file seekToEndReturningOffset:&length error:NULL] || length < LSRecordHeaderSize) return;
    unsigned long long whole = LSRecordHeaderSize + (length - LSRecordHeaderSize) / LSRecordFixSize * LSRecordFixSize;
    if (whole == length) return;
    [self.file truncateAtOffset:whole error:NULL];
    [self.file seekToEndReturningOffset:NULL error:NULL];
}

- (void)closeFile {
    dispatch_async(self.fileQueue, ^{
        [self.file closeAndReturnError:NULL];
        self.file = nil;
    });
}

static NSMutableData *LSPackedFixes(const LSRecordFix *fixes, size_t count, BOOL header) {
    size_t start = header ? LSRecordHeaderSize : 0;
    NSMutableData *data = [NSMutableData dataWithLength:start + count * LSRecordFixSize];
    uint8_t *bytes = data.mutableBytes;
    if (header) LSRecordPackHeader(bytes);
    for (size_t index = 0; index < count; index++) LSRecordPackFix(&fixes[index], bytes + start + index * LSRecordFixSize);
    return data;
}

- (void)write:(const LSRecordFix *)fixes count:(size_t)count {
    if (count) [self.points appendBytes:fixes length:count * sizeof(LSRecordFix)];
    else if (!self.fileBroken) return;
    // After a failed write the whole recording goes into a new file, so nothing is missing.
    BOOL whole = self.fileBroken;
    NSData *data = whole ? LSPackedFixes(self.points.bytes, self.points.length / sizeof(LSRecordFix), YES) : LSPackedFixes(fixes, count, NO);
    NSURL *url = self.fileURL;
    dispatch_async(self.fileQueue, ^{
        BOOL written;
        if (whole) {
            [NSFileManager.defaultManager createDirectoryAtURL:url.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
            written = [data writeToURL:url options:NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication error:NULL];
            [self openFile];
            written = written && self.file;
        } else {
            written = self.file && [self.file writeData:data error:NULL];
            if (!written) [self endAtWholeRecord];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.state == LSRecorderStateRecording && self.fileBroken == written) self.fileBroken = !written;
        });
    });
}

#pragma mark - CLLocationManagerDelegate

- (void)locationManager:(CLLocationManager *)manager didUpdateLocations:(NSArray<CLLocation *> *)locations {
    if (manager != self.manager || self.state != LSRecorderStateRecording) return;
    self.failure = nil;
    for (CLLocation *location in locations) {
        double time = location.timestamp.timeIntervalSince1970;
        // The first answer can be a position from before the recording began.
        if (time < self.startDate.timeIntervalSince1970 - 2) continue;
        LSRecordFix fix = {time, location.coordinate.latitude, location.coordinate.longitude,
                           location.verticalAccuracy > 0 ? location.altitude : NAN, location.speed, location.horizontalAccuracy};
        LSRecordFix kept[2];
        double newest = _log.newest;
        size_t count = LSRecordAdd(&_log, fix, kept);
        [self write:kept count:count];
        if (count || _log.newest > newest) {
            self.lastUsable = NSProcessInfo.processInfo.systemUptime;
            self.lastSpeed = location.speed >= 0 ? location.speed : NAN;
        }
    }
}

- (void)locationManager:(CLLocationManager *)manager didFailWithError:(NSError *)error {
    if (manager != self.manager || ![error.domain isEqualToString:kCLErrorDomain]) return;
    // Anything else, such as no position yet, passes by itself.
    if (error.code == kCLErrorDenied) { self.failure = @"Location access was turned off, so nothing is being recorded."; [self changed]; }
}

- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)manager {
    if (manager != self.manager) return;
    CLAuthorizationStatus status = manager.authorizationStatus;
    BOOL allowed = status == kCLAuthorizationStatusAuthorizedAlways || status == kCLAuthorizationStatusAuthorizedWhenInUse;
    self.failure = allowed ? nil : @"Location access was turned off, so nothing is being recorded.";
    if (allowed) [manager startUpdatingLocation];
    [self changed];
}

#pragma mark - The result

- (NSData *)trackPoints {
    NSUInteger count = self.points.length / sizeof(LSRecordFix);
    const LSRecordFix *fixes = self.points.bytes;
    NSMutableData *track = [NSMutableData dataWithLength:count * sizeof(LSTrackPoint)];
    LSTrackPoint *points = track.mutableBytes;
    LSRecordState along;
    LSRecordReset(&along);
    for (NSUInteger index = 0; index < count; index++) {
        LSRecordFix fix = fixes[index];
        LSRecordRestore(&along, fix);
        points[index] = (LSTrackPoint){fix.time, fix.latitude, fix.longitude, fix.altitude, along.distance, fix.speed};
    }
    return track;
}

- (NSString *)activity {
    double kmh = LSRecordTypicalKmh(self.points.bytes, self.points.length / sizeof(LSRecordFix));
    if (!isfinite(kmh)) return @"walking";
    switch (LSMotionKindForKmh(kmh)) {
        case LSMotionKindWalking: return @"walking";
        case LSMotionKindRunning: return @"running";
        default: return kmh < 30 ? @"cycling" : @"driving";
    }
}

- (NSString *)suggestedName {
    NSDictionary<NSString *, NSString *> *names = @{@"walking": @"Walk", @"running": @"Run", @"cycling": @"Ride", @"driving": @"Drive"};
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    [formatter setLocalizedDateFormatFromTemplate:@"dMMMjmm"];
    return [NSString stringWithFormat:@"%@ on %@", names[self.activity] ?: @"Trip", [formatter stringFromDate:self.startDate ?: NSDate.date]];
}
@end
