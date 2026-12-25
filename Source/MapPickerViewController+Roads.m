#import "MapPickerViewController+Private.h"
#import "LSRoads.h"
#import "LSUnits.h"
#import "PersistenceManager.h"
#import "RouteMotion.h"

typedef NS_ENUM(NSInteger, LSRoadSwitch) { LSRoadSwitchLimits, LSRoadSwitchLights, LSRoadSwitchTunnels, LSRoadSwitchTraffic };
static const NSInteger kLSRoadSwitchCount = 4;

static BOOL LSRoadSwitchIsOn(LSRoadSwitch which) {
    PersistenceManager *store = PersistenceManager.shared;
    switch (which) {
        case LSRoadSwitchLimits: return store.roadLimits;
        case LSRoadSwitchLights: return store.roadLights;
        case LSRoadSwitchTunnels: return store.roadTunnels;
        case LSRoadSwitchTraffic: return store.roadTraffic;
    }
    return NO;
}
static void LSSetRoadSwitch(LSRoadSwitch which, BOOL on) {
    PersistenceManager *store = PersistenceManager.shared;
    switch (which) {
        case LSRoadSwitchLimits: store.roadLimits = on; break;
        case LSRoadSwitchLights: store.roadLights = on; break;
        case LSRoadSwitchTunnels: store.roadTunnels = on; break;
        case LSRoadSwitchTraffic: store.roadTraffic = on; break;
    }
}
// These three come from OpenStreetMap; the traffic from Apple Maps.
static BOOL LSNeedsRoadData(void) {
    return LSRoadSwitchIsOn(LSRoadSwitchLimits) || LSRoadSwitchIsOn(LSRoadSwitchLights) || LSRoadSwitchIsOn(LSRoadSwitchTunnels);
}
static NSString *LSCounted(NSUInteger count, NSString *one, NSString *many) {
    return [NSString stringWithFormat:@"%lu %@", (unsigned long)count, count == 1 ? one : many];
}

@implementation MapPickerViewController (LSRoadsUI)

- (UIView *)buildRoadsRow {
    self.roadsButton = LSChipButton(@"Real roads", @"road.lanes");
    self.roadsButton.showsMenuAsPrimaryAction = YES;
    self.roadsButton.accessibilityHint = @"Drive at the speed limits, stop at lights and signs, lose the signal in tunnels and follow the traffic.";
    __weak typeof(self) weakSelf = self;
    UIDeferredMenuElement *items = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        completion([weakSelf roadsMenuItems] ?: @[]);
    }];
    self.roadsButton.menu = [UIMenu menuWithTitle:@"Drive like on the real road" children:@[items]];
    self.roadsLabel = LSLabel(@"", UIFontTextStyleFootnote);
    self.roadsLabel.textColor = UIColor.secondaryLabelColor;
    self.roadsLabel.numberOfLines = 0;
    UIStackView *chip = LSStack(@[self.roadsButton], 0);
    chip.alignment = UIStackViewAlignmentLeading;
    UIStackView *wrap = LSStack(@[chip, self.roadsLabel], 6);
    wrap.hidden = YES;
    self.roadsWrap = wrap;
    return wrap;
}

#pragma mark - What the draft is

- (BOOL)draftDrives {
    LSRoute *route = self.fetchedRoute;
    if (route) return [LSRoads drivingDistanceOfRoute:route] > 0;
    if (self.profileSegment.selectedSegmentIndex == 1) return YES;
    return NO;
}

- (BOOL)followsLimitsOnPath:(MKDirectionsTransportType)path speed:(double)kmh {
    return PersistenceManager.shared.roadLimits && LSIsRoadSpeed(path, kmh);
}

- (double)limitFactor { return self.draftLimitFactor > 0 ? self.draftLimitFactor : PersistenceManager.shared.roadLimitFactor; }

- (NSString *)limitsPhrase {
    NSString *over = LSOverLimit([self limitFactor], YES);
    if (!over) return @"the speed limits";
    return [[over stringByReplacingOccurrencesOfString:@" percent" withString:@" %"] stringByAppendingString:@" the limits"];
}

// Whether some part of the draft is driven at the Drive speed, which limits and traffic change.
- (BOOL)draftHasRoadSpeed {
    LSRoute *route = self.fetchedRoute;
    if (!route) return LSIsRoadSpeed(MKDirectionsTransportTypeAutomobile, self.draftSpeedKmh);
    for (LSRouteLeg *leg in route.legs) if (LSIsRoadSpeed(leg.transportType, leg.hasOwnSpeed ? leg.speedKmh : self.draftSpeedKmh)) return YES;
    return NO;
}

- (NSArray<NSString *> *)roadSummaryOfRoute:(LSRoute *)route options:(LSPlaybackOptions *)options {
    if (options.recordedPace || ![LSRoads drivingDistanceOfRoute:route]) return @[];
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (options.stopsAtLights && route.road.marks.length) [parts addObject:@"stops at lights and signs"];
    if (options.losesSignal && route.road.tunnelCount) [parts addObject:@"no signal in tunnels"];
    if (options.followsTraffic && [self draftHasRoadSpeed]) {
        for (LSRouteLeg *leg in route.legs) if (isfinite(leg.trafficTime)) {
            [parts addObject:[LSRoads trafficIsStaleForRoute:route] ? @"with earlier traffic" : @"in current traffic"];
            break;
        }
    }
    return parts;
}

#pragma mark - Row

- (void)updateRoadsRow {
    BOOL shown = [self draftDrives] && !self.draftRecordedPace;
    if (self.roadsWrap.hidden == shown) self.roadsWrap.hidden = !shown;
    if (!shown) return;
    NSArray<NSString *> *names = @[@"limits", @"lights", @"tunnels", @"traffic"];
    NSMutableArray<NSString *> *on = [NSMutableArray array];
    for (NSInteger which = 0; which < kLSRoadSwitchCount; which++) if (LSRoadSwitchIsOn(which)) [on addObject:names[which]];
    NSString *title = @"Real roads";
    if (on.count == names.count) title = @"Real roads: all on";
    else if (on.count) title = [NSString stringWithFormat:@"Real roads: %@", [on componentsJoinedByString:@", "]];
    UIButtonConfiguration *config = self.roadsButton.configuration;
    if (![config.title isEqualToString:title]) {
        config.title = title;
        self.roadsButton.configuration = config;
        self.roadsButton.accessibilityLabel = title;
    }
    NSString *text = [self roadsStatus];
    if (![self.roadsLabel.text isEqualToString:text ?: @""]) self.roadsLabel.text = text ?: @"";
    self.roadsLabel.hidden = !text.length;
}

- (nullable NSString *)roadsStatus {
    LSRoads *roads = LSRoads.shared;
    LSRoute *route = self.fetchedRoute;
    if (!route) return nil;
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if (LSNeedsRoadData()) {
        LSRoadData *road = route.road;
        NSString *problem = [roads problemForRoute:route];
        if ([roads isLookingUpRoute:route]) {
            [lines addObject:@"Looking up the roads…"];
        } else if (road) {
            NSMutableArray<NSString *> *known = [NSMutableArray array];
            double driving = [LSRoads drivingDistanceOfRoute:route];
            long share = lround(100 * MIN(1, road.postedDistance / MAX(1, driving)));
            [known addObject:[NSString stringWithFormat:@"limits on %ld %% of the drive", share]];
            [known addObject:LSCounted([road countOfKind:LSMotionHaltLight], @"light", @"lights")];
            NSUInteger signs = [road countOfKind:LSMotionHaltStopSign], gates = [road countOfKind:LSMotionHaltGate];
            if (signs) [known addObject:LSCounted(signs, @"stop sign", @"stop signs")];
            if (gates) [known addObject:LSCounted(gates, @"gate", @"gates")];
            if (road.tunnelCount) [known addObject:LSCounted(road.tunnelCount, @"tunnel", @"tunnels")];
            NSString *found = [NSString stringWithFormat:@"Known: %@.", [known componentsJoinedByString:@", "]];
            if (share < 95 && PersistenceManager.shared.roadLimits) found = [found stringByAppendingString:@" The rest plays at each street’s usual speed."];
            [lines addObject:found];
            if (road.isPartial) [lines addObject:@"Part of the route could not be looked up. The menu can try again."];
            else if (!road.hasSigns) [lines addObject:@"Stop signs, gates and some lights could not be looked up. The menu can try again."];
            [lines addObject:@"© OpenStreetMap contributors"];
        } else if (problem) {
            [lines addObject:problem];
        } else if (!PersistenceManager.shared.roadLookupAllowed) {
            [lines addObject:@"The roads are not looked up yet. Choose Look up the roads in the menu."];
        }
    }
    if (PersistenceManager.shared.roadTraffic) {
        NSTimeInterval seconds = 0;
        for (LSRouteLeg *leg in route.legs) if (isfinite(leg.trafficTime)) seconds += leg.trafficTime;
        if ([roads isAskingTrafficForRoute:route]) [lines addObject:@"Asking Apple Maps about the traffic…"];
        else if (seconds > 0 && route.trafficDate) {
            BOOL today = [NSCalendar.currentCalendar isDateInToday:route.trafficDate];
            NSString *clock = [NSDateFormatter localizedStringFromDate:route.trafficDate dateStyle:today ? NSDateFormatterNoStyle : NSDateFormatterMediumStyle
                                                             timeStyle:NSDateFormatterShortStyle];
            [lines addObject:[NSString stringWithFormat:@"With the traffic %@ %@: %ld min of driving.", today ? @"at" : @"of", clock, MAX(1L, lround(seconds / 60))]];
        }
        NSString *problem = [roads trafficProblemForRoute:route];
        if (problem) [lines addObject:problem];
    }
    if ((PersistenceManager.shared.roadLimits || PersistenceManager.shared.roadTraffic) && ![self draftHasRoadSpeed]) {
        [lines addObject:@"Limits and traffic count at the Drive speed. The speed picked above stays as it is."];
    }
    return lines.count ? [lines componentsJoinedByString:@"\n"] : nil;
}

- (NSArray<UIMenuElement *> *)roadsMenuItems {
    __weak typeof(self) weakSelf = self;
    PersistenceManager *store = PersistenceManager.shared;
    NSArray<NSArray<NSString *> *> *texts = @[
        @[@"Speed limits", @"gauge.with.dots.needle.67percent", @"Drive goes as fast as each street allows"],
        @[@"Lights and stop signs", @"exclamationmark.octagon", @"Some lights are red; gates take their time to open"],
        @[@"No signal in tunnels", @"antenna.radiowaves.left.and.right.slash", @"Your app gets no new position until the exit"],
        @[@"Current traffic", @"car.2", @"Drive takes as long as Apple Maps says right now"]];
    NSMutableArray<UIMenuElement *> *switches = [NSMutableArray array];
    NSUInteger on = 0;
    for (NSInteger which = 0; which < kLSRoadSwitchCount; which++) {
        BOOL enabled = LSRoadSwitchIsOn(which);
        UIImage *image = [UIImage systemImageNamed:texts[which][1]] ?: [UIImage systemImageNamed:@"speedometer"];
        UIAction *action = [UIAction actionWithTitle:texts[which][0] image:image identifier:nil handler:^(__unused UIAction *item) {
            [weakSelf setRoadSwitches:@[@(which)] on:!enabled];
        }];
        action.subtitle = texts[which][2];
        action.state = enabled ? UIMenuElementStateOn : UIMenuElementStateOff;
        [switches addObject:action];
        on += enabled;
    }
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray arrayWithObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:switches]];
    NSMutableArray<UIMenuElement *> *more = [NSMutableArray array];
    if (store.roadLimits) {
        NSMutableArray<UIMenuElement *> *factors = [NSMutableArray array];
        double current = [self limitFactor];
        for (NSNumber *value in @[@0.8, @0.9, @1.0, @1.1, @1.2, @1.3]) {
            double factor = value.doubleValue;
            UIAction *action = [UIAction actionWithTitle:LSOverLimit(factor, NO) ?: @"At the limit" image:nil identifier:nil handler:^(__unused UIAction *item) { [weakSelf setLimitFactor:factor]; }];
            action.state = fabs(current - factor) < 0.001 ? UIMenuElementStateOn : UIMenuElementStateOff;
            [factors addObject:action];
        }
        UIMenu *over = [UIMenu menuWithTitle:@"Over or under the limit" image:[UIImage systemImageNamed:@"plusminus"] identifier:nil options:UIMenuOptionsSingleSelection children:factors];
        over.subtitle = LSOverLimit(current, NO) ?: @"At the limit";
        [more addObject:over];
    }
    BOOL all = on == (NSUInteger)kLSRoadSwitchCount;
    [more addObject:[UIAction actionWithTitle:all ? @"Turn all off" : @"Turn all on" image:[UIImage systemImageNamed:all ? @"xmark.circle" : @"checkmark.circle"] identifier:nil
                                      handler:^(__unused UIAction *item) { [weakSelf setRoadSwitches:@[@0, @1, @2, @3] on:!all]; }]];
    LSRoute *route = self.fetchedRoute;
    LSRoads *roads = LSRoads.shared;
    if (route && LSNeedsRoadData() && ![roads isLookingUpRoute:route] && !route.road.isComplete) {
        [more addObject:[UIAction actionWithTitle:route.road || [roads problemForRoute:route] ? @"Try the lookup again" : @"Look up the roads" image:[UIImage systemImageNamed:@"arrow.clockwise"] identifier:nil
                                          handler:^(__unused UIAction *item) { [weakSelf lookUpRoadsAgain]; }]];
    }
    if (route && store.roadTraffic && ![roads isAskingTrafficForRoute:route]) {
        [more addObject:[UIAction actionWithTitle:@"Update the traffic" image:[UIImage systemImageNamed:@"arrow.triangle.2.circlepath"] identifier:nil
                                          handler:^(__unused UIAction *item) { [LSRoads.shared updateTrafficForRoute:route]; }]];
    }
    if (route.road) [more addObject:[self mapErrorItem]];
    if (store.roadLookupAllowed) {
        UIAction *stop = [UIAction actionWithTitle:@"Stop asking OpenStreetMap" image:[UIImage systemImageNamed:@"hand.raised"] identifier:nil
                                           handler:^(__unused UIAction *item) { [weakSelf forbidRoadLookup]; }];
        stop.subtitle = @"Turns the first three off and asks before the next lookup";
        [more addObject:stop];
    }
    [items addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:more]];
    return items;
}

// The servers' terms ask for this link next to what comes from OpenStreetMap.
- (UIAction *)mapErrorItem {
    __weak typeof(self) weakSelf = self;
    UIAction *action = [UIAction actionWithTitle:@"Report a map error" image:[UIImage systemImageNamed:@"exclamationmark.bubble"] identifier:nil handler:^(__unused UIAction *item) {
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:@"https://www.openstreetmap.org/fixthemap"] options:@{} completionHandler:^(BOOL opened) {
            if (!opened) [weakSelf showMessage:@"Couldn’t open openstreetmap.org/fixthemap." symbol:@"exclamationmark.triangle.fill"];
        }];
    }];
    action.subtitle = @"Opens OpenStreetMap’s page in your browser";
    return action;
}

#pragma mark - Switching

// A route's line shows where someone starts and where they go, so it is only sent with a yes.
- (void)askForRoadLookup:(dispatch_block_t)allowed {
    if (PersistenceManager.shared.roadLookupAllowed) { allowed(); return; }
    NSString *message = [NSString stringWithFormat:@"The limits, lights, signs and tunnels come from OpenStreetMap. To find them, the line of your driving route, with its start and end, is sent to two public map servers: %@. "
                         "They also see your IP address, like any website. Nothing else is sent. The line only goes out while one of these is on; a place marked as a garage or drive-thru also asks for its building.", LSRoads.serverNames];
    [self confirmAction:@"Look up roads online?" message:message button:@"Look up roads" action:^{
        PersistenceManager.shared.roadLookupAllowed = YES;
        allowed();
    }];
}

- (void)forbidRoadLookup {
    PersistenceManager.shared.roadLookupAllowed = NO;
    PersistenceManager.shared.buildingLookupAllowed = NO;
    [self setRoadSwitches:@[@(LSRoadSwitchLimits), @(LSRoadSwitchLights), @(LSRoadSwitchTunnels)] on:NO];
    [self showMessage:@"No more lookups on OpenStreetMap’s servers." symbol:@"hand.raised.fill"];
}

- (void)setRoadSwitches:(NSArray<NSNumber *> *)switches on:(BOOL)on {
    __weak typeof(self) weakSelf = self;
    BOOL needsLookup = NO;
    for (NSNumber *which in switches) needsLookup = needsLookup || (on && which.integerValue != LSRoadSwitchTraffic);
    dispatch_block_t apply = ^{
        typeof(self) self = weakSelf;
        if (!self || self.closed) return;
        PersistenceManager *store = PersistenceManager.shared;
        for (NSNumber *which in switches) LSSetRoadSwitch(which.integerValue, on);
        LSHapticSelection();
        NSMutableArray<NSString *> *also = [NSMutableArray array];
        BOOL moves = NO, speeds = NO;
        for (NSNumber *which in switches) {
            moves = moves || which.integerValue == LSRoadSwitchLimits || which.integerValue == LSRoadSwitchLights;
            speeds = speeds || which.integerValue == LSRoadSwitchLimits || which.integerValue == LSRoadSwitchTraffic;
        }
        // Both of these only have an effect at the Drive speed.
        if (on && speeds && ![self draftHasRoadSpeed]) {
            self.draftSpeedKmh = LSPresetSpeedKmh(LSTransportModeDriving);
            self.draftRecordedPace = NO;
            [also addObject:@"The speed is Drive now."];
        }
        // From one limit to the next in no time, or dead stops at lights, no car can do.
        if (on && moves && !store.smoothMotion) {
            store.smoothMotion = YES;
            [also addObject:@"Motion is Smooth now, so it brakes and speeds up."];
        }
        if (on && [switches containsObject:@(LSRoadSwitchLimits)] && !store.speedVariationWasChosen) {
            store.speedVariation = 2;
            [also addObject:@"The speed varies a little."];
        }
        if (!LSNeedsRoadData()) [LSRoads.shared cancelLookup];
        [self refreshRoads];
        [self optionsChanged:on ? @"Real roads updated." : @"Turned off."];
        if (also.count) [self showMessage:[also componentsJoinedByString:@" "] symbol:@"road.lanes"];
    };
    if (needsLookup) [self askForRoadLookup:apply];
    else apply();
}

- (void)setLimitFactor:(double)factor {
    PersistenceManager.shared.roadLimitFactor = factor;
    self.draftLimitFactor = 0;
    LSHapticSelection();
    [self optionsChanged:[NSString stringWithFormat:@"Driving at %@.", [self limitsPhrase]]];
}

- (void)lookUpRoadsAgain {
    __weak typeof(self) weakSelf = self;
    [self askForRoadLookup:^{
        LSRoute *route = weakSelf.fetchedRoute;
        if (route) [LSRoads.shared lookUpRoute:route];
        [weakSelf updateRoadsRow];
    }];
}

- (void)refreshRoads {
    LSRoute *route = self.fetchedRoute;
    if (!route || ![LSRoads drivingDistanceOfRoute:route]) return;
    LSRoads *roads = LSRoads.shared;
    if (LSNeedsRoadData() && !route.road.isComplete && PersistenceManager.shared.roadLookupAllowed) [roads lookUpRoute:route];
    if (PersistenceManager.shared.roadTraffic && [LSRoads trafficIsStaleForRoute:route]) [roads updateTrafficForRoute:route];
}

// A lookup began, ended or found something. The session already took it for its own route.
- (void)roadsChanged:(NSNotification *)note {
    if (self.closed) return;
    NSDictionary *info = note.userInfo;
    LSRoute *draft = self.fetchedRoute, *asked = info[LSRoadsRouteKey], *updated = nil;
    LSRoadsUpdate update = info[LSRoadsUpdateKey];
    if (draft && draft == info[LSRoadsReplacedKey]) updated = info[LSRoadsReplacementKey];
    else if (draft && update && [draft hasSamePathAs:asked]) updated = update(draft);
    if (updated) {
        if (self.savedRouteSource == draft) self.savedRouteSource = updated;
        self.fetchedRoute = updated;
        [self updateRouteUI];
        return;
    }
    [self updateRoadsRow];
}
@end
