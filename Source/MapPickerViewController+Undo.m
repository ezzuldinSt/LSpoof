#import "MapPickerViewController+Private.h"
#import "LSUI.h"
#import "PersistenceManager.h"

// One Undo for the planner: a button on the map that takes back its edits one by one. Each edit keeps
// the whole plan from before it, with the route that was built, so nothing has to be looked up again.

static const NSUInteger kLSMostEdits = 30;

// The pin itself is kept, so its marker glides back instead of being replaced.
@interface LSPlannedPlace : NSObject
@property (nonatomic, strong) MKPointAnnotation *pin;
@property (nonatomic) CLLocationCoordinate2D coordinate;
@property (nonatomic, copy, nullable) NSString *name;
@property (nonatomic, strong) id settings;
@end
@implementation LSPlannedPlace
@end

@interface LSRouteEdit : NSObject
@property (nonatomic, copy) NSString *what;
@property (nonatomic) LSRouteEditScope scope;
@property (nonatomic, strong, nullable) LSPlannedPlace *from, *to;
@property (nonatomic, copy) NSArray<LSPlannedPlace *> *stops;
@property (nonatomic) LSEndpoint endpoint;
@property (nonatomic) NSInteger pathIndex;
@property (nonatomic, strong) LSPlaybackOptions *options;
@property (nonatomic) double speedKmh, limitFactor, paceMultiplier;
@property (nonatomic) BOOL recordedPace;
@property (nonatomic, strong, nullable) LSRoute *route;
// The planner had another route than the one that is applied.
@property (nonatomic) BOOL changed;
@property (nonatomic, strong, nullable) LSRoute *savedSource;
@property (nonatomic, copy, nullable) NSString *savedSourceID;
@end
@implementation LSRouteEdit
- (NSArray<LSPlannedPlace *> *)places {
    NSMutableArray<LSPlannedPlace *> *places = [NSMutableArray array];
    if (self.from) [places addObject:self.from];
    [places addObjectsFromArray:self.stops];
    if (self.to) [places addObject:self.to];
    return places;
}
@end

@implementation MapPickerViewController (LSRouteUndo)

#pragma mark - Keeping

- (nullable LSPlannedPlace *)plannedPlace:(nullable MKPointAnnotation *)pin {
    if (!pin) return nil;
    LSPlannedPlace *place = [[LSPlannedPlace alloc] init];
    place.pin = pin;
    // A dragged pin is already where it was dropped.
    place.coordinate = pin == self.routeDragPin ? self.routeDragFrom : pin.coordinate;
    place.name = pin.subtitle;
    place.settings = [self settingsOfPlace:pin];
    return place;
}

- (void)willEditRoute:(NSString *)what { [self willEditRoute:what scope:LSRouteEditPlaces]; }

- (void)willEditRoute:(NSString *)what scope:(LSRouteEditScope)scope {
    if (self.closed) return;
    [self keepDrawing]; // What was being drawn is an edit of its own.
    [self dismissUndoToast];
    LSRouteEdit *edit = [[LSRouteEdit alloc] init];
    edit.what = what;
    edit.scope = scope;
    edit.from = [self plannedPlace:self.startPin];
    edit.to = [self plannedPlace:self.endPin];
    NSMutableArray<LSPlannedPlace *> *stops = [NSMutableArray array];
    for (LSStopAnnotation *stop in self.routeStops) [stops addObject:[self plannedPlace:stop]];
    edit.stops = stops;
    edit.endpoint = self.endpoint;
    edit.pathIndex = self.routePathIndex;
    edit.options = [self draftOptions];
    edit.speedKmh = self.draftSpeedKmh;
    edit.limitFactor = [self limitFactor];
    edit.paceMultiplier = self.draftPaceMultiplier;
    edit.recordedPace = self.draftRecordedPace;
    edit.route = self.routeLineStale ? nil : self.fetchedRoute;
    edit.changed = self.routeDraftChanged;
    edit.savedSource = self.savedRouteSource;
    edit.savedSourceID = self.savedRouteSourceID;
    if (!self.routeEdits) self.routeEdits = [NSMutableArray array];
    [self.routeEdits addObject:edit];
    if (self.routeEdits.count > kLSMostEdits) [self.routeEdits removeObjectAtIndex:0];
    [self updateUndoButton];
}

#pragma mark - Undo

- (BOOL)canUndoRouteEdit {
    return self.routeEdits.count > 0 && self.tab == LSPickerTabRoute && !self.routeFolded && !self.isDrawingPath && !self.closed;
}

- (void)undoRouteEdit { [self takeBackRouteEditQuietly:NO]; }

- (void)takeBackRouteEditQuietly:(BOOL)quietly {
    LSRouteEdit *edit = self.routeEdits.lastObject;
    if (!edit || ![self canUndoRouteEdit]) return;
    [self.routeEdits removeLastObject];
    self.selectionRevision++; // A chooser or an import that is still out was meant for the other plan.
    LSRoute *now = self.fetchedRoute;
    BOOL samePath = edit.route && now && !self.directions && !self.routeLineStale && [now hasSamePathAs:edit.route];
    // The applied route, playing or not: the session keeps it too, to resume or replay it.
    BOOL live = samePath && !self.routeDraftChanged && now == LSSessionController.shared.retainedRoute;
    if (!samePath) [self invalidateRouteDraft];
    [self putBackPlacesOfEdit:edit];
    BOOL speeds = edit.scope == LSRouteEditSpeed || edit.scope == LSRouteEditEverything;
    if (edit.scope == LSRouteEditWaits) PersistenceManager.shared.stopDwell = edit.options.stopDwell;
    if (speeds) {
        if (edit.scope == LSRouteEditEverything) [self adoptSettingsOfOptions:edit.options roads:YES];
        self.draftSpeedKmh = edit.speedKmh;
        self.draftLimitFactor = fabs(edit.limitFactor - PersistenceManager.shared.roadLimitFactor) > 0.001 ? edit.limitFactor : 0;
    }
    if (speeds || !samePath) {
        self.draftRecordedPace = edit.recordedPace && edit.route.hasTiming;
        self.draftPaceMultiplier = edit.paceMultiplier;
    }
    if (live) {
        // The route that plays takes its old speeds and waits, and goes on from where it is.
        [self applyLegSpeedsToDraft];
        [self applyWaitsToDraft];
    } else if (samePath) {
        self.fetchedRoute = edit.route;
        self.routeDraftChanged = edit.changed;
        [self refreshRoads];
    } else if (edit.route) {
        [self putBackRouteOfEdit:edit];
    }
    self.savedRouteSource = edit.savedSource;
    self.savedRouteSourceID = edit.savedSourceID;
    [self renumberStops];
    [self rebuildStopRows];
    self.endpointSegment.selectedSegmentIndex = edit.endpoint;
    [self endpointChanged];
    [self optionsChanged:nil];
    if (!edit.route && self.startPin && self.endPin) [self fetchRoute];
    for (LSPlannedPlace *place in edit.places) [self lookUpVisitOfPlace:place.pin];
    if (!quietly) {
        LSHapticSelection();
        [self showMessage:[NSString stringWithFormat:@"Undone: %@.", edit.what] symbol:@"arrow.uturn.backward.circle.fill"];
    }
    [self updateUndoButton];
}

- (void)putBackPlacesOfEdit:(LSRouteEdit *)edit {
    NSArray<LSPlannedPlace *> *places = edit.places;
    NSMutableArray<MKPointAnnotation *> *gone = [NSMutableArray arrayWithArray:self.routeStops];
    if (self.startPin) [gone addObject:self.startPin];
    if (self.endPin) [gone addObject:self.endPin];
    for (LSPlannedPlace *place in places) [gone removeObjectIdenticalTo:place.pin];
    [self.mapView removeAnnotations:gone];
    self.startPin = (LSStartAnnotation *)edit.from.pin;
    self.endPin = (LSDestinationAnnotation *)edit.to.pin;
    [self.routeStops setArray:[edit.stops valueForKey:@"pin"]];
    self.routePathIndex = edit.pathIndex;
    self.profileSegment.selectedSegmentIndex = edit.pathIndex;
    NSArray *shown = self.mapView.annotations;
    for (LSPlannedPlace *place in places) {
        MKPointAnnotation *pin = place.pin;
        // A pin that was dragged or set by a tap is still selected, and drawn larger.
        [self.mapView deselectAnnotation:pin animated:LSMapAnimationsEnabled()];
        CLLocationCoordinate2D here = pin.coordinate, there = place.coordinate;
        BOOL moves = here.latitude != there.latitude || here.longitude != there.longitude;
        if (![shown containsObject:pin]) {
            pin.coordinate = there;
            [self.mapView addAnnotation:pin];
        } else if (moves) {
            LSAnimate(^{ pin.coordinate = there; }, nil);
        }
        pin.subtitle = place.name;
        [self setSettings:place.settings ofPlace:pin];
        MKAnnotationView *view = [self.mapView viewForAnnotation:pin];
        if ([view isKindOfClass:MKMarkerAnnotationView.class]) [self styleRouteAnnotationView:(MKMarkerAnnotationView *)view];
    }
}

- (void)putBackRouteOfEdit:(LSRouteEdit *)edit {
    // The planner may be back at the route that is applied. That one can have got the names of its
    // places since, or another speed from Faster.
    LSSessionController *session = LSSessionController.shared;
    LSRoute *applied = session.retainedRoute;
    BOOL follows = !edit.changed && [applied hasSamePathAs:edit.route];
    self.routeDraftChanged = !follows;
    [self showDraftRoute:follows ? applied : edit.route];
    BOOL plays = [self isPlayingDraft];
    if (plays) {
        self.routeEditorOpen = YES; // Where the edit was made; the planner would fold away.
        [self applyLegSpeedsToDraft];
        [self applyWaitsToDraft];
    }
    [self setRouteFeedback:plays ? @"The applied route keeps moving when you close the picker."
        : (session.snapshot.mode == LSSessionModeOff ? @"Route ready. Tap Start route when you’re ready."
           : (follows ? @"Route retained. Replay it when you’re ready." : @"Route ready. Replace the applied session to follow it."))
                      tone:plays || follows ? LSRouteToneInfo : LSRouteToneSuccess];
}

#pragma mark - Button and message

- (void)buildUndoButton {
    UIButton *button = LSPlainIconButton(@"arrow.uturn.backward", @"Undo", LSAccentTextColor(), nil);
    button.accessibilityUserInputLabels = @[@"Undo"];
    LSAddPressFeedback(button);
    [button addTarget:self action:@selector(undoRouteEdit) forControlEvents:UIControlEventTouchUpInside];
    UIView *panel = LSGlassPanel(button, 22, 0);
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    panel.hidden = YES;
    panel.alpha = 0;
    [self.mapContainer addSubview:panel];
    [NSLayoutConstraint activateConstraints:@[
        [panel.topAnchor constraintEqualToAnchor:self.mapVisibleGuide.topAnchor],
        [panel.leadingAnchor constraintEqualToAnchor:self.mapVisibleGuide.leadingAnchor]
    ]];
    self.undoButton = button;
    self.undoPanel = panel;
}

// From the first edit on it stays, dimmed once there is nothing left: a tap too many where it was
// would land on the map and move a pin.
- (void)updateUndoButton {
    BOOL show = self.routeEdits && self.tab == LSPickerTabRoute && !self.routeFolded && !self.isDrawingPath;
    if (!self.undoPanel) {
        if (!show || !self.mapVisibleGuide) return;
        [self buildUndoButton];
        [self.mapContainer layoutIfNeeded]; // It appears where it belongs instead of flying in.
    }
    LSRouteEdit *last = self.routeEdits.lastObject;
    self.undoButton.enabled = last != nil;
    self.undoButton.accessibilityLabel = last ? [NSString stringWithFormat:@"Undo: %@", last.what] : @"Undo";
    UIView *panel = self.undoPanel;
    if (show == self.undoShown) return;
    self.undoShown = show;
    panel.hidden = NO;
    BOOL motion = LSMapAnimationsEnabled();
    if (show && motion) panel.transform = CGAffineTransformMakeScale(0.6, 0.6);
    __weak typeof(self) weakSelf = self;
    LSAnimateBouncy(^{
        panel.alpha = show ? 1 : 0;
        panel.transform = show || !motion ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.6, 0.6);
    }, ^{ panel.hidden = !weakSelf.undoShown; });
}

- (void)offerUndo:(NSString *)message symbol:(NSString *)symbol {
    __weak typeof(self) weakSelf = self;
    [self offer:@"Undo" message:message symbol:symbol action:^{ [weakSelf undoRouteEdit]; }];
}

// Something to do about the latest edit, for as long as it is the latest.
- (void)offer:(NSString *)title message:(NSString *)message symbol:(NSString *)symbol action:(dispatch_block_t)action {
    LSRouteEdit *edit = self.routeEdits.lastObject;
    self.undoToastEdit = edit;
    __weak typeof(self) weakSelf = self;
    // VoiceOver moves to the message, which has the button.
    LSShowActionToast(self.view, [self toastAnchorView], message, symbol, title, ^{
        typeof(self) self = weakSelf;
        if (!self || self.closed || !edit || self.routeEdits.lastObject != edit) return;
        if (self.tab != LSPickerTabRoute) [self showTab:LSPickerTabRoute animated:YES];
        action();
    });
}

// The message is about the latest edit; after another one its button would mean the wrong thing.
- (void)dismissUndoToast {
    if (self.undoToastEdit && self.undoToastEdit == self.routeEdits.lastObject) LSDismissToast(self.view);
    self.undoToastEdit = nil;
}
@end
