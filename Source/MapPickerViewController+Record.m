#import "MapPickerViewController+Private.h"
#import "LSRecorder.h"
#import "LSTrackIO.h"
#import "LSUnits.h"

// The recording as a track with its own timing, like one opened from a file.
static LSRoute *LSRouteFromRecording(NSData *track, NSString *name, NSString *activity) {
    NSUInteger count = track.length / sizeof(LSTrackPoint);
    const LSTrackPoint *points = track.bytes;
    if (count < 2) return nil;
    NSMutableData *coordinates = [NSMutableData dataWithLength:count * sizeof(CLLocationCoordinate2D)];
    NSMutableData *times = [NSMutableData dataWithLength:count * sizeof(double)];
    for (NSUInteger index = 0; index < count; index++) {
        ((CLLocationCoordinate2D *)coordinates.mutableBytes)[index] = CLLocationCoordinate2DMake(points[index].latitude, points[index].longitude);
        ((double *)times.mutableBytes)[index] = points[index].time - points[0].time;
    }
    return [LSRoute routeWithCoordinates:coordinates.bytes times:times.bytes count:count name:name
                           transportType:[activity isEqualToString:@"driving"] ? MKDirectionsTransportTypeAutomobile : MKDirectionsTransportTypeWalking
                               startDate:[NSDate dateWithTimeIntervalSince1970:points[0].time]];
}

static NSString *LSRecordClock(NSTimeInterval seconds) {
    long total = (long)MAX(0, floor(seconds));
    return total >= 3600 ? [NSString stringWithFormat:@"%ld:%02ld:%02ld", total / 3600, total / 60 % 60, total % 60]
                         : [NSString stringWithFormat:@"%ld:%02ld", total / 60, total % 60];
}

@implementation MapPickerViewController (LSRecordUI)

- (UIView *)buildRecordCard {
    self.recordChip = [[LSStatusChip alloc] init];
    self.recordTime = LSLabel(@"", UIFontTextStyleTitle2);
    self.recordTime.font = LSNumberFont(UIFontTextStyleTitle2, UIFontWeightSemibold, 34);
    [self.recordTime setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [self.recordTime setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIView *spacer = [[UIView alloc] init];
    [spacer setContentHuggingPriority:1 forAxis:UILayoutConstraintAxisHorizontal];
    self.recordDetail = LSLabel(@"", UIFontTextStyleSubheadline);
    self.recordDetail.numberOfLines = 0;
    self.recordNote = LSLabel(@"", UIFontTextStyleFootnote);
    self.recordNote.textColor = UIColor.secondaryLabelColor;
    self.recordNote.numberOfLines = 0;
    self.recordPrimary = LSButton(@"Stop", @"stop.fill", NO);
    [self.recordPrimary addTarget:self action:@selector(recordPrimaryTapped) forControlEvents:UIControlEventTouchUpInside];
    self.recordSecondary = LSButton(@"Continue", @"record.circle", NO);
    [self.recordSecondary addTarget:self action:@selector(continueRecording) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *buttons = LSRow(@[self.recordPrimary, self.recordSecondary], 8);
    buttons.distribution = UIStackViewDistributionFillEqually;
    UIStackView *content = LSStack(@[LSRow(@[self.recordChip, spacer, self.recordTime], 8), self.recordDetail, self.recordNote, buttons], 10);
    [content setCustomSpacing:4 afterView:self.recordDetail];
    [content setCustomSpacing:14 afterView:self.recordNote];
    self.recordCard = LSInsetPanel(content);
    self.recordCard.hidden = YES;
    [self updateRecordCard];
    return self.recordCard;
}

- (void)updateRecordCard {
    LSRecorder *recorder = LSRecorder.shared;
    BOOL idle = recorder.state == LSRecorderStateIdle, recording = recorder.state == LSRecorderStateRecording;
    LSSetHidden(self.recordCard, idle, self.view.window != nil);
    // The card takes over from the chip while there is a recording.
    if (self.recordButton.hidden == idle) self.recordButton.hidden = !idle;
    if (idle) { [self sheetContentChanged]; return; }
    [self.recordChip setTitle:recording ? @"Recording" : (recorder.interrupted ? @"Recording cut off" : @"Recording stopped")
                       symbol:recording ? @"record.circle" : @"stop.circle" color:recording ? LSErrorColor() : LSWarningColor() active:recording];
    NSString *time = LSRecordClock(recorder.duration);
    if (![self.recordTime.text isEqualToString:time]) self.recordTime.text = time;
    NSMutableString *detail = [LSDistanceText(recorder.distance, NO) mutableCopy];
    NSMutableString *spoken = [LSDistanceText(recorder.distance, YES) mutableCopy];
    if (recording && isfinite(recorder.currentSpeed)) {
        [detail appendFormat:@" · %@ now", LSSpeedText(recorder.currentSpeed * 3.6)];
        [spoken appendFormat:@", %@ now", LSSpokenSpeed(recorder.currentSpeed * 3.6)];
    }
    if (![self.recordDetail.text isEqualToString:detail]) self.recordDetail.text = detail;
    self.recordDetail.accessibilityLabel = spoken;
    NSString *note;
    if (recording) {
        note = recorder.problem ?: (recorder.runsInBackground ? @"Your real route, also while the app is in the background."
                                                              : @"Your real route, as long as this app stays open. iOS pauses it in the background.");
    } else {
        note = recorder.interrupted ? @"The app closed while it was recording. Nothing up to then is lost." : @"Not saved yet.";
    }
    if (![self.recordNote.text isEqualToString:note]) self.recordNote.text = note;
    // Measured before the card had a width, the note would stay one line high.
    CGFloat width = CGRectGetWidth(self.recordNote.bounds);
    if (width > 1 && fabs(self.recordNote.preferredMaxLayoutWidth - width) > 0.5) self.recordNote.preferredMaxLayoutWidth = width;
    NSString *title = recording ? @"Stop" : @"Save…";
    if (![self.recordPrimary.configuration.title isEqualToString:title]) {
        UIButtonConfiguration *config = self.recordPrimary.configuration;
        config.title = title;
        config.image = [UIImage systemImageNamed:recording ? @"stop.fill" : @"square.and.arrow.down"];
        self.recordPrimary.configuration = config;
        self.recordPrimary.accessibilityLabel = recording ? @"Stop recording" : @"Save or export the recording";
    }
    self.recordSecondary.hidden = recording;
    [self sheetContentChanged];
}

- (void)recordTapped {
    NSString *reason = nil;
    if ([LSRecorder.shared startWithReason:&reason]) {
        LSHapticSuccess();
        [self showMessage:@"Recording where you go." symbol:@"record.circle"];
        return;
    }
    LSHapticWarning();
    [self showMessage:reason ?: @"The recording could not be started." symbol:@"exclamationmark.triangle.fill"];
}

- (void)continueRecording {
    NSString *reason = nil;
    if ([LSRecorder.shared carryOnWithReason:&reason]) { LSHapticSuccess(); LSAnnounce(@"Recording again."); return; }
    LSHapticWarning();
    [self showMessage:reason ?: @"The recording could not be continued." symbol:@"exclamationmark.triangle.fill"];
}

- (void)recordPrimaryTapped {
    LSRecorder *recorder = LSRecorder.shared;
    if (recorder.state == LSRecorderStateRecording) {
        [recorder stop];
        LSHapticImpact(UIImpactFeedbackStyleMedium);
        if (recorder.state == LSRecorderStateIdle) { [self showMessage:@"Nothing was recorded yet." symbol:@"record.circle"]; return; }
    }
    [self finishRecording];
}

- (void)finishRecording {
    LSRecorder *recorder = LSRecorder.shared;
    recorder.wantsFinishing = NO;
    if (recorder.state != LSRecorderStateStopped || self.closed) return;
    // A phone that lay on a table all along makes no route.
    if (recorder.distance < 10) {
        __weak typeof(self) weakSelf = self;
        [self confirmAction:@"The phone hasn’t moved" message:@"There is nothing to save yet. Continue the recording, or discard it." button:@"Discard" destructive:YES action:^{
            [LSRecorder.shared discard];
            [weakSelf showMessage:@"Recording discarded." symbol:@"trash.fill"];
        }];
        return;
    }
    NSString *length = [NSString stringWithFormat:@"%@ in %@. It goes to your saved routes, ready to replay, and to a file if you want one.",
                        LSDistanceText(recorder.distance, NO), LSRecordClock(recorder.duration)];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Save the recording" message:length preferredStyle:UIAlertControllerStyleAlert];
    NSString *suggested = recorder.suggestedName;
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = suggested;
        field.placeholder = @"Route name";
        field.accessibilityLabel = @"Route name";
        field.autocapitalizationType = UITextAutocapitalizationTypeSentences;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    NSMutableArray<UIAlertAction *> *saves = [NSMutableArray array];
    for (NSString *format in @[@"", @"GPX", @"TCX", @"FIT"]) {
        UIAlertAction *action = [UIAlertAction actionWithTitle:format.length ? [NSString stringWithFormat:@"Save and export %@", format] : @"Save"
                                                         style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *item) {
            NSString *name = [LSRouteArchive validName:weakAlert.textFields.firstObject.text];
            if (name) [weakSelf keepRecordingNamed:name format:format.length ? format : nil];
        }];
        [alert addAction:action];
        [saves addObject:action];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"Discard" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *item) {
        [weakSelf confirmAction:@"Discard this recording?" message:@"It can't be brought back." button:@"Discard" destructive:YES action:^{
            [LSRecorder.shared discard];
            LSHapticWarning();
            [weakSelf showMessage:@"Recording discarded." symbol:@"trash.fill"];
        }];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Not now" style:UIAlertActionStyleCancel handler:nil]];
    alert.preferredAction = saves.firstObject;
    [alert.textFields.firstObject addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        BOOL valid = [LSRouteArchive validName:weakAlert.textFields.firstObject.text] != nil;
        for (UIAlertAction *save in weakAlert.actions) if (save.style == UIAlertActionStyleDefault) save.enabled = valid;
        weakAlert.message = valid ? length : @"Enter a name from 1 to 120 characters.";
    }] forControlEvents:UIControlEventEditingChanged];
    [self presentViewController:alert animated:LSMapAnimationsEnabled() completion:nil];
}

// The recording is only let go of once Saved has it: a shared file may never have been kept.
- (void)keepRecordingNamed:(NSString *)name format:(nullable NSString *)format {
    LSRecorder *recorder = LSRecorder.shared;
    if (recorder.state != LSRecorderStateStopped) return;
    NSData *track = recorder.trackPoints;
    NSString *activity = recorder.activity;
    BOOL full = LSRouteStore.shared.count >= LSRouteStore.capacity;
    if (full && !format) {
        LSHapticWarning();
        [self showMessage:@"You have 50 saved routes, the most there can be. Delete one, or export the recording to a file." symbol:@"exclamationmark.triangle.fill"];
        return;
    }
    // Played at its own pace; the rest are the settings in use now, which opening it later then
    // leaves alone. The speed is what it falls back to when the recorded pace is turned off.
    LSPlaybackOptions *options = [[self draftOptions] copy];
    LSTransportMode mode = [activity isEqualToString:@"driving"] ? LSTransportModeDriving : ([activity isEqualToString:@"cycling"] ? LSTransportModeCycling
        : ([activity isEqualToString:@"running"] ? LSTransportModeRunning : LSTransportModeWalking));
    LSRoutePlayback *playback = options.playback;
    playback.speedKmh = LSPresetSpeedKmh(mode);
    playback.recordedPace = YES;
    playback.paceMultiplier = 1;
    playback.variationSeed = 0;
    self.recordPrimary.enabled = NO;
    self.recordSecondary.enabled = NO;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LSRoute *route = LSRouteFromRecording(track, name, activity);
        LSRouteArchive *archive = route.archive;
        archive.name = name;
        archive.playback = playback;
        NSURL *file = format ? LSWriteTrackFile(track, name, activity, format) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            self.recordPrimary.enabled = YES;
            self.recordSecondary.enabled = YES;
            BOOL saved = archive && !full && [LSRouteStore.shared addRoute:archive];
            if (!saved && !file) {
                LSHapticWarning();
                [self showMessage:@"The recording could not be saved. It is still here; try again." symbol:@"exclamationmark.triangle.fill"];
                return;
            }
            if (saved && LSRecorder.shared.state == LSRecorderStateStopped) [LSRecorder.shared discard];
            LSHapticSuccess();
            [self reloadSavedPlaces];
            NSString *message = saved ? @"Recording saved. It’s on the Saved tab."
                : (full ? @"Exported. Saved is full with 50 routes, so the recording also stays here." : @"Exported, but not saved. The recording is still here; try again.");
            [self showMessage:message symbol:saved ? @"bookmark.fill" : @"doc.fill"];
            if (file && self && !self.closed) [self presentShareItems:@[file] from:self.view];
        });
    });
}
@end
