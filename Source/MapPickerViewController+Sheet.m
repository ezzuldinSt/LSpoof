// Phone upright: the map fills the screen on every tab, and one panel stands in front of it at three
// heights. What is there comes first, so low shows the place, or a route's numbers, and the main
// button; half what to do with it; full everything. The footer with the tabs is its lower end. On its
// side a phone keeps the side panel.
#import "MapPickerViewController+Private.h"
#import "LSUI.h"
#import "SessionController.h"
#import "RouteSimulator.h"

static const CGFloat kLSGrabberRoom = 14; // Above the content, with the grabber in it.
static const CGFloat kLSPanelGap = 10;
static const CGFloat kLSPanelSide = 12; // Cards and fields end where the buttons below them do.
static const LSFadeEdges kLSPanelFade = {16, 20, 0};

// The panel's inside. It decides which drags move the panel.
@interface LSSheetBody : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIScrollView *scroll;
@property (nonatomic, weak) UITableView *table;
@property (nonatomic, weak) UIView *grabber;
@property (nonatomic) BOOL fromGrabber; // The touch that moves the panel began on its handle.
@end
@implementation LSSheetBody
// The handle takes touches over 44 pt, except where something else to tap reaches up to it.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event], *grabber = self.grabber;
    CGRect area = grabber.frame;
    area.size.height = 44;
    if (!hit || hit == grabber || !CGRectContainsPoint(area, point)) return hit;
    for (UIView *view = hit; view && view != self; view = view.superview) if ([view isKindOfClass:UIControl.class] || [view isKindOfClass:UITableViewCell.class]) return hit;
    return grabber;
}
- (BOOL)gestureRecognizer:(__unused UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    self.fromGrabber = touch.view == self.grabber;
    // Sliding a speed, and moving a row by its handle while the list is being reordered.
    BOOL control = NO;
    for (UIView *view = touch.view; view && view != self; view = view.superview) {
        if ([view isKindOfClass:UISlider.class] || (view == self.table && self.table.editing && control)) return NO;
        control = control || [view isKindOfClass:UIControl.class];
    }
    return YES;
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    CGPoint speed = [(UIPanGestureRecognizer *)gesture velocityInView:self];
    return fabs(speed.y) > fabs(speed.x);
}
- (BOOL)gestureRecognizer:(__unused UIGestureRecognizer *)gesture shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return other == self.scroll.panGestureRecognizer || other == self.table.panGestureRecognizer;
}
// The picker itself closes with a drag down: not while the panel is dragged.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return [other isKindOfClass:UIPanGestureRecognizer.class] && other.view != gesture.view && [gesture.view isDescendantOfView:other.view];
}
@end

// At its top a drag down belongs to the panel. If this scroll view took it, UIKit would close the
// picker with it, as it does for every scroll view in a sheet.
static BOOL LSLeavesDragToPanel(UIScrollView *scroll, UIGestureRecognizer *gesture) {
    return gesture == scroll.panGestureRecognizer && scroll.contentOffset.y <= 0.5 && [scroll.panGestureRecognizer velocityInView:scroll].y > 0;
}
@interface LSSheetScroll : LSFadingScrollView
@end
@implementation LSSheetScroll
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    return !LSLeavesDragToPanel(self, gesture) && [super gestureRecognizerShouldBegin:gesture];
}
@end
@implementation LSSheetTable
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    return !(self.inPanel && LSLeavesDragToPanel(self, gesture)) && [super gestureRecognizerShouldBegin:gesture];
}
@end

@interface LSGrabber : UIControl
@property (nonatomic, copy, nullable) void (^stepped)(NSInteger direction);
@end
@implementation LSGrabber {
    UIView *_bar;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    _bar = [[UIView alloc] init];
    _bar.userInteractionEnabled = NO;
    _bar.backgroundColor = UIColor.tertiaryLabelColor;
    _bar.layer.cornerRadius = 2.5;
    [self addSubview:_bar];
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = @"Panel height";
    self.accessibilityTraits = UIAccessibilityTraitAdjustable;
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    _bar.frame = CGRectMake((self.bounds.size.width - 40) / 2, 6, 40, 5);
}
- (void)accessibilityIncrement { if (self.stepped) self.stepped(1); }
- (void)accessibilityDecrement { if (self.stepped) self.stepped(-1); }
@end

@implementation MapPickerViewController (LSSheet)

- (BOOL)sheetShown { return !self.sideLayout && self.sheet; }

// While a route plays, one row of round buttons takes the place of the footer's. With very large
// text the buttons with words stay.
- (BOOL)sheetPlays {
    LSSessionMode mode = LSSessionController.shared.snapshot.mode;
    return self.sheetShown && self.tab == LSPickerTabRoute && (mode == LSSessionModeMoving || mode == LSSessionModePaused) &&
        !UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
}

- (void)buildSheet {
    LSSheetBody *body = [[LSSheetBody alloc] init];
    LSSheetScroll *scroll = [[LSSheetScroll alloc] init];
    scroll.fade = kLSPanelFade;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    scroll.scrollEnabled = NO;
    UIStackView *stack = LSStack(@[], 0);
    [scroll addSubview:stack];
    LSGrabber *grabber = [[LSGrabber alloc] init];
    __weak typeof(self) weakSelf = self;
    grabber.stepped = ^(NSInteger direction) {
        typeof(self) self = weakSelf;
        // Past a height that is the same as this one, as on Location, where all of it fits at half.
        for (NSInteger height = self.sheetHeight + direction; height >= LSSheetLow && height <= LSSheetFull; height += direction) {
            if (fabs([self sheetTopAt:height] - self.sheetTop.constant) < 1) continue;
            [self setSheetHeight:height animated:YES];
            break;
        }
    };
    [grabber addTarget:self action:@selector(grabberTapped) forControlEvents:UIControlEventTouchUpInside];
    for (UIView *view in @[scroll, grabber]) [body addSubview:view];
    body.scroll = scroll;
    body.table = self.savedTable;
    body.grabber = grabber;
    ((LSSheetTable *)self.savedTable).fade = kLSPanelFade;
    self.sheetBody = body;
    UIView *sheet = LSGlassPanel(body, 38, 0);
    [self.view insertSubview:sheet belowSubview:self.footerView];
    self.sheet = sheet;
    self.sheetScroll = scroll;
    self.sheetStack = stack;
    self.sheetGrabber = grabber;
    self.sheetTop = [sheet.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:300];
    NSLayoutConstraint *end = [scroll.bottomAnchor constraintEqualToAnchor:self.footerView.topAnchor];
    end.priority = 999;
    // Gives way to the footer: turned on its side, the screen is lower than where the panel stood.
    self.sheetTop.priority = 998;
    [NSLayoutConstraint activateConstraints:@[
        self.sheetTop, end,
        [sheet.leadingAnchor constraintEqualToAnchor:self.footerView.leadingAnchor],
        [sheet.trailingAnchor constraintEqualToAnchor:self.footerView.trailingAnchor],
        [sheet.bottomAnchor constraintEqualToAnchor:self.footerView.bottomAnchor],
        [grabber.topAnchor constraintEqualToAnchor:body.topAnchor], [grabber.centerXAnchor constraintEqualToAnchor:body.centerXAnchor],
        [grabber.widthAnchor constraintEqualToConstant:120], [grabber.heightAnchor constraintEqualToConstant:28],
        [scroll.topAnchor constraintEqualToAnchor:body.topAnchor constant:kLSGrabberRoom],
        [scroll.leadingAnchor constraintEqualToAnchor:body.leadingAnchor constant:kLSPanelSide],
        [scroll.trailingAnchor constraintEqualToAnchor:body.trailingAnchor constant:-kLSPanelSide],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor]
    ]];
    // The footer lies over the panel's lower end and drags it as well.
    UIPanGestureRecognizer *drag = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(sheetDragged:)];
    UIPanGestureRecognizer *footerDrag = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(sheetDragged:)];
    drag.delegate = body;
    footerDrag.delegate = body;
    [sheet addGestureRecognizer:drag];
    [self.footerView addGestureRecognizer:footerDrag];
    self.sheetFooterDrag = footerDrag;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(sheetFocusMoved:) name:UIAccessibilityElementFocusedNotification object:nil];
    [self buildPlayRow];
}

- (void)buildPlayRow {
    self.sheetSlower = LSTransportButton(@"tortoise.fill", @"Slower", 52, NO);
    self.sheetPlay = LSTransportButton(@"pause.fill", @"Pause route", 60, YES);
    self.sheetFaster = LSTransportButton(@"hare.fill", @"Faster", 52, NO);
    self.sheetOff = LSTransportButton(@"power", @"Turn off spoofing", 44, NO);
    UIButtonConfiguration *off = self.sheetOff.configuration;
    off.baseForegroundColor = LSErrorColor();
    off.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold];
    self.sheetOff.configuration = off;
    self.sheetSlower.accessibilityHint = @"Slows the route down one step.";
    self.sheetFaster.accessibilityHint = @"Speeds the route up one step.";
    self.sheetOff.accessibilityUserInputLabels = @[@"Turn off", @"Turn off spoofing"];
    self.sheetOff.accessibilityHint = @"The app gets its real location again.";
    [self.sheetSlower addTarget:self action:@selector(slowerTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.sheetPlay addTarget:self action:@selector(instrumentPlayPause) forControlEvents:UIControlEventTouchUpInside];
    [self.sheetFaster addTarget:self action:@selector(fasterTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.sheetOff addTarget:self action:@selector(turnOff) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *row = LSRow(@[self.sheetSlower, self.sheetPlay, self.sheetFaster, self.sheetOff], 0);
    row.alignment = UIStackViewAlignmentCenter;
    row.distribution = UIStackViewDistributionEqualSpacing;
    row.hidden = YES;
    self.playRow = row;
}

// The clock stands wherever the main button is; while the panel plays, that is its row.
- (void)placeScheduleButton {
    BOOL playing = !self.playRow.hidden && self.footerPrimaryRow.hidden;
    UIStackView *home = playing ? self.playRow : self.footerPrimaryRow;
    if (self.scheduleButton.superview == home) return;
    [self.scheduleButton removeFromSuperview];
    if (playing) [home insertArrangedSubview:self.scheduleButton atIndex:0];
    else [home addArrangedSubview:self.scheduleButton];
}

- (void)updatePlayRow {
    if (!self.sheetPlays) return;
    BOOL paused = LSSessionController.shared.snapshot.mode == LSSessionModePaused;
    NSString *label = paused ? @"Resume route" : @"Pause route";
    if (![self.sheetPlay.accessibilityLabel isEqualToString:label] || !self.sheetPlay.tag) {
        UIButtonConfiguration *config = self.sheetPlay.configuration;
        config.image = [UIImage systemImageNamed:paused ? @"play.fill" : @"pause.fill"];
        self.sheetPlay.configuration = config;
        self.sheetPlay.accessibilityLabel = label;
        self.sheetPlay.largeContentTitle = label;
        self.sheetPlay.tag = 1;
    }
    NSArray<NSArray<UIButton *> *> *pairs = @[@[self.sheetSlower, self.slowerButton], @[self.sheetFaster, self.fasterButton]];
    for (NSArray<UIButton *> *pair in pairs) {
        if (pair[0].enabled != pair[1].enabled) pair[0].enabled = pair[1].enabled;
        pair[0].accessibilityValue = pair[1].accessibilityValue;
    }
}

// The place, the planner and the Saved list move between the panel and the side panel.
- (void)arrangePanelsForSide:(BOOL)side {
    [self arrangePlannerForSide:side];
    // The place card has a glass and a scroll view of its own beside the side panel only.
    UIView *place = self.locationDetails;
    UIView *home = side ? self.mapContainer : self.sheetStack;
    if (place.superview != home) {
        [place removeFromSuperview];
        if (side) [home addSubview:place];
        else [self.sheetStack insertArrangedSubview:place atIndex:0];
    }
    LSSetPanelGlass(place, side);
    // The words stand in by as much as those on the planner's cards.
    self.placeStack.directionalLayoutMargins = side ? NSDirectionalEdgeInsetsMake(16, 16, 16, 16) : NSDirectionalEdgeInsetsMake(16, 0, 16, 0);
    NSDirectionalEdgeInsets words = NSDirectionalEdgeInsetsMake(0, side ? 0 : 16, 0, side ? 0 : 16);
    self.placeInfo.directionalLayoutMargins = words;
    ((UIStackView *)self.realNoticeLabel.superview).directionalLayoutMargins = words;
    self.placeScroll.scrollEnabled = side;
    LSSheetTable *table = self.savedTable;
    home = side ? self.sideBody : self.sheetBody;
    table.inPanel = !side;
    if (table.superview == home) return;
    [table removeFromSuperview];
    if (side) {
        [home addSubview:table];
        [NSLayoutConstraint activateConstraints:@[
            [table.topAnchor constraintEqualToAnchor:home.topAnchor], [table.bottomAnchor constraintEqualToAnchor:home.bottomAnchor],
            [table.leadingAnchor constraintEqualToAnchor:home.leadingAnchor], [table.trailingAnchor constraintEqualToAnchor:home.trailingAnchor]
        ]];
    } else {
        [home insertSubview:table belowSubview:self.sheetGrabber];
        NSLayoutConstraint *end = [table.bottomAnchor constraintEqualToAnchor:self.footerView.topAnchor];
        end.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [table.topAnchor constraintEqualToAnchor:home.topAnchor constant:kLSGrabberRoom], end,
            [table.leadingAnchor constraintEqualToAnchor:home.leadingAnchor], [table.trailingAnchor constraintEqualToAnchor:home.trailingAnchor]
        ]];
    }
    LSRenewCards(table);
}

// In the panel the planner's numbers come first and stand on it without a card of their own.
- (void)arrangePlannerForSide:(BOOL)side {
    UIStackView *home = side ? self.sideStack : self.sheetStack;
    if (self.panelsStack.superview != home) {
        [self.panelsStack removeFromSuperview];
        [home addArrangedSubview:self.panelsStack];
    }
    self.panelsStack.directionalLayoutMargins = side ? NSDirectionalEdgeInsetsMake(12, 12, 12, 12) : NSDirectionalEdgeInsetsMake(0, 0, 14, 0);
    [self.routeStatusCard removeFromSuperview];
    if (side) [self.routeDetailsStack insertArrangedSubview:self.routeStatusCard atIndex:0];
    else [self.routeCardsStack insertArrangedSubview:self.routeStatusCard atIndex:[self.routeCardsStack.arrangedSubviews indexOfObject:self.routeEndpointsCard]];
    // At half height the places come right after the numbers.
    [self.routeToolsWrap removeFromSuperview];
    [side ? self.routeStatusStack : self.routeCardsStack addArrangedSubview:self.routeToolsWrap];
    [self trimRouteStatus];
    // On the panel itself they are as wide as every other button.
    for (UIButton *button in self.routeStatusButtons) LSSetButtonReach(button, side ? 0 : 16);
    for (UIView *card in @[self.progressPanel, self.routeStatusCard]) card.backgroundColor = side ? LSCardColor() : UIColor.clearColor;
    LSRenewCards(self.panelsStack);
}

// "Route ready" needs no words over a map that shows it, above a button that says Start.
- (void)trimRouteStatus {
    BOOL trimmed = !self.sideLayout && self.fetchedRoute && self.routeFeedbackTone == LSRouteToneSuccess && [self.routeFeedback.text hasPrefix:@"Route ready"];
    if (self.routeFeedbackWrap.hidden != trimmed) self.routeFeedbackWrap.hidden = trimmed;
}

#pragma mark - Heights

// Low ends right under this.
- (UIView *)sheetLead {
    if (!self.progressPanel.hidden) return self.progressPanel;
    if (!self.recordCard.hidden) return self.recordCard;
    for (UIButton *button in @[self.routeRecoveryButton, self.buildRouteButton, self.resumeRouteButton]) if (!button.hidden) return button;
    return self.routeStatsWrap.hidden ? self.routeFeedbackWrap : self.routeStatsWrap;
}

- (CGFloat)sheetTopAt:(LSSheetHeight)height {
    CGFloat whole = self.view.bounds.size.height, foot = CGRectGetMinY(self.footerView.frame) - kLSGrabberRoom;
    CGFloat highest = CGRectGetMaxY(self.chromeView.frame) + kLSPanelGap, middle = whole * 0.45;
    if (self.tab == LSPickerTabSaved) {
        // Low leaves the tabs, for a look at the map.
        return height == LSSheetFull ? highest : (height == LSSheetHalf ? MAX(highest, MIN(middle, foot - 90)) : foot);
    }
    if (height == LSSheetFull && self.tab == LSPickerTabRoute) return highest;
    [self.sheetStack layoutIfNeeded];
    if (self.tab == LSPickerTabLocation && height != LSSheetLow) {
        // As tall as the place card. With very large text half leaves some of the map.
        CGFloat all = MAX(highest, foot - self.locationDetails.bounds.size.height);
        return height == LSSheetFull ? all : MIN(foot, MAX(all, highest + 150));
    }
    UIView *lead = self.tab == LSPickerTabLocation ? self.placeInfo : [self sheetLead];
    BOOL card = lead == self.progressPanel || lead == self.recordCard;
    CGFloat reach = CGRectGetMaxY([lead convertRect:lead.bounds toView:self.sheetStack]) + (card ? 0 : 3);
    // A quarter of the screen at least stays with the map, also with very large text.
    CGFloat low = MIN(foot, MAX(foot - reach, highest + whole * 0.25));
    return height == LSSheetLow ? low : MAX(highest, MIN(middle, low - 90));
}

- (void)setSheetEdge:(CGFloat)top {
    if (fabs(self.sheetTop.constant - top) > 0.25) self.sheetTop.constant = top;
    // Glass over the map, thicker the more there is to read on it. At full it is as thick as a sheet's.
    CGFloat low = [self sheetTopAt:LSSheetLow], half = [self sheetTopAt:LSSheetHalf], full = [self sheetTopAt:LSSheetFull];
    double rise = low - half < 1 ? 1 : MIN(1, MAX(0, (low - top) / (low - half))), rest = half - full < 1 ? self.tab != LSPickerTabLocation : MIN(1, MAX(0, (half - top) / (half - full)));
    LSSetPanelGround(self.sheet, 0.2 + 0.3 * rise + 0.2 * rest);
    // Low ends right under a line of text, and nothing goes on there.
    LSFadeEdges fade = kLSPanelFade;
    fade.bottom *= rise;
    for (LSFadingScrollView *list in @[self.sheetScroll, self.savedTable]) if (fabs(list.fade.bottom - fade.bottom) > 0.5) list.fade = fade;
}

// From the layout pass: where the panel belongs, and how far down the map is free.
- (void)placeSheet {
    if (!self.sheetShown) return;
    if (!self.sheetDragging) [self setSheetEdge:[self sheetTopAt:self.sheetHeight]];
    CGFloat edge = [self sheetTopAt:self.sheetRest];
    CGFloat constant = -(self.view.bounds.size.height - edge + kLSPanelGap);
    if (fabs(self.mapGuideToBottom.constant - constant) > 0.5) self.mapGuideToBottom.constant = constant;
}

- (UIScrollView *)sheetContent { return self.tab == LSPickerTabSaved ? self.savedTable : self.sheetScroll; }

// Below full height a drag on the content moves the panel instead of scrolling.
- (void)sheetHeightChanged {
    self.sheetScroll.scrollEnabled = self.sheetHeight == LSSheetFull;
    self.savedTable.scrollEnabled = self.sideLayout || self.sheetHeight == LSSheetFull;
    self.sheetGrabber.accessibilityValue = @[@"Low", @"Half", @"Full"][self.sheetHeight];
    // VoiceOver does not go on to a map that lies behind the whole panel.
    self.scroll.accessibilityElementsHidden = self.sheetShown && self.sheetHeight == LSSheetFull && self.tab != LSPickerTabLocation;
}

// Each tab keeps the height it was left at. Saved is a list, so it starts at full.
- (void)leaveSheetOfTab:(LSPickerTab)tab {
    if (!self.sheetHeights) self.sheetHeights = [NSMutableDictionary dictionary];
    self.sheetHeights[@(tab)] = @[@(self.sheetHeight), @(self.sheetRest)];
}
- (void)enterSheetOfTab:(LSPickerTab)tab {
    NSArray<NSNumber *> *kept = self.sheetHeights[@(tab)] ?: (tab == LSPickerTabSaved ? @[@(LSSheetFull), @(LSSheetHalf)] : @[@(LSSheetHalf), @(LSSheetHalf)]);
    self.sheetHeight = kept[0].integerValue;
    self.sheetRest = kept[1].integerValue;
    [self sheetHeightChanged];
}

- (void)setSheetHeight:(LSSheetHeight)height animated:(BOOL)animated {
    [self setSheetHeight:height speed:0 animated:animated];
}

- (void)setSheetHeight:(LSSheetHeight)height speed:(CGFloat)speed animated:(BOOL)animated {
    CLLocationCoordinate2D middle = [self.mapView convertPoint:[self middleOfFreeMap] toCoordinateFromView:self.mapView];
    BOOL moved = height != LSSheetFull && height != self.sheetRest;
    // A message over the map would end up on the header; and lower down no field is in sight.
    if (height == LSSheetFull && self.sheetHeight != height && self.sheetShown) LSDismissToast(self.view);
    if (height != LSSheetFull && self.sheetShown) [self.view endEditing:YES];
    self.sheetHeight = height;
    if (height != LSSheetFull) self.sheetRest = height;
    [self sheetHeightChanged];
    if (!self.sheetShown) return;
    if (height != LSSheetFull) [self.sheetContent setContentOffset:CGPointZero animated:animated && LSMapAnimationsEnabled()];
    dispatch_block_t move = ^{ [self placeSheet]; [self.view layoutIfNeeded]; };
    if (animated && LSMapAnimationsEnabled()) {
        CGFloat way = [self sheetTopAt:height] - self.sheetTop.constant;
        CGFloat start = fabs(way) > 1 ? MIN(12, MAX(-12, speed / way)) : 0;
        [UIView animateWithDuration:0.42 delay:0 usingSpringWithDamping:0.88 initialSpringVelocity:start
                            options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState animations:move completion:nil];
    } else move();
    if (moved) [self keepMapClearOfSheet:middle];
}

// A route that was in sight as a whole stays so; otherwise the middle stays the middle.
- (void)keepMapClearOfSheet:(CLLocationCoordinate2D)middle {
    if (self.isDrawingPath || !self.didInitialMapFit) return;
    NSUInteger revision = ++self.sheetMapRevision;
    __weak typeof(self) weakSelf = self;
    // One step later: the map has its new margins then.
    dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (!self || self.closed || revision != self.sheetMapRevision || self.isDrawingPath) return;
        if (self.tab == LSPickerTabRoute && self.routeFitted && self.routePolyline) [self focusMapOnRect:self.routePolyline.boundingMapRect animated:YES];
        else if (CLLocationCoordinate2DIsValid(middle)) [self centerMapOn:middle animated:YES];
    });
}

// The numbers changed or other buttons came: low follows them.
- (void)sheetContentChanged {
    if (!self.sheetShown || self.sheetDragging || !self.view.window) return;
    [self placeScheduleButton];
    CGFloat top = [self sheetTopAt:self.sheetHeight], was = self.mapGuideToBottom.constant;
    if (fabs(top - self.sheetTop.constant) < 0.5) return;
    LSAnimate(^{ [self placeSheet]; [self.view layoutIfNeeded]; }, nil);
    if (fabs(self.mapGuideToBottom.constant - was) > 24 && self.routeFitted) [self keepMapClearOfSheet:kCLLocationCoordinate2DInvalid];
}

// VoiceOver goes on to what lies below the panel's edge: the panel rises for it.
- (void)sheetFocusMoved:(NSNotification *)note {
    UIView *view = note.userInfo[UIAccessibilityFocusedElementKey];
    if (!self.sheetShown || self.closed || self.sheetHeight == LSSheetFull || ![view isKindOfClass:UIView.class] || ![view isDescendantOfView:self.sheetContent]) return;
    CGRect frame = [view convertRect:view.bounds toView:self.view];
    if (CGRectGetMaxY(frame) > CGRectGetMinY(self.footerView.frame) + 1) [self setSheetHeight:LSSheetFull animated:YES];
}

- (void)grabberTapped {
    LSHapticSelection();
    LSSheetHeight other = self.tab == LSPickerTabSaved ? LSSheetFull : LSSheetLow;
    [self setSheetHeight:self.sheetHeight == LSSheetHalf ? other : LSSheetHalf animated:YES];
}

#pragma mark - Dragging

- (BOOL)dragsByGrabber:(UIPanGestureRecognizer *)drag { return drag != self.sheetFooterDrag && ((LSSheetBody *)self.sheetBody).fromGrabber; }

- (void)sheetDragged:(UIPanGestureRecognizer *)drag {
    if (!self.sheetShown) return;
    CGFloat y = [drag translationInView:self.view].y, speed = [drag velocityInView:self.view].y;
    CGFloat full = [self sheetTopAt:LSSheetFull], low = [self sheetTopAt:LSSheetLow];
    switch (drag.state) {
        case UIGestureRecognizerStateBegan:
            // At full height the content scrolls first, unless the drag starts on the grabber or the footer.
            if (self.sheetHeight == LSSheetFull && drag != self.sheetFooterDrag && ![self dragsByGrabber:drag] &&
                CGRectContainsPoint(self.sheetContent.bounds, [drag locationInView:self.sheetContent])) break;
            [self beginSheetDragAt:y];
            break;
        case UIGestureRecognizerStateChanged: {
            if (!self.sheetDragging) {
                if (self.sheetContent.contentOffset.y > 0 || speed <= 0) break;
                [self beginSheetDragAt:y];
            }
            if (self.sheetHeight == LSSheetFull && self.sheetContent.contentOffset.y != 0 && ![self dragsByGrabber:drag]) self.sheetContent.contentOffset = CGPointZero;
            CGFloat top = self.sheetDragTop + y - self.sheetDragFrom;
            if (top < full) top = full - (full - top) * 0.25;
            if (top > low) top = low + (top - low) * 0.25;
            [self setSheetEdge:top];
            break;
        }
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed: {
            if (!self.sheetDragging) break;
            self.sheetDragging = NO;
            CGFloat landing = self.sheetTop.constant + speed * 0.18;
            LSSheetHeight best = LSSheetLow;
            for (LSSheetHeight height = LSSheetLow; height <= LSSheetFull; height++) {
                if (fabs([self sheetTopAt:height] - landing) < fabs([self sheetTopAt:best] - landing)) best = height;
            }
            if (best != self.sheetHeight) LSHapticSelection();
            [self setSheetHeight:best speed:speed animated:YES];
            break;
        }
        default: break;
    }
}

- (void)beginSheetDragAt:(CGFloat)y {
    [self.view endEditing:YES];
    self.sheetDragging = YES;
    self.sheetDragFrom = y;
    self.sheetDragTop = self.sheetTop.constant;
}

@end
