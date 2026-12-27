#import "MapPickerViewController+Private.h"
#import "LSRoads.h"
#import "PersistenceManager.h"

static NSString *LSTurnName(BOOL clockwise) { return clockwise ? @"Clockwise" : @"Counterclockwise"; }

@implementation MapPickerViewController (LSPlacesUI)

- (void)buildVisitButtons {
    __weak typeof(self) weakSelf = self;
    for (UIButton *button in @[self.fromVisitButton, self.toVisitButton]) {
        BOOL from = button == self.fromVisitButton;
        button.showsMenuAsPrimaryAction = YES;
        button.accessibilityHint = from ? @"Make it a parking garage." : @"Make it a parking garage or a drive-thru.";
        UIDeferredMenuElement *items = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
            typeof(self) self = weakSelf;
            MKPointAnnotation *place = from ? self.startPin : self.endPin;
            completion(place ? [self visitItemsForPlace:place] : @[]);
        }];
        button.menu = [UIMenu menuWithTitle:@"Type of place" children:@[items]];
        button.hidden = YES;
    }
}

- (void)updateVisitButtons {
    BOOL track = self.fetchedRoute.fromTrack;
    for (UIButton *button in @[self.fromVisitButton, self.toVisitButton]) {
        BOOL from = button == self.fromVisitButton;
        MKPointAnnotation *place = from ? self.startPin : self.endPin;
        LSPlaceVisit *visit = [self visitOfPlace:place];
        // From only has one to take away again: it comes from reversing a route.
        BOOL shown = place && !track && (!from || visit.kind == LSVisitGarage);
        if (button.hidden == shown) button.hidden = !shown;
        NSString *caption = [self visitCaptionOfPlace:place];
        if ([button.accessibilityValue ?: @"" isEqualToString:caption ?: @""] && button.configuration.image) continue;
        UIButtonConfiguration *config = button.configuration;
        config.image = [UIImage systemImageNamed:LSVisitSymbol(visit.kind)] ?: [UIImage systemImageNamed:@"building.2"];
        config.baseForegroundColor = visit ? LSAccentTextColor() : UIColor.secondaryLabelColor;
        button.configuration = config;
        button.accessibilityValue = caption;
    }
}

- (NSString *)visitCaptionOfPlace:(MKPointAnnotation *)place {
    LSPlaceVisit *visit = [self visitOfPlace:place];
    switch (visit.kind) {
        case LSVisitGarage: return [NSString stringWithFormat:@"garage, floor %d", visit.floors];
        case LSVisitDriveThru: return @"drive-thru";
        case LSVisitGate: return @"gate";
        default: return nil;
    }
}

- (NSArray<NSString *> *)visitSummaryOfRoute:(LSRoute *)route {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSUInteger index = 0; index < route.waypoints.count; index++) {
        LSPlaceVisit *visit = route.waypoints[index].visit;
        NSString *text = nil;
        // On foot it leaves by the stairs, so there is nothing to say about From.
        BOOL down = route.manoeuvres.length && ((const LSManoeuvre *)route.manoeuvres.bytes)[0].place == 0;
        if (visit.kind == LSVisitGarage && (index || down)) text = [NSString stringWithFormat:index ? @"up to floor %d in the garage" : @"down from floor %d in the garage", visit.floors];
        else if (visit.kind == LSVisitDriveThru && index) text = @"two stops in the drive-thru";
        if (text && ![parts containsObject:text]) [parts addObject:text];
    }
    return parts;
}

#pragma mark - Menu

- (UIMenu *)visitMenuForPlace:(MKPointAnnotation *)place {
    __weak typeof(self) weakSelf = self;
    UIDeferredMenuElement *items = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        completion([weakSelf visitItemsForPlace:place] ?: @[]);
    }];
    UIMenu *menu = [UIMenu menuWithTitle:@"Type of place" image:[UIImage systemImageNamed:@"building.2"] identifier:nil options:0 children:@[items]];
    NSString *caption = [self visitCaptionOfPlace:place];
    if (caption.length) menu.subtitle = [[caption substringToIndex:1].localizedUppercaseString stringByAppendingString:[caption substringFromIndex:1]];
    return menu;
}

- (NSArray<UIMenuElement *> *)visitItemsForPlace:(MKPointAnnotation *)place {
    __weak typeof(self) weakSelf = self;
    LSPlaceVisit *visit = [self visitOfPlace:place];
    int kind = visit.kind;
    BOOL from = place == self.startPin, stop = [place isKindOfClass:LSStopAnnotation.class], clockwise = visit.isClockwise;
    UIAction *(^choice)(NSString *, NSString *, NSString *, int, int) = ^UIAction *(NSString *title, NSString *subtitle, NSString *symbol, int toKind, int floors) {
        UIAction *action = [UIAction actionWithTitle:title image:symbol ? [UIImage systemImageNamed:symbol] : nil identifier:nil handler:^(__unused UIAction *item) {
            [weakSelf setVisit:[LSPlaceVisit visitWithKind:toKind floors:floors clockwise:clockwise] ofPlace:place];
        }];
        action.subtitle = subtitle;
        action.state = kind == toKind && (toKind != LSVisitGarage || visit.floors == floors) ? UIMenuElementStateOn : UIMenuElementStateOff;
        return action;
    };
    NSMutableArray<UIMenuElement *> *kinds = [NSMutableArray arrayWithObject:choice(@"Ordinary place", @"The route stops on the street", @"mappin", LSVisitPlain, 1)];
    NSMutableArray<UIMenuElement *> *floors = [NSMutableArray array];
    for (int floor = 1; floor <= LSGarageMostFloors; floor++) {
        [floors addObject:choice([NSString stringWithFormat:@"Floor %d", floor], floor == 1 ? @"Once around" : nil, nil, LSVisitGarage, floor)];
    }
    UIMenu *garage = [UIMenu menuWithTitle:@"Parking garage" image:[UIImage systemImageNamed:@"parkingsign.circle"] identifier:nil options:UIMenuOptionsSingleSelection children:floors];
    garage.subtitle = kind == LSVisitGarage ? [NSString stringWithFormat:@"Floor %d", visit.floors] : (from ? @"Drives down from a floor" : @"Once around for each floor, up to the one you pick");
    [kinds addObject:garage];
    if (!from) [kinds addObject:choice(@"Drive-thru", @"Around the building, with two stops", @"takeoutbag.and.cup.and.straw", LSVisitDriveThru, 1)];
    if (stop) [kinds addObject:choice(@"Gate", @"Waits a minute before it opens", @"hand.raised", LSVisitGate, 1)];
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray arrayWithObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:kinds]];
    if (!visit.hasPath) return items;
    // A real lane is driven as it is.
    if (!visit.lane) {
        NSMutableArray<UIMenuElement *> *turns = [NSMutableArray array];
        for (NSNumber *value in @[@NO, @YES]) {
            BOOL turn = value.boolValue;
            UIAction *action = [UIAction actionWithTitle:LSTurnName(turn) image:[UIImage systemImageNamed:turn ? @"arrow.clockwise" : @"arrow.counterclockwise"] identifier:nil handler:^(__unused UIAction *item) {
                [weakSelf setVisit:[LSPlaceVisit visitWithKind:kind floors:visit.floors clockwise:turn] ofPlace:place];
            }];
            action.state = turn == clockwise ? UIMenuElementStateOn : UIMenuElementStateOff;
            [turns addObject:action];
        }
        [items addObject:[UIMenu menuWithTitle:@"Goes around" image:nil identifier:nil options:UIMenuOptionsDisplayInline | UIMenuOptionsSingleSelection children:turns]];
    }
    NSMutableArray<UIMenuElement *> *building = [NSMutableArray arrayWithObject:[self buildingItemForPlace:place visit:visit]];
    if (visit.isShapeKnown) [building addObject:[self mapErrorItem]]; // Found, or missing from the map.
    if (LSRoads.mayLookUpBuildings) {
        UIAction *stop = [UIAction actionWithTitle:@"Stop asking OpenStreetMap" image:[UIImage systemImageNamed:@"hand.raised"] identifier:nil handler:^(__unused UIAction *item) { [weakSelf forbidRoadLookup]; }];
        stop.subtitle = @"Real roads too, if they are on";
        [building addObject:stop];
    }
    [items addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:building]];
    return items;
}

// What the path around it is based on, or the question that finds out.
- (UIAction *)buildingItemForPlace:(MKPointAnnotation *)place visit:(LSPlaceVisit *)visit {
    __weak typeof(self) weakSelf = self;
    BOOL busy = self.visitLookup == place, asked = visit.isShapeKnown, found = visit.outline || visit.lane;
    NSString *title = busy ? @"Looking up the building…" : (found ? (visit.lane ? @"Follows the real lane" : @"Follows the real building") : (asked ? @"A usual building" : @"Use the real building…"));
    UIAction *action = [UIAction actionWithTitle:title image:[UIImage systemImageNamed:found ? @"checkmark" : @"building"] identifier:nil handler:^(__unused UIAction *item) { [weakSelf askForVisitOfPlace:place]; }];
    if (!busy) action.subtitle = found ? @"© OpenStreetMap contributors" : (asked ? @"OpenStreetMap has none at this pin" : @"Asks OpenStreetMap for its outline");
    if (busy || asked) action.attributes = UIMenuElementAttributesDisabled;
    return action;
}

#pragma mark - Choosing

- (BOOL)hasPlace:(nullable MKPointAnnotation *)place {
    return place && (place == self.startPin || place == self.endPin || ([place isKindOfClass:LSStopAnnotation.class] && [self.routeStops containsObject:(LSStopAnnotation *)place]));
}

- (void)setVisit:(nullable LSPlaceVisit *)visit ofPlace:(MKPointAnnotation *)place {
    if (![self hasPlace:place] || self.closed) return;
    LSPlaceVisit *before = [self visitOfPlace:place];
    if (before == visit || (before && visit && before.kind == visit.kind && before.floors == visit.floors && before.isClockwise == visit.isClockwise)) return;
    NSString *name = place == self.startPin ? @"From" : (place == self.endPin ? @"To" : [NSString stringWithFormat:@"Stop %lu", (unsigned long)[self.routeStops indexOfObject:(LSStopAnnotation *)place] + 1]);
    [self willEditRoute:[NSString stringWithFormat:@"changed what %@ is", [name hasPrefix:@"Stop"] ? name.lowercaseString : name]];
    [self storeVisit:[visit visitWithShapeOf:before] ofPlace:place];
    LSHapticSelection();
    // The path goes on into the garage or around the building, so the route is put together again;
    // its streets are known already.
    [self rebuildAfterVisitChange];
    LSAnnounce([NSString stringWithFormat:@"%@ is %@ now.", name, [self visitCaptionOfPlace:place] ?: @"an ordinary place"]);
    [self lookUpVisitOfPlace:place];
}

- (void)askForVisitOfPlace:(MKPointAnnotation *)place {
    if ([self isPlayingDraft]) {
        [self showMessage:@"This route keeps its path while it plays. Look up the building after it." symbol:@"building"];
        return;
    }
    if (LSRoads.mayLookUpBuildings) { [self lookUpVisitOfPlace:place]; return; }
    __weak typeof(self) weakSelf = self;
    NSString *message = [NSString stringWithFormat:@"The outline of the building, and a drive-thru’s lane, come from OpenStreetMap. To find them, the coordinates of this place are sent to a public map server: %@. "
                         "It also sees your IP address, like any website. Nothing else is sent. Other places you mark as a garage or drive-thru are looked up the same way.", LSRoads.buildingServerName];
    [self confirmAction:@"Look up the building online?" message:message button:@"Look up" action:^{
        PersistenceManager.shared.buildingLookupAllowed = YES;
        [weakSelf lookUpVisitOfPlace:place];
    }];
}

- (void)lookUpVisitOfPlace:(MKPointAnnotation *)place {
    LSPlaceVisit *visit = [self visitOfPlace:place];
    if (!visit.hasPath || visit.isShapeKnown || !LSRoads.mayLookUpBuildings || self.visitLookup == place || [self isPlayingDraft]) return;
    CLLocationCoordinate2D spot = place.coordinate;
    self.visitLookup = place;
    __weak typeof(self) weakSelf = self;
    [LSRoads.shared lookUpVisit:visit at:spot completion:^(LSPlaceVisit *found) {
        typeof(self) self = weakSelf;
        if (!self) return;
        if (self.visitLookup == place) self.visitLookup = nil;
        LSPlaceVisit *now = [self visitOfPlace:place];
        if (self.closed || ![self hasPlace:place] || !now.hasPath) return;
        // Moved, or another kind of place, while the question was out.
        BOOL same = fabs(place.coordinate.latitude - spot.latitude) < 1e-7 && fabs(place.coordinate.longitude - spot.longitude) < 1e-7;
        if (!same || now.kind != visit.kind) { [self lookUpVisitOfPlace:place]; return; }
        if (!found) {
            [self showMessage:@"The building could not be looked up. The path uses a usual one." symbol:@"building"];
            return;
        }
        // A route that started meanwhile keeps the path it has, and the menu goes on saying so.
        if ([self isPlayingDraft]) return;
        [self storeVisit:[now visitWithShapeOf:found] ofPlace:place];
        if (!found.outline && !found.lane) return;
        if (self.isDrawingPath) self.visitWaitsForDrawing = YES; // Rebuilding would end it.
        else [self rebuildAfterVisitChange];
    }];
}
@end
