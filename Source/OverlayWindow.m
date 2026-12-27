#import "OverlayWindow.h"
#import "LSPlaceNames.h"
#import "LSRecorder.h"
#import "LSRoads.h"
#import "MapPickerViewController.h"
#import "LSHooking.h"
#import "LSMiniPlayer.h"
#import "LSOverlayRoot.h"
#import "BookmarksManager.h"
#import "PersistenceManager.h"
#import "SessionController.h"
#import "LSSteering.h"
#import "LSStickView.h"
#import "LSUI.h"
#import "LSUnits.h"
#import <objc/runtime.h>

// An opener window never becomes key and only its actual button receives touches, with the player
// that grows out of it, plus the quick-action menu UIKit shows in this window while it is open.
@interface LSOpenerWindow : UIWindow
@property (nonatomic, weak) UIView *opener;
@property (nonatomic, weak) UIView *player;
@end
@implementation LSOpenerWindow
- (BOOL)canBecomeKeyWindow { return NO; }
// Asked by UIKit: the status bar stays the app's, white, black or hidden.
- (BOOL)_canAffectStatusBarAppearance { return NO; }
- (void)sendEvent:(UIEvent *)event {
    [super sendEvent:event];
    [LSMenuCatcher window:self handledEvent:event];
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (!hit) return nil;
    // While a menu is open, touches beside it close it.
    if ([hit isKindOfClass:LSMenuCatcher.class]) return hit;
    UIView *player = self.player;
    if (hit == self.opener || [hit isDescendantOfView:self.opener] || (player && [hit isDescendantOfView:player])) return hit;
    UIView *root = self.rootViewController.view;
    // The open menu lives outside the root view; everything else passes through to the app.
    if (root && hit != self && hit != root && ![hit isDescendantOfView:root]) return hit;
    return nil;
}
@end

// MARK: - Opener look and behaviour

// Floating opener: a glass disc that shows the session at a glance, can be thrown to
// either side (or pushed into the edge to tuck it away), remembers where it was left,
// and steps back to a faint ghost while it is not being used.
static NSString * const kLSOpenerSideKey = @"LSOpenerSide";
static NSString * const kLSOpenerYKey = @"LSOpenerY";
static NSString * const kLSOpenerTuckedKey = @"LSOpenerTucked";
static NSString * const kLSOpenerHintKey = @"LSOpenerHintShown";
static NSString * const kLSOpenerTuckHintKey = @"LSOpenerTuckHintShown";
static const CGFloat kLSOpenerSize = 56;
static const CGFloat kLSOpenerMargin = 10;      // from the safe area when docked
static const CGFloat kLSOpenerDiscInset = 4;    // glass rim around the state disc
static const CGFloat kLSOpenerTabWidth = 30;    // what stays on screen when tucked
static const CGFloat kLSOpenerRecordDot = 14;   // the red dot while recording, with its rim
static const NSTimeInterval kLSOpenerIdleDelay = 4;
static const NSTimeInterval kLSOpenerPlayerDelay = 8; // unused, the player goes back into the button
static const CGFloat kLSOpenerPlayerWidth = 420;

static NSUserDefaults *LSOpenerDefaults(void) {
    static NSUserDefaults *defaults;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ defaults = [[NSUserDefaults alloc] initWithSuiteName:@"com.locationspoofer.dylib"]; });
    return defaults;
}

// Past a limit the opener follows the finger less and less, like a scroll view.
static CGFloat LSRubberBand(CGFloat value, CGFloat minimum, CGFloat maximum, CGFloat dimension) {
    if (maximum < minimum) maximum = minimum;
    CGFloat over = value < minimum ? minimum - value : (value > maximum ? value - maximum : 0);
    if (over <= 0 || dimension <= 0) return value;
    CGFloat eased = (1 - 1 / (over * 0.55 / dimension + 1)) * dimension;
    return value < minimum ? minimum - eased : maximum + eased;
}
// Where a flick would come to rest if it decelerated like a scroll view.
static CGFloat LSProjectedDistance(CGFloat velocity) {
    const CGFloat rate = 0.995;
    return velocity / 1000 * rate / (1 - rate);
}
// UIKit springs take velocity relative to the distance left to travel.
static CGFloat LSRelativeVelocity(CGFloat velocity, CGFloat distance) {
    if (fabs(distance) < 1 || !isfinite(velocity)) return 0;
    return MAX(-30, MIN(30, velocity / distance));
}

// Fill shades keep the white glyph and ring legible in both appearances.
static UIColor *LSOpenerDiscColor(LSSessionMode mode) {
    switch (mode) {
        case LSSessionModeStatic: return LSFillColor(LSAccentColor());
        case LSSessionModeMoving: return LSFillColor(LSSuccessColor());
        case LSSessionModePaused: return LSFillColor(LSWarningColor());
        case LSSessionModeOff: break;
    }
    return UIColor.clearColor;
}
static NSString *LSOpenerSymbol(LSSessionMode mode) {
    // Moving uses a plain arrow so it can turn with the route's heading.
    switch (mode) {
        case LSSessionModeOff: return @"location.fill";
        case LSSessionModeMoving: return @"location.north.fill";
        case LSSessionModeStatic:
        case LSSessionModePaused: break;
    }
    return LSSessionSymbol(mode);
}
static NSString *LSOpenerAnnouncement(LSSessionMode mode) {
    return mode == LSSessionModeOff ? @"Spoofing is off" : LSSessionTitle(mode);
}
// Two scenes can each show an opener; one spoken message is enough.
static void LSOpenerAnnounce(NSString *message) {
    static NSString *last;
    static CFTimeInterval lastTime;
    CFTimeInterval now = CACurrentMediaTime();
    if ([message isEqualToString:last] && now - lastTime < 1) return;
    last = message;
    lastTime = now;
    LSAnnounce(message);
}

static double LSOpenerRouteProgress(void) {
    LSRouteSimulator *engine = LSRouteSimulator.shared;
    double total = engine.totalDistance;
    return total > 0 && isfinite(total) ? MAX(0, MIN(1, engine.distanceCovered / total)) : 0;
}
static BOOL LSOpenerRouteComplete(void) {
    LSRouteSimulator *engine = LSRouteSimulator.shared;
    return LSSessionController.shared.retainedRoute && engine.totalDistance > 0 && engine.distanceCovered >= engine.totalDistance;
}
static NSString *LSOpenerSpeedText(void) {
    LSRouteSimulator *engine = LSRouteSimulator.shared;
    LSPlaybackOptions *options = engine.options;
    if (engine.currentLegFollowsRoad) return LSRoadSpeedText(engine, NO);
    return options.recordedPace && engine.route.hasTiming
        ? [NSString stringWithFormat:@"Recorded pace ×%@", LSFormatDecimal(options.paceMultiplier, 2)]
        : LSSpeedText(engine.setSpeedKmh);
}
// Seconds the route that plays still stands at a light, a stop or a gate; NAN while it moves.
static double LSOpenerWait(void) {
    LSSessionSnapshot *snapshot = LSSessionController.shared.snapshot;
    double wait = NAN;
    if (snapshot.mode == LSSessionModeMoving && !snapshot.steered) LSPlaybackState(LSRouteSimulator.shared, NULL, NULL, &wait);
    return isfinite(wait) ? MAX(0, wait) : NAN;
}
// The held spot (not where it is wandering just now), or the last one while spoofing is off.
static CLLocationCoordinate2D LSOpenerSpot(void) {
    PersistenceManager *store = PersistenceManager.shared;
    CLLocation *location = LSSessionController.shared.snapshot.location;
    return store.hasStoredCoordinate ? store.spoofCoordinate : (location ? location.coordinate : kCLLocationCoordinate2DInvalid);
}
// What is happening now: the quick menu's header, or the button's VoiceOver value.
static NSString *LSOpenerStatus(BOOL spoken) {
    LSSessionSnapshot *snapshot = LSSessionController.shared.snapshot;
    LSSessionMode mode = snapshot.mode;
    if (snapshot.steered) {
        double kmh = snapshot.location.speed * 3.6;
        return [@[@"Moving by hand", spoken ? LSSpokenSpeed(kmh) : LSSpeedText(kmh), LSSteering.shared.direction] componentsJoinedByString:spoken ? @", " : @" · "];
    }
    LSRouteSimulator *engine = LSRouteSimulator.shared;
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObject:spoken ? LSOpenerAnnouncement(mode) : LSSessionTitle(mode)];
    if (mode == LSSessionModeMoving || mode == LSSessionModePaused) {
        double wait = NAN;
        // The same words as in the picker.
        parts[0] = LSPlaybackState(engine, NULL, NULL, &wait);
        if (engine.signalLost) [parts addObject:mode == LSSessionModePaused ? @"no signal in the tunnel" : @"no signal"];
        [parts addObject:[NSString stringWithFormat:spoken ? @"%.0f percent done" : @"%.0f%%", floor(LSOpenerRouteProgress() * 100)]];
        if (isfinite(wait)) {
            [parts addObject:[NSString stringWithFormat:@"moving on in %@", LSTimeLeftText(wait, spoken)]];
        } else {
            // Creeping in a garage, whatever speed is set.
            double kmh = engine.currentSpeed * 3.6;
            BOOL creeping = mode == LSSessionModeMoving && LSVisitState(engine);
            [parts addObject:creeping ? (spoken ? LSSpokenSpeed(kmh) : LSSpeedText(kmh)) : LSOpenerSpeedText()];
            double left = mode == LSSessionModeMoving ? [engine remainingTimeEstimate] : NAN;
            if (isfinite(left) && left > 0) [parts addObject:[NSString stringWithFormat:@"%@ left", LSTimeLeftText(left, spoken)]];
        }
    } else if (mode == LSSessionModeStatic) {
        CLLocationCoordinate2D spot = LSOpenerSpot();
        NSString *name = LSKnownPlaceName(spot);
        if (name) [parts addObject:name];
        else if (!spoken && CLLocationCoordinate2DIsValid(spot)) [parts addObject:LSCoordinateText(spot)];
    }
    if (spoken && LSRecorder.shared.state == LSRecorderStateRecording) [parts addObject:@"recording your real route"];
    return [parts componentsJoinedByString:spoken ? @", " : @" · "];
}

// The opener's own view. While tucked its touch area reaches past the visible tab, so
// the sliver left on screen is still a full-size target.
@interface LSOpenerView : UIView
@property (nonatomic) UIEdgeInsets hitInsets;
@end
@implementation LSOpenerView
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)event;
    return CGRectContainsPoint(UIEdgeInsetsInsetRect(self.bounds, self.hitInsets), point);
}
@end

// Alpha mask for the hint bubble: rounded body plus a tail, as one shape.
@interface LSHintShapeView : UIView
@end
@implementation LSHintShapeView
+ (Class)layerClass { return CAShapeLayer.class; }
@end

@interface LSOpenerViewController : LSOverlayRootController
@property (nonatomic, copy, nullable) void (^openPicker)(void);
@property (nonatomic, readonly) UIView *opener;
@property (nonatomic, readonly) LSMiniPlayer *player;
@property (nonatomic) BOOL leaving;
// The app was touched.
- (void)touchedElsewhere;
- (void)openerDidAppear;
- (void)openerWillHide;
- (void)leaveWithCompletion:(dispatch_block_t)completion;
// Called by the button.
- (void)wake;
- (void)activateFromAccessibility:(BOOL)accessibility;
- (void)menuWillShow;
- (void)menuDidEnd;
- (NSArray<UIAccessibilityCustomAction *> *)accessibilityQuickActions;
- (UIMenu *)openerMenu;
@end

// The touch, menu and accessibility element. Its value and actions are built on demand,
// so nothing is computed for VoiceOver while it is off.
@interface LSOpenerButton : LSMenuButton
@property (nonatomic, weak) LSOpenerViewController *owner;
@end
@implementation LSOpenerButton
- (NSString *)accessibilityValue { return LSOpenerStatus(YES); }
- (NSArray<UIAccessibilityCustomAction *> *)accessibilityCustomActions {
    NSArray<UIAccessibilityCustomAction *> *mine = [self.owner accessibilityQuickActions] ?: @[];
    NSArray<UIAccessibilityCustomAction *> *system = [super accessibilityCustomActions];
    return system.count ? [mine arrayByAddingObjectsFromArray:system] : mine;
}
- (BOOL)accessibilityActivate {
    [self.owner activateFromAccessibility:YES];
    return YES;
}
- (void)accessibilityElementDidBecomeFocused { [self.owner wake]; }
// Rebuilt at the moment UIKit asks for it (touch, pointer or keyboard), so its header is current.
- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction configurationForMenuAtLocation:(CGPoint)location {
    LSOpenerViewController *owner = self.owner;
    if (owner) self.menu = [owner openerMenu];
    return [super contextMenuInteraction:interaction configurationForMenuAtLocation:location];
}
- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction willDisplayMenuForConfiguration:(UIContextMenuConfiguration *)configuration animator:(id<UIContextMenuInteractionAnimating>)animator {
    [super contextMenuInteraction:interaction willDisplayMenuForConfiguration:configuration animator:animator];
    [self.owner menuWillShow];
}
- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction willEndForConfiguration:(UIContextMenuConfiguration *)configuration animator:(id<UIContextMenuInteractionAnimating>)animator {
    [super contextMenuInteraction:interaction willEndForConfiguration:configuration animator:animator];
    [self.owner menuDidEnd];
}
@end

@interface LSOpenerViewController () <UIGestureRecognizerDelegate>
@property (nonatomic, strong) LSOpenerView *container;
@property (nonatomic, strong) LSMiniPlayer *player;
@property (nonatomic, strong, nullable) NSTimer *playerTimer;
@property (nonatomic) CFTimeInterval lastPlayerUpdate;
@property (nonatomic, strong) CALayer *halo;
@property (nonatomic, strong) UIVisualEffectView *glass;
@property (nonatomic, strong, nullable) UIVisualEffect *glassEffect;
@property (nonatomic, strong) UIView *backing;
@property (nonatomic, strong) UIView *content;
@property (nonatomic, strong) UIView *face;
@property (nonatomic, strong) UIView *disc;
@property (nonatomic, strong) CAShapeLayer *trackLayer;
@property (nonatomic, strong) CAShapeLayer *progressLayer;
@property (nonatomic, strong) UIImageView *glyph;
@property (nonatomic, strong) UILabel *countdown;
@property (nonatomic, strong) UIView *recordDot;
@property (nonatomic, strong) UIImageView *tabGlyph;
@property (nonatomic, strong) UIView *tabProgress;
@property (nonatomic, strong) CAShapeLayer *tabTrackLayer;
@property (nonatomic, strong) CAShapeLayer *tabProgressLayer;
@property (nonatomic, strong, nullable) CAShapeLayer *hintOutline;
@property (nonatomic, strong) LSOpenerButton *button;
@property (nonatomic, strong) UITapGestureRecognizer *tabTap;
@property (nonatomic, strong, nullable) UIVisualEffectView *hint;
@property (nonatomic, strong, nullable) UIView *hintGround;
@property (nonatomic, strong, nullable) UILabel *hintLabel;
@property (nonatomic, strong, nullable) UIVisualEffect *hintEffect;
@property (nonatomic, strong, nullable) UIViewPropertyAnimator *snapAnimator;
@property (nonatomic, strong, nullable) NSTimer *dimTimer;
@property (nonatomic) LSSessionMode shownMode;
@property (nonatomic) BOOL hasShownMode;
@property (nonatomic) BOOL shownByHand;
// While the route waits the disc turns to the paused colour, the ring runs down and the seconds
// stand in for the arrow.
@property (nonatomic) BOOL shownWaiting;
@property (nonatomic) double waitTotal;
@property (nonatomic) long shownCountdown;
@property (nonatomic) CFTimeInterval lastRingUpdate;
@property (nonatomic) CFTimeInterval lastHeadingUpdate;
@property (nonatomic) CGFloat glyphAngle;
@property (nonatomic) CGPoint dragOrigin;
@property (nonatomic) NSUInteger snapGeneration;
@property (nonatomic) NSUInteger visibilityGeneration;
@property (nonatomic) BOOL dragging, lifted, pressed, dimmed, menuOpen, tucked, right;
@property (nonatomic) BOOL dragProjectedRight, dragInTuckZone, dragZoneRight, offFromQuickAction, arrivalPeek;
@end

@implementation LSOpenerViewController
- (void)loadView {
    UIView *view = [[UIView alloc] init];
    view.backgroundColor = UIColor.clearColor;
    view.accessibilityViewIsModal = NO;
    self.view = view;
}
- (UIView *)opener { return self.container; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.right = YES;
    CGRect bounds = CGRectMake(0, 0, kLSOpenerSize, kLSOpenerSize);
    LSOpenerView *container = [[LSOpenerView alloc] initWithFrame:bounds];
    container.layer.shadowColor = UIColor.blackColor.CGColor;
    container.layer.shadowOffset = CGSizeMake(0, 4);
    container.layer.shadowRadius = 10;
    // An explicit path keeps the always-visible shadow out of an offscreen pass while the host redraws.
    container.layer.shadowPath = [UIBezierPath bezierPathWithOvalInRect:bounds].CGPath;
    [self.view addSubview:container];
    self.container = container;
    [self buildPlayer];

    // Slow breathing ring behind the glass while a route plays.
    CALayer *halo = [CALayer layer];
    halo.frame = bounds;
    halo.cornerRadius = kLSOpenerSize / 2;
    halo.opacity = 0;
    [container.layer addSublayer:halo];
    self.halo = halo;

    UIVisualEffectView *glass = LSGlassView(kLSOpenerSize / 2, YES);
    glass.translatesAutoresizingMaskIntoConstraints = YES;
    glass.frame = bounds;
    glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [container addSubview:glass];
    self.glass = glass;
    self.glassEffect = glass.effect;

    // Shown instead of the glass while idle (a faint ghost) and under Reduce Transparency.
    UIView *backing = [[UIView alloc] initWithFrame:bounds];
    backing.userInteractionEnabled = NO;
    backing.alpha = 0;
    [glass.contentView addSubview:backing];
    self.backing = backing;

    UIView *content = [[UIView alloc] initWithFrame:bounds];
    content.userInteractionEnabled = NO;
    [glass.contentView addSubview:content];
    self.content = content;
    UIView *face = [[UIView alloc] initWithFrame:bounds];
    face.userInteractionEnabled = NO;
    [content addSubview:face];
    self.face = face;

    UIView *disc = [[UIView alloc] initWithFrame:CGRectInset(bounds, kLSOpenerDiscInset, kLSOpenerDiscInset)];
    disc.layer.cornerRadius = disc.bounds.size.width / 2;
    disc.userInteractionEnabled = NO;
    disc.alpha = 0;
    [face addSubview:disc];
    self.disc = disc;
    CGFloat discRadius = disc.bounds.size.width / 2;
    UIBezierPath *ring = [UIBezierPath bezierPathWithArcCenter:CGPointMake(discRadius, discRadius) radius:discRadius - 4
                                                    startAngle:-M_PI_2 endAngle:3 * M_PI_2 clockwise:YES];
    CAShapeLayer *track = [CAShapeLayer layer], *progress = [CAShapeLayer layer];
    for (CAShapeLayer *layer in @[track, progress]) {
        layer.frame = disc.bounds;
        layer.path = ring.CGPath;
        layer.fillColor = nil;
        layer.lineWidth = 3;
        layer.lineCap = kCALineCapRound;
        layer.hidden = YES;
        [disc.layer addSublayer:layer];
    }
    progress.strokeColor = UIColor.whiteColor.CGColor;
    progress.strokeEnd = 0;
    self.trackLayer = track;
    self.progressLayer = progress;

    UIImageView *glyph = [[UIImageView alloc] initWithFrame:bounds];
    glyph.contentMode = UIViewContentModeCenter;
    glyph.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightSemibold];
    [face addSubview:glyph];
    self.glyph = glyph;
    UILabel *countdown = [[UILabel alloc] initWithFrame:CGRectInset(bounds, 11, 11)];
    countdown.font = [UIFont monospacedDigitSystemFontOfSize:19 weight:UIFontWeightBold];
    countdown.textColor = UIColor.whiteColor;
    countdown.textAlignment = NSTextAlignmentCenter;
    countdown.adjustsFontSizeToFitWidth = YES;
    countdown.minimumScaleFactor = 0.5;
    countdown.baselineAdjustment = UIBaselineAdjustmentAlignCenters;
    countdown.alpha = 0;
    [face addSubview:countdown];
    self.countdown = countdown;
    UIImageView *tab = [[UIImageView alloc] initWithFrame:bounds];
    tab.contentMode = UIViewContentModeCenter;
    tab.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightBold];
    tab.alpha = 0;
    [content addSubview:tab];
    self.tabGlyph = tab;
    // Route progress along the exposed rim while tucked; its path follows the side.
    UIView *tabProgress = [[UIView alloc] initWithFrame:bounds];
    tabProgress.userInteractionEnabled = NO;
    tabProgress.alpha = 0;
    CAShapeLayer *tabTrack = [CAShapeLayer layer], *tabFill = [CAShapeLayer layer];
    for (CAShapeLayer *layer in @[tabTrack, tabFill]) {
        layer.frame = bounds;
        layer.fillColor = nil;
        layer.lineWidth = 3;
        layer.lineCap = kCALineCapRound;
        [tabProgress.layer addSublayer:layer];
    }
    tabFill.strokeEnd = 0;
    [content addSubview:tabProgress];
    self.tabProgress = tabProgress;
    self.tabTrackLayer = tabTrack;
    self.tabProgressLayer = tabFill;

    LSOpenerButton *button = [LSOpenerButton buttonWithType:UIButtonTypeCustom];
    button.frame = bounds;
    button.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    button.owner = self;
    // Its menu grows out of the button and shrinks back into it: a disc, not its square frame.
    LSSetCornerRadius(button, kLSOpenerSize / 2);
    button.accessibilityLabel = @"LSpoof";
    button.accessibilityHint = @"Opens the LSpoof picker. You can hide this button in Settings.";
    button.largeContentTitle = @"LSpoof";
    button.showsLargeContentViewer = YES;
    button.scalesLargeContentImage = YES;
    [button addInteraction:[[UILargeContentViewerInteraction alloc] init]];
    button.menu = [self openerMenu];
    button.showsMenuAsPrimaryAction = NO;
    [button addTarget:self action:@selector(pressDown) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
    [button addTarget:self action:@selector(pressUp) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
    [button addTarget:self action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];
    [glass.contentView addSubview:button];
    self.button = button;
    // Recording the real route shows on the rim, over whatever the button shows. On the side facing
    // the screen's middle, it also stays in sight while the button is tucked away or faded.
    UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kLSOpenerRecordDot, kLSOpenerRecordDot)];
    dot.backgroundColor = UIColor.systemRedColor;
    dot.layer.cornerRadius = kLSOpenerRecordDot / 2;
    dot.layer.borderWidth = 2;
    dot.userInteractionEnabled = NO;
    dot.hidden = YES;
    [container addSubview:dot];
    self.recordDot = dot;

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panned:)];
    [container addGestureRecognizer:pan];
    // Only for the stretch of touch area beside a tucked tab; taps on the glass reach the button.
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tabTapped:)];
    tap.enabled = NO;
    tap.delegate = self;
    [container addGestureRecognizer:tap];
    self.tabTap = tap;

    [self updateForSessionAnimated:NO];
    [self applyAppearance];
    [self applyChromeValues];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(sessionChanged:) name:LSSessionDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(recorderChanged) name:LSRecorderDidChangeNotification object:nil];
    [self recorderChanged];
    for (NSNotificationName name in @[UIAccessibilityReduceTransparencyStatusDidChangeNotification, UIAccessibilityDarkerSystemColorsStatusDidChangeNotification,
                                      UIAccessibilityVoiceOverStatusDidChangeNotification, UIAccessibilityReduceMotionStatusDidChangeNotification,
                                      UIAccessibilityShouldDifferentiateWithoutColorDidChangeNotification]) {
        [center addObserver:self selector:@selector(accessibilityChanged:) name:name object:nil];
    }
}
- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_dimTimer invalidate];
    [_playerTimer invalidate];
}

// MARK: Session state

// Once a second while recording; only starting and stopping change anything here.
- (void)recorderChanged {
    BOOL recording = LSRecorder.shared.state == LSRecorderStateRecording;
    UIView *dot = self.recordDot;
    if (dot.hidden == !recording) return;
    dot.hidden = !recording;
    if (!recording || ![self isOnScreen] || !LSMapAnimationsEnabled()) return;
    dot.transform = CGAffineTransformMakeScale(0.2, 0.2);
    LSAnimateBouncy(^{ dot.transform = CGAffineTransformIdentity; }, nil);
}
- (void)sessionChanged:(NSNotification *)note {
    (void)note;
    LSSessionMode mode = LSSessionController.shared.snapshot.mode;
    if (!self.hasShownMode || mode != self.shownMode || LSSessionController.shared.snapshot.steered != self.shownByHand) { [self updateForSessionAnimated:YES]; return; }
    // A turn-off that changed nothing must not leave its spoken hint for a later one.
    self.offFromQuickAction = NO;
    if (self.player.isOpen && CACurrentMediaTime() - self.lastPlayerUpdate >= 0.25) [self refreshPlayer];
    double wait = LSOpenerWait();
    if (isfinite(wait) != self.shownWaiting) { [self updateForSessionAnimated:YES]; return; }
    if (mode != LSSessionModeMoving || ![self isOnScreen]) return;
    if (self.shownWaiting) { [self countDown:wait]; return; }
    // Route ticks arrive at up to 10 Hz: the arrow turns at most 4 times a second and the
    // ring moves once a second, gliding linearly in between.
    CFTimeInterval now = CACurrentMediaTime();
    if (now - self.lastHeadingUpdate >= 0.25) {
        self.lastHeadingUpdate = now;
        [self turnGlyphToHeading:[self shownHeading] animated:YES];
    }
    if (!self.shownByHand && now - self.lastRingUpdate >= 1) {
        self.lastRingUpdate = now;
        [self setRingProgress:LSOpenerRouteProgress() duration:1];
    }
}
// The number steps once a second and the ring glides along with it.
- (void)countDown:(double)wait {
    long seconds = MAX(1, (long)ceil(wait));
    if (seconds == self.shownCountdown) return;
    // The next wait began right after this one, or this one was made longer.
    if (wait > self.waitTotal) self.waitTotal = wait;
    self.shownCountdown = seconds;
    self.countdown.text = seconds < 60 ? [NSString stringWithFormat:@"%ld", seconds] : LSCountdownText(seconds);
    [self setRingProgress:self.waitTotal > 0 ? (seconds - 1) / self.waitTotal : 0 duration:1];
}
// The state's colour, on the disc and on the tucked tab.
- (LSSessionMode)colourMode { return self.shownWaiting ? LSSessionModePaused : self.shownMode; }
- (CLLocationDirection)shownHeading {
    LSSessionSnapshot *snapshot = LSSessionController.shared.snapshot;
    return snapshot.steered ? snapshot.location.course : LSRouteSimulator.shared.currentHeading;
}
- (BOOL)isOnScreen {
    UIWindow *window = self.view.window;
    return window && !window.hidden && !self.leaving;
}
- (void)updateForSessionAnimated:(BOOL)animated {
    LSSessionMode previous = self.shownMode, mode = LSSessionController.shared.snapshot.mode;
    BOOL changed = self.hasShownMode && previous != mode;
    // By hand it starts and stops all the time: no ring, no bounce, nothing said.
    BOOL wasByHand = self.shownByHand, byHand = LSSessionController.shared.snapshot.steered;
    changed = changed || (self.hasShownMode && wasByHand && !byHand && mode == LSSessionModeMoving);
    self.shownByHand = byHand;
    self.shownMode = mode;
    self.hasShownMode = YES;
    double wait = LSOpenerWait();
    BOOL waits = isfinite(wait);
    self.shownWaiting = waits;
    animated = animated && [self isOnScreen];
    BOOL off = mode == LSSessionModeOff, route = !byHand && (mode == LSSessionModeMoving || mode == LSSessionModePaused);
    BOOL arrived = changed && !wasByHand && previous == LSSessionModeMoving && mode == LSSessionModeStatic && LSOpenerRouteComplete();
    // Set before the tab is restyled below, so its progress stays up through the peek.
    if (arrived && animated && self.tucked) self.arrivalPeek = YES;
    UIImage *image = [UIImage systemImageNamed:LSOpenerSymbol(mode)];
    UIColor *disc = LSOpenerDiscColor([self colourMode]);
    void (^colours)(void) = ^{
        self.glyph.alpha = waits ? 0 : 1;
        self.countdown.alpha = waits ? 1 : 0;
        self.disc.backgroundColor = disc;
        self.disc.alpha = off ? 0 : 1;
        self.glyph.tintColor = off ? LSSessionColor(LSSessionModeStatic) : UIColor.whiteColor;
    };
    if (mode != LSSessionModeMoving) [self resetGlyphRotation];
    if (animated) {
        [UIView transitionWithView:self.glyph duration:0.25 options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                        animations:^{ self.glyph.image = image; } completion:nil];
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:colours completion:nil];
    } else {
        self.glyph.image = image;
        colours();
    }
    self.glyph.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:off ? 22 : 20 weight:UIImageSymbolWeightSemibold];
    self.button.largeContentImage = image;

    // Progress ring: solid while playing, dotted while paused, completed on arrival.
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.progressLayer.lineDashPattern = mode == LSSessionModePaused ? @[@0, @6] : nil;
    self.tabProgressLayer.lineDashPattern = self.progressLayer.lineDashPattern;
    [CATransaction commit];
    self.button.accessibilityTraits = mode == LSSessionModeMoving ? UIAccessibilityTraitButton | UIAccessibilityTraitUpdatesFrequently : UIAccessibilityTraitButton;
    if (route) {
        [self setRingHidden:NO];
        if (waits) {
            self.waitTotal = MAX(1, wait);
            self.shownCountdown = -1;
            [self setRingProgress:1 duration:0];
            [self countDown:wait];
        } else {
            [self setRingProgress:LSOpenerRouteProgress() duration:animated ? 0.3 : 0];
        }
        self.lastRingUpdate = CACurrentMediaTime();
        if (mode == LSSessionModeMoving) [self turnGlyphToHeading:LSRouteSimulator.shared.currentHeading animated:NO];
    } else if (arrived && animated && !self.progressLayer.hidden) {
        [self setRingProgress:1 duration:0.3];
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            LSOpenerViewController *strongSelf = weakSelf;
            LSSessionMode now = strongSelf.shownMode;
            if (strongSelf && now != LSSessionModeMoving && now != LSSessionModePaused) [strongSelf setRingHidden:YES];
        });
    } else {
        [self setRingHidden:YES];
        if (byHand) [self turnGlyphToHeading:[self shownHeading] animated:NO];
    }
    [self updateTab];
    [self applyAppearance];
    [self updateHalo];
    [self playerFollowsRoute:route arrived:arrived];
    BOOL offerLast = self.offFromQuickAction && off && PersistenceManager.shared.hasStoredCoordinate;
    if (changed) self.offFromQuickAction = NO;
    if (changed && animated && ((byHand && previous == LSSessionModeStatic) || (wasByHand && mode == LSSessionModeStatic))) [self wake];
    else if (changed && animated) {
        [self wake];
        [self pop];
        if (arrived) LSHapticSuccess();
        if (self.arrivalPeek) [self peekForArrival];
        NSString *message = arrived ? @"Arrived. Holding location" : LSOpenerAnnouncement(mode);
        if (offerLast) message = @"Spoofing is off. Apply last location is in quick actions";
        LSOpenerAnnounce(message);
    }
}
// Arrival while tucked: the tab fills green and nudges out of the edge and back.
- (void)peekForArrival {
    __weak typeof(self) weakSelf = self;
    CGRect dock = [self dockRect];
    if (LSMapAnimationsEnabled() && !self.dragging && !self.snapAnimator && [self usableDock:dock]) {
        CGPoint home = CGPointMake([self xOnRight:self.right tucked:self.tucked dock:dock], self.container.center.y);
        CGFloat out = self.right ? -8 : 8;
        [UIView animateWithDuration:0.16 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction animations:^{
            weakSelf.container.center = CGPointMake(home.x + out, home.y);
        } completion:^(__unused BOOL finished) {
            LSOpenerViewController *strongSelf = weakSelf;
            // A drag or snap that began meanwhile owns the position now.
            if (!strongSelf || strongSelf.dragging || strongSelf.snapAnimator) return;
            CGRect now = [strongSelf dockRect];
            if (![strongSelf usableDock:now]) return;
            CGPoint rest = CGPointMake([strongSelf xOnRight:strongSelf.right tucked:strongSelf.tucked dock:now], strongSelf.container.center.y);
            LSAnimateBouncy(^{ weakSelf.container.center = rest; }, nil);
        }];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LSOpenerViewController *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.arrivalPeek) return;
        strongSelf.arrivalPeek = NO;
        [UIView animateWithDuration:0.3 animations:^{ [strongSelf applyTabValues]; } completion:^(__unused BOOL finished) {
            if (strongSelf.arrivalPeek) return;
            LSSessionMode now = strongSelf.shownMode;
            if (now != LSSessionModeMoving && now != LSSessionModePaused) [strongSelf setRingHidden:YES];
            [strongSelf updateTab];
        }];
    });
}
- (void)setRingHidden:(BOOL)hidden {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.trackLayer.hidden = hidden;
    self.progressLayer.hidden = hidden;
    if (hidden) self.progressLayer.strokeEnd = 0;
    if (hidden && !self.arrivalPeek) self.tabProgressLayer.strokeEnd = 0;
    [CATransaction commit];
}
- (void)setRingProgress:(double)progress duration:(NSTimeInterval)duration {
    [CATransaction begin];
    [CATransaction setDisableActions:duration <= 0 || !LSMapAnimationsEnabled()];
    [CATransaction setAnimationDuration:duration];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear]];
    CGFloat value = MAX(0, MIN(1, progress));
    self.progressLayer.strokeEnd = value;
    self.tabProgressLayer.strokeEnd = value;
    [CATransaction commit];
}
// Turns the arrow by the short way round; the layer's angle keeps accumulating so a
// heading crossing north or south never spins the glyph a full turn.
- (void)turnGlyphToHeading:(CLLocationDirection)heading animated:(BOOL)animated {
    if (!isfinite(heading) || heading < 0) return;
    CGFloat from = self.glyphAngle;
    CGFloat delta = remainder(heading * M_PI / 180.0 - from, 2 * M_PI);
    if (fabs(delta) < 0.01) return;
    CGFloat to = from + delta;
    self.glyphAngle = to;
    CALayer *layer = self.glyph.layer;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.transform = CATransform3DMakeRotation(to, 0, 0, 1);
    [CATransaction commit];
    if (!animated || !LSMapAnimationsEnabled()) return;
    CABasicAnimation *turn = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    turn.fromValue = @(from);
    turn.toValue = @(to);
    turn.duration = 0.25;
    [layer addAnimation:turn forKey:@"heading"];
}
- (void)resetGlyphRotation {
    [self.glyph.layer removeAnimationForKey:@"heading"];
    self.glyph.layer.transform = CATransform3DIdentity;
    self.glyphAngle = 0;
}
// A small bounce of the glyph, only for a real change of state.
- (void)pop {
    if (!LSMapAnimationsEnabled() || self.dragging || self.snapAnimator) return;
    self.content.transform = CGAffineTransformMakeScale(0.88, 0.88);
    LSAnimateBouncy(^{ self.content.transform = CGAffineTransformIdentity; }, nil);
}
- (void)updateHalo {
    CALayer *halo = self.halo;
    BOOL wanted = self.shownMode == LSSessionModeMoving && !self.shownWaiting && ![self ghosted] && !self.tucked && !self.player.isShowing && LSMapAnimationsEnabled() && [self isOnScreen];
    if (!wanted) {
        [halo removeAnimationForKey:@"breathe"];
        return;
    }
    if ([halo animationForKey:@"breathe"]) return;
    CABasicAnimation *grow = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    grow.fromValue = @1.0;
    grow.toValue = @1.32;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @0.35;
    fade.toValue = @0.0;
    CAAnimationGroup *breathe = [CAAnimationGroup animation];
    breathe.animations = @[grow, fade];
    breathe.duration = 2.6;
    breathe.repeatCount = HUGE_VALF;
    breathe.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [halo addAnimation:breathe forKey:@"breathe"];
}
- (void)updateTab {
    LSSessionMode mode = self.shownMode;
    // A chevron says "pull me out"; with Differentiate Without Color it shows the state glyph instead.
    NSString *name = LSDifferentiateWithoutColor() ? (self.shownWaiting ? @"hourglass" : LSOpenerSymbol(mode)) : (self.right ? @"chevron.compact.left" : @"chevron.compact.right");
    self.tabGlyph.image = [UIImage systemImageNamed:name] ?: [UIImage systemImageNamed:self.right ? @"chevron.left" : @"chevron.right"];
    // Top to bottom along whichever half of the rim stays on screen.
    CGFloat c = kLSOpenerSize / 2, spread = 80 * M_PI / 180;
    UIBezierPath *arc = self.right
        ? [UIBezierPath bezierPathWithArcCenter:CGPointMake(c, c) radius:c - 4 startAngle:M_PI + M_PI_2 - (M_PI_2 - spread) endAngle:M_PI_2 + (M_PI_2 - spread) clockwise:NO]
        : [UIBezierPath bezierPathWithArcCenter:CGPointMake(c, c) radius:c - 4 startAngle:-spread endAngle:spread clockwise:YES];
    UITraitCollection *traits = self.traitCollection;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.tabTrackLayer.path = arc.CGPath;
    self.tabProgressLayer.path = arc.CGPath;
    BOOL contrast = LSIncreaseContrast();
    self.tabTrackLayer.strokeColor = [(contrast ? UIColor.labelColor : [UIColor.labelColor colorWithAlphaComponent:0.15]) resolvedColorWithTraitCollection:traits].CGColor;
    self.tabTrackLayer.lineWidth = contrast ? 1.5 : 3;
    UIColor *fill = self.arrivalPeek ? LSSuccessColor() : LSSessionColor([self colourMode]);
    self.tabProgressLayer.strokeColor = [fill resolvedColorWithTraitCollection:traits].CGColor;
    [CATransaction commit];
    CGFloat rim = c * M_SQRT1_2;
    self.recordDot.center = CGPointMake(self.right ? c - rim : c + rim, c - rim);
}

// MARK: Chrome (glass, ghost, lift, tuck)

- (BOOL)ghosted { return self.dimmed && !self.lifted && !self.pressed && !self.menuOpen; }
- (BOOL)canDim {
    return !UIAccessibilityIsVoiceOverRunning() && !self.dragging && !self.pressed && !self.menuOpen && !self.snapAnimator && !self.hint && !self.leaving && !self.player.isShowing;
}
// Colours that are not animatable or need resolving for the current traits.
- (void)applyAppearance {
    BOOL contrast = LSIncreaseContrast(), off = self.shownMode == LSSessionModeOff;
    UIColor *base = UIColor.systemBackgroundColor;
    self.backing.backgroundColor = LSReduceTransparency() ? base : [base colorWithAlphaComponent:contrast ? 0.85 : 0.6];
    UIColor *border = contrast ? [UIColor.labelColor colorWithAlphaComponent:off ? 0.75 : 0.45] : UIColor.separatorColor;
    self.glass.layer.borderColor = [border resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.trackLayer.strokeColor = [UIColor colorWithWhite:1 alpha:contrast ? 0.5 : 0.3].CGColor;
    self.recordDot.layer.borderColor = [base resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    self.halo.backgroundColor = [LSOpenerDiscColor(LSSessionModeMoving) resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    [CATransaction commit];
    [self applyChromeValues];
}
// Every flag-driven value; callers choose the animation around it.
- (void)applyChromeValues {
    BOOL ghost = [self ghosted], contrast = LSIncreaseContrast(), motion = LSMapAnimationsEnabled();
    // Visual effect views must not sit under a translucent ancestor, so idling swaps the
    // glass for a faint backing instead of fading the whole opener.
    // Behind an open player there is one glass, the bar's, with the button as its end.
    BOOL bar = self.player.isShowing, glassOn = !ghost && !self.leaving && !bar;
    UIVisualEffect *shown = self.glass.effect;
    // Keep the material actually in use; the fallback thickens with Increase Contrast.
    if (shown && glassOn) self.glassEffect = shown;
    if (glassOn != (shown != nil)) self.glass.effect = glassOn ? self.glassEffect : nil;
    self.backing.alpha = !self.leaving && (ghost || LSReduceTransparency()) ? 1 : 0;
    CGFloat alpha = ghost ? (contrast ? 0.85 : 0.6) : 1;
    // Under Reduce Motion a held opener dips instead of growing.
    if (self.lifted && !motion) alpha = 0.7;
    self.content.alpha = self.leaving ? 0 : alpha;
    self.recordDot.alpha = self.leaving ? 0 : 1;
    CGFloat scale = 1;
    // Leaving, it swells a touch as it fades, as if lifting into the rising sheet.
    if (self.leaving) scale = motion ? 1.08 : 1;
    else if (self.lifted) scale = motion ? 1.1 : 1;
    else if (self.pressed) scale = LSLiquidGlassAvailable() ? 1 : 0.92; // Liquid Glass answers presses itself.
    else if (ghost) scale = 0.88;
    self.container.transform = CGAffineTransformMakeScale(scale, scale);
    BOOL off = self.shownMode == LSSessionModeOff;
    self.glass.layer.borderWidth = bar ? 0 : contrast ? (off ? 2 : 1) : (ghost || !LSLiquidGlassAvailable() ? 0.5 : 0);

    self.face.alpha = self.tucked ? 0 : 1;
    [self applyTabValues];
    CGFloat reach = 44 - kLSOpenerTabWidth;
    self.container.hitInsets = !self.tucked ? UIEdgeInsetsZero
        : (self.right ? UIEdgeInsetsMake(-8, -reach, -8, 0) : UIEdgeInsetsMake(-8, 0, -8, -reach));
    self.tabTap.enabled = self.tucked;
}
- (void)applyTabValues {
    // Held over the tuck zone, the tab's chevron shows through the face: letting go tucks it.
    BOOL preview = !self.tucked && self.dragging && self.dragInTuckZone;
    self.tabGlyph.alpha = self.tucked ? 1 : (preview ? 0.5 : 0);
    LSSessionMode mode = self.shownMode;
    // Over the coloured disc the preview is white; on its own the tab carries the state colour.
    self.tabGlyph.tintColor = preview && mode != LSSessionModeOff ? UIColor.whiteColor
        : (mode == LSSessionModeOff ? UIColor.secondaryLabelColor : LSSessionColor([self colourMode]));
    BOOL route = !self.shownByHand && (mode == LSSessionModeMoving || mode == LSSessionModePaused);
    self.tabProgress.alpha = self.tucked && (route || self.arrivalPeek) ? 1 : 0;
    CGFloat offset = (kLSOpenerSize - kLSOpenerTabWidth) / 2;
    self.tabGlyph.center = CGPointMake(kLSOpenerSize / 2 + (self.right ? -offset : offset), kLSOpenerSize / 2);
}
- (void)updateShadowAnimated:(BOOL)animated {
    // Liquid Glass draws its own depth; the blur fallback needs a soft shadow over the map.
    float opacity = LSLiquidGlassAvailable() || [self ghosted] || self.leaving || self.player.isShowing ? 0 : (self.lifted ? 0.3f : 0.2f);
    CALayer *layer = self.container.layer;
    if (animated && fabsf(layer.shadowOpacity - opacity) > 0.001f) {
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"shadowOpacity"];
        fade.fromValue = @((layer.presentationLayer ?: layer).shadowOpacity);
        fade.toValue = @(opacity);
        fade.duration = 0.3;
        [layer addAnimation:fade forKey:@"shadow"];
    }
    layer.shadowOpacity = opacity;
    layer.shadowRadius = self.lifted ? 16 : 10;
    layer.shadowOffset = CGSizeMake(0, self.lifted ? 9 : 4);
}
- (void)animateChrome {
    [self updateShadowAnimated:YES];
    LSAnimate(^{ [self applyChromeValues]; }, nil);
    [self updateHalo];
}
- (void)wake {
    [self.dimTimer invalidate];
    self.dimTimer = nil;
    if (self.dimmed) {
        self.dimmed = NO;
        [self animateChrome];
    }
    [self scheduleDim];
}
- (void)scheduleDim {
    [self.dimTimer invalidate];
    self.dimTimer = nil;
    if (![self canDim]) return;
    __weak typeof(self) weakSelf = self;
    self.dimTimer = [NSTimer scheduledTimerWithTimeInterval:kLSOpenerIdleDelay repeats:NO block:^(__unused NSTimer *timer) {
        [weakSelf dimIfIdle];
    }];
}
- (void)dimIfIdle {
    self.dimTimer = nil;
    if (self.dimmed || ![self canDim] || ![self isOnScreen]) return;
    self.dimmed = YES;
    [self updateShadowAnimated:YES];
    [self updateHalo];
    [UIView animateWithDuration:LSMapAnimationsEnabled() ? 0.9 : 0.3 delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionCurveEaseInOut
                     animations:^{ [self applyChromeValues]; } completion:nil];
}
- (void)accessibilityChanged:(NSNotification *)note {
    (void)note;
    [self applyAppearance];
    [self updateTab];
    [self wake];
    [self updateHalo];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self applyAppearance];
    [self updateTab];
}

// MARK: Showing and hiding

- (void)openerDidAppear {
    self.visibilityGeneration++;
    self.leaving = NO;
    [self.player reset];
    self.view.userInteractionEnabled = YES;
    self.dimmed = self.pressed = self.lifted = self.menuOpen = NO;
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
    [self updateForSessionAnimated:NO];
    [self applyAppearance];
    // Materialises from the spot it sits on: glass and glyph grow in together.
    self.glass.effect = nil;
    self.content.alpha = 0;
    if (LSMapAnimationsEnabled()) self.container.transform = CGAffineTransformMakeScale(0.5, 0.5);
    self.container.layer.shadowOpacity = 0;
    [self updateShadowAnimated:YES];
    LSAnimateBouncy(^{ [self applyChromeValues]; }, nil);
    [self updateHalo];
    [self scheduleDim];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LSOpenerViewController *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.tucked) return;
        [strongSelf showHintOnce:kLSOpenerHintKey title:@"Tap to open LSpoof" message:@"Touch and hold for quick controls. Drag to move it."];
    });
}
- (void)openerWillHide {
    self.visibilityGeneration++;
    self.leaving = NO;
    [self dismissHint];
    [self.dimTimer invalidate];
    self.dimTimer = nil;
    [self.playerTimer invalidate];
    self.playerTimer = nil;
    [self.halo removeAnimationForKey:@"breathe"];
}
// Fades out just before the picker sheet rises, then the window hides.
- (void)leaveWithCompletion:(dispatch_block_t)completion {
    [self openerWillHide];
    self.leaving = YES;
    self.view.userInteractionEnabled = NO;
    NSUInteger generation = self.visibilityGeneration;
    [self updateShadowAnimated:YES];
    [UIView animateWithDuration:0.18 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut animations:^{
        [self.player vanish];
        [self applyChromeValues];
    } completion:^(__unused BOOL finished) {
        if (self.visibilityGeneration == generation && self.leaving && completion) completion();
    }];
}

// MARK: Touch

- (void)pressDown {
    [self dismissHint];
    self.pressed = YES;
    [self.dimTimer invalidate];
    self.dimTimer = nil;
    self.dimmed = NO;
    [self animateChrome];
}
- (void)pressUp {
    if (!self.pressed) return;
    self.pressed = NO;
    [self animateChrome];
    [self scheduleDim];
}
- (void)tapped { [self activateFromAccessibility:NO]; }
- (void)activateFromAccessibility:(BOOL)accessibility {
    [self dismissHint];
    // A tap on the tucked tab brings the opener back; VoiceOver goes straight to the picker.
    if (self.tucked && !accessibility) { [self setTuckedAway:NO]; return; }
    LSHapticImpact(UIImpactFeedbackStyleLight);
    // While a route plays the first tap opens the player, and the next one all of LSpoof. VoiceOver has
    // the same controls as actions of the button.
    if (!accessibility && !self.player.isOpen && [self openPlayer]) return;
    if (self.openPicker) self.openPicker();
}
- (void)tabTapped:(UITapGestureRecognizer *)tap {
    if (tap.state == UIGestureRecognizerStateEnded && self.tucked) [self setTuckedAway:NO];
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    // The button handles its own taps; one tap must never both bring it back and open the picker.
    return recognizer != self.tabTap || ![touch.view isDescendantOfView:self.button];
}
- (void)menuWillShow {
    self.menuOpen = YES;
    [self closePlayer];
    [self nameSpot];
    [self dismissHint];
    [self.dimTimer invalidate];
    self.dimTimer = nil;
    self.dimmed = NO;
    [self animateChrome];
}
// The menu tells the spot's street; asked for only here, as the menu opens.
- (void)nameSpot {
    CLLocationCoordinate2D spot = LSOpenerSpot();
    LSSessionMode mode = LSSessionController.shared.snapshot.mode;
    BOOL shown = mode == LSSessionModeStatic || (mode == LSSessionModeOff && PersistenceManager.shared.hasStoredCoordinate);
    if (!shown || !CLLocationCoordinate2DIsValid(spot) || LSKnownPlaceName(spot)) return;
    __weak typeof(self) weakSelf = self;
    [LSPlaceNames.shared lookUp:spot completion:^(BOOL found) { if (found) [weakSelf refreshVisibleMenu]; }];
}
- (void)menuDidEnd {
    self.menuOpen = NO;
    [self animateChrome];
    [self scheduleDim];
}

// MARK: Player

- (void)buildPlayer {
    LSMiniPlayer *player = [[LSMiniPlayer alloc] init];
    __weak typeof(self) weakSelf = self;
    player.tapped = ^{
        LSHapticImpact(UIImpactFeedbackStyleLight);
        if (weakSelf.openPicker) weakSelf.openPicker();
    };
    player.toggled = ^{
        [weakSelf togglePause];
        [weakSelf waitToClosePlayer];
    };
    player.stepped = ^(NSInteger direction) {
        LSOpenerViewController *strongSelf = weakSelf;
        BOOL changed = [strongSelf nudge:direction];
        LSRouteSimulator *engine = LSRouteSimulator.shared;
        BOOL plain = !engine.currentLegFollowsRoad && !(engine.options.recordedPace && engine.route.hasTiming);
        NSString *speed = plain ? [@"Set to " stringByAppendingString:LSOpenerSpeedText()] : LSOpenerSpeedText();
        [strongSelf.player say:changed ? speed : (direction > 0 ? @"Fastest speed" : @"Slowest speed")];
        [strongSelf waitToClosePlayer];
    };
    player.closed = ^{
        // The button gets its own glass back in the same moment, in the same place.
        [UIView performWithoutAnimation:^{ [weakSelf applyChromeValues]; }];
        [weakSelf updateShadowAnimated:YES];
        [weakSelf updateHalo];
        [weakSelf scheduleDim];
    };
    // Swiped away.
    [player addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(playerSwiped:)]];
    [self.view insertSubview:player belowSubview:self.container];
    self.player = player;
}
// NO without a route to control, or without the room for it.
- (BOOL)openPlayer {
    LSSessionMode mode = [self menuMode];
    CGRect safe = [self safeRect];
    CGFloat width = MIN(kLSOpenerPlayerWidth, safe.size.width - 2 * kLSOpenerMargin);
    if ((mode != LSSessionModeMoving && mode != LSSessionModePaused) || self.tucked || width < 280) return NO;
    [self stopSnap];
    [self.view layoutIfNeeded];
    [self.dimTimer invalidate];
    self.dimTimer = nil;
    self.dimmed = NO;
    CGPoint center = self.container.center;
    CGRect button = CGRectMake(center.x - kLSOpenerSize / 2, center.y - kLSOpenerSize / 2, kLSOpenerSize, kLSOpenerSize);
    CGRect frame = CGRectMake(self.right ? CGRectGetMaxX(button) - width : CGRectGetMinX(button), CGRectGetMinY(button), width, kLSOpenerSize);
    [self.player openInFrame:frame button:button right:self.right];
    self.lastPlayerUpdate = CACurrentMediaTime();
    [UIView performWithoutAnimation:^{ [self applyChromeValues]; }];
    [self updateShadowAnimated:NO];
    [self updateHalo];
    [self waitToClosePlayer];
    return YES;
}
- (void)refreshPlayer {
    self.lastPlayerUpdate = CACurrentMediaTime();
    [self.player refresh];
}
// It covers a strip of the app, so it does not stay for longer than it is used.
- (void)waitToClosePlayer { [self closePlayerAfter:kLSOpenerPlayerDelay]; }
- (void)closePlayerAfter:(NSTimeInterval)delay {
    [self.playerTimer invalidate];
    self.playerTimer = nil;
    if (!self.player.isOpen || UIAccessibilityIsVoiceOverRunning() || UIAccessibilityIsSwitchControlRunning()) return;
    __weak typeof(self) weakSelf = self;
    self.playerTimer = [NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(__unused NSTimer *timer) { [weakSelf closePlayer]; }];
}
- (void)closePlayer {
    [self.playerTimer invalidate];
    self.playerTimer = nil;
    [self.player close];
}
// Without the way back into the button, which is about to move.
- (void)dropPlayer {
    if (!self.player.isShowing) return;
    [self.playerTimer invalidate];
    self.playerTimer = nil;
    LSMiniPlayer *player = self.player;
    [UIView animateWithDuration:0.15 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ [player vanish]; }
                     completion:^(__unused BOOL finished) { if (!player.isShowing) [player reset]; }];
    [UIView performWithoutAnimation:^{ [self applyChromeValues]; }];
    [self updateShadowAnimated:YES];
    [self updateHalo];
    [self scheduleDim];
}
- (void)playerSwiped:(UIPanGestureRecognizer *)pan { if (pan.state == UIGestureRecognizerStateBegan) [self closePlayer]; }
- (void)touchedElsewhere { if (self.player.isOpen) [self closePlayer]; }
- (void)playerFollowsRoute:(BOOL)route arrived:(BOOL)arrived {
    if (!self.player.isOpen) return;
    if (route) { [self refreshPlayer]; return; }
    if (!arrived) { [self closePlayer]; return; }
    [self.player showArrival];
    [self closePlayerAfter:2];
}

// MARK: Position

- (CGRect)safeRect { return UIEdgeInsetsInsetRect(self.view.bounds, self.view.safeAreaInsets); }
- (CGRect)dockRect {
    CGFloat inset = kLSOpenerMargin + kLSOpenerSize / 2;
    return CGRectInset([self safeRect], inset, inset);
}
- (BOOL)usableDock:(CGRect)dock { return !CGRectIsNull(dock) && !CGRectIsEmpty(dock); }
- (CGFloat)xOnRight:(BOOL)right tucked:(BOOL)tucked dock:(CGRect)dock {
    if (!tucked) return right ? CGRectGetMaxX(dock) : CGRectGetMinX(dock);
    // Measured from the safe area so a tab is never lost behind the sensor housing.
    CGRect safe = [self safeRect];
    return right ? CGRectGetMaxX(safe) - kLSOpenerTabWidth + kLSOpenerSize / 2 : CGRectGetMinX(safe) + kLSOpenerTabWidth - kLSOpenerSize / 2;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.dragging || self.snapAnimator) return;
    CGRect dock = [self dockRect];
    if (![self usableDock:dock]) return;
    NSUserDefaults *defaults = LSOpenerDefaults();
    id storedSide = [defaults objectForKey:kLSOpenerSideKey], storedY = [defaults objectForKey:kLSOpenerYKey];
    BOOL right = [storedSide isKindOfClass:NSNumber.class] ? [storedSide boolValue] : YES;
    BOOL tucked = [defaults boolForKey:kLSOpenerTuckedKey];
    double fraction = [storedY isKindOfClass:NSNumber.class] ? [storedY doubleValue] : 0.62;
    if (!isfinite(fraction)) fraction = 0.62;
    fraction = MAX(0.0, MIN(1.0, fraction));
    if (right != self.right || tucked != self.tucked) {
        self.right = right;
        self.tucked = tucked;
        [self updateTab];
        [self applyChromeValues];
        [self updateHalo];
    }
    self.container.center = CGPointMake([self xOnRight:right tucked:tucked dock:dock], CGRectGetMinY(dock) + dock.size.height * fraction);
    [self layoutHint];
}
- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    [self dismissHint];
    [self dropPlayer];
    [self stopSnap];
}
- (void)stopSnap {
    UIViewPropertyAnimator *animator = self.snapAnimator;
    if (!animator) return;
    self.snapAnimator = nil;
    self.snapGeneration++;
    if (animator.state == UIViewAnimatingStateActive) [animator stopAnimation:YES];
    [self applyChromeValues];
    [self.view setNeedsLayout];
}
- (void)panned:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan) [self dropPlayer];
    CGRect dock = [self dockRect];
    BOOL usable = [self usableDock:dock];
    switch (pan.state) {
        case UIGestureRecognizerStateBegan: {
            [self dismissHint];
            // Catching it mid-flight continues from where it is on screen, including from a
            // block animation such as the arrival peek, which stopSnap does not cover.
            [self stopSnap];
            CALayer *layer = self.container.layer, *shown = layer.presentationLayer;
            CGPoint position = shown ? shown.position : layer.position;
            // Marked first, so a peek completion delivered by the removal sees the drag.
            self.dragging = YES;
            [layer removeAllAnimations];
            self.container.center = position;
            self.dragOrigin = self.container.center;
            [self.dimTimer invalidate];
            self.dimTimer = nil;
            self.dimmed = NO;
            self.lifted = YES;
            self.dragProjectedRight = self.right;
            self.dragInTuckZone = self.tucked;
            self.dragZoneRight = self.right;
            // The face shows while held, even when it was tucked.
            self.tucked = NO;
            LSHapticPrepare();
            LSHapticImpact(UIImpactFeedbackStyleLight);
            [self animateChrome];
            break;
        }
        case UIGestureRecognizerStateChanged: {
            if (!usable) break;
            CGPoint translation = [pan translationInView:self.view];
            CGFloat minX = [self xOnRight:NO tucked:YES dock:dock], maxX = [self xOnRight:YES tucked:YES dock:dock];
            self.container.center = CGPointMake(LSRubberBand(self.dragOrigin.x + translation.x, minX, maxX, kLSOpenerSize),
                                                LSRubberBand(self.dragOrigin.y + translation.y, CGRectGetMinY(dock), CGRectGetMaxY(dock), 2 * kLSOpenerSize));
            [self dragFeedbackInDock:dock velocity:[pan velocityInView:self.view]];
            break;
        }
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed: {
            self.dragging = NO;
            if (!usable) {
                self.lifted = NO;
                [self animateChrome];
                [self.view setNeedsLayout];
                break;
            }
            CGPoint velocity = [pan velocityInView:self.view];
            CGPoint center = self.container.center;
            CGFloat leftDock = CGRectGetMinX(dock), rightDock = CGRectGetMaxX(dock);
            BOOL right, tuck = YES;
            // Let go in the tuck zone (as previewed), or flicked hard at the edge it is next to,
            // it tucks away; a throw back out of the zone docks instead.
            BOOL zone = self.dragInTuckZone;
            self.dragInTuckZone = NO;
            if (zone && !self.dragZoneRight && velocity.x < 300) right = NO;
            else if (zone && self.dragZoneRight && velocity.x > -300) right = YES;
            else if (center.x < leftDock + kLSOpenerSize && velocity.x < -1200) right = NO;
            else if (center.x > rightDock - kLSOpenerSize && velocity.x > 1200) right = YES;
            else {
                tuck = NO;
                right = center.x + LSProjectedDistance(velocity.x) > CGRectGetMidX(dock);
            }
            [self settleOnRight:right tucked:tuck y:center.y + LSProjectedDistance(velocity.y) velocity:velocity];
            break;
        }
        default:
            break;
    }
}
// Felt while dragging: a soft bump on entering or leaving the tuck zone at either edge, and
// a tick each time the side it would land on flips (with a little hysteresis at the middle).
- (void)dragFeedbackInDock:(CGRect)dock velocity:(CGPoint)velocity {
    CGFloat x = self.container.center.x, mid = CGRectGetMidX(dock);
    CGFloat leftZone = (CGRectGetMinX(dock) + [self xOnRight:NO tucked:YES dock:dock]) / 2;
    CGFloat rightZone = (CGRectGetMaxX(dock) + [self xOnRight:YES tucked:YES dock:dock]) / 2;
    // Easier to stay in the zone than to enter it, so hovering at its edge does not buzz.
    CGFloat band = self.dragInTuckZone ? 6 : -6;
    BOOL zone = x < leftZone + band || x > rightZone - band;
    if (zone != self.dragInTuckZone) {
        self.dragInTuckZone = zone;
        if (zone) {
            self.dragZoneRight = x > mid;
            // The preview chevron sits where the tab would be.
            if (self.right != self.dragZoneRight) { self.right = self.dragZoneRight; [self updateTab]; }
        }
        LSHapticImpact(UIImpactFeedbackStyleSoft);
        [UIView animateWithDuration:0.15 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{ [self applyTabValues]; } completion:nil];
    }
    if (zone) { self.dragProjectedRight = x > mid; return; }
    CGFloat projected = x + LSProjectedDistance(velocity.x);
    if (self.dragProjectedRight ? projected < mid - 12 : projected > mid + 12) {
        self.dragProjectedRight = !self.dragProjectedRight;
        LSHapticSelection();
    }
}
// Springs to a docked or tucked spot, carrying the throw's velocity, and remembers it.
- (void)settleOnRight:(BOOL)right tucked:(BOOL)tucked y:(CGFloat)y velocity:(CGPoint)velocity {
    CGRect dock = [self dockRect];
    if (![self usableDock:dock]) return;
    [self stopSnap];
    NSUserDefaults *defaults = LSOpenerDefaults();
    BOOL newlyTucked = tucked && ![defaults boolForKey:kLSOpenerTuckedKey];
    y = MAX(CGRectGetMinY(dock), MIN(CGRectGetMaxY(dock), isfinite(y) ? y : CGRectGetMidY(dock)));
    [defaults setBool:right forKey:kLSOpenerSideKey];
    [defaults setDouble:dock.size.height > 0 ? (y - CGRectGetMinY(dock)) / dock.size.height : 0.62 forKey:kLSOpenerYKey];
    [defaults setBool:tucked forKey:kLSOpenerTuckedKey];
    self.right = right;
    self.tucked = tucked;
    self.lifted = NO;
    [self updateTab];
    [self updateHalo];
    [self updateShadowAnimated:YES];

    CGPoint from = self.container.center, target = CGPointMake([self xOnRight:right tucked:tucked dock:dock], y);
    BOOL motion = LSMapAnimationsEnabled();
    UIViewPropertyAnimator *animator;
    if (motion) {
        CGVector relative = CGVectorMake(LSRelativeVelocity(velocity.x, target.x - from.x), LSRelativeVelocity(velocity.y, target.y - from.y));
        UISpringTimingParameters *spring = [[UISpringTimingParameters alloc] initWithDampingRatio:0.8 initialVelocity:relative];
        animator = [[UIViewPropertyAnimator alloc] initWithDuration:0.55 timingParameters:spring];
    } else {
        animator = [[UIViewPropertyAnimator alloc] initWithDuration:0.2 curve:UIViewAnimationCurveEaseOut animations:nil];
    }
    __weak typeof(self) weakSelf = self;
    __weak UIViewPropertyAnimator *weakAnimator = animator;
    [animator addAnimations:^{
        LSOpenerViewController *strongSelf = weakSelf;
        strongSelf.container.center = target;
        [strongSelf applyChromeValues];
    }];
    [animator addCompletion:^(__unused UIViewAnimatingPosition position) {
        LSOpenerViewController *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.snapAnimator != weakAnimator) return;
        strongSelf.snapAnimator = nil;
        [strongSelf.view setNeedsLayout];
        [strongSelf scheduleDim];
        if (newlyTucked && strongSelf.tucked) [strongSelf showHintOnce:kLSOpenerTuckHintKey title:@"Tucked away" message:@"Tap the tab to bring it back."];
    }];
    self.snapAnimator = animator;
    [animator startAnimation];
    // A light tap as it lands, unless it is picked up again first.
    NSUInteger generation = ++self.snapGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((motion ? 0.2 : 0.12) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakSelf.snapGeneration == generation) LSHapticImpact(tucked ? UIImpactFeedbackStyleSoft : UIImpactFeedbackStyleLight);
    });
}
- (void)setTuckedAway:(BOOL)tucked {
    [self settleOnRight:self.right tucked:tucked y:self.container.center.y velocity:CGPointZero];
    LSOpenerAnnounce(tucked ? @"Tucked into the edge" : @"Opener back in place");
}
- (void)moveToRight:(BOOL)right {
    [self settleOnRight:right tucked:NO y:self.container.center.y velocity:CGPointZero];
    LSOpenerAnnounce(right ? @"Moved to the right side" : @"Moved to the left side");
}
- (void)moveVertically:(NSInteger)direction {
    CGRect dock = [self dockRect];
    if (![self usableDock:dock]) return;
    CGFloat y = self.container.center.y + direction * MAX(44, dock.size.height / 5);
    [self settleOnRight:self.right tucked:self.tucked y:y velocity:CGPointZero];
    LSOpenerAnnounce(direction < 0 ? @"Moved up" : @"Moved down");
}

// MARK: First-use hint

- (void)showHintOnce:(NSString *)key title:(NSString *)title message:(NSString *)message {
    NSUserDefaults *defaults = LSOpenerDefaults();
    if (self.hint || [defaults boolForKey:key] || UIAccessibilityIsVoiceOverRunning() || ![self isOnScreen] || self.dragging || self.menuOpen || self.player.isShowing) return;
    [defaults setBool:YES forKey:key];
    UILabel *label = [[UILabel alloc] init];
    label.numberOfLines = 0;
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:title attributes:@{
        NSFontAttributeName: LSFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, 24), NSForegroundColorAttributeName: UIColor.labelColor}];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@"\n" stringByAppendingString:message] attributes:@{
        NSFontAttributeName: LSFont(UIFontTextStyleFootnote, UIFontWeightRegular, 22), NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    label.attributedText = text;
    // Liquid Glass is not masked: there the bubble is a plain rounded glass shape. The blur
    // material before it takes a mask, so it gets a body-and-tail shape pointing at the opener.
    UIVisualEffectView *hint;
    if (LSLiquidGlassAvailable()) {
        hint = LSGlassView(LSRadiusM, NO);
        hint.translatesAutoresizingMaskIntoConstraints = YES;
    } else {
        UIBlurEffectStyle style = LSIncreaseContrast() ? UIBlurEffectStyleSystemThickMaterial : UIBlurEffectStyleSystemMaterial;
        hint = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:style]];
        LSHintShapeView *mask = [[LSHintShapeView alloc] init];
        ((CAShapeLayer *)mask.layer).fillColor = UIColor.blackColor.CGColor;
        hint.maskView = mask;
    }
    hint.userInteractionEnabled = NO;
    // The same words are in the button's hint; VoiceOver users are not shown this at all.
    hint.accessibilityElementsHidden = YES;
    CAShapeLayer *outline = [CAShapeLayer layer];
    outline.fillColor = nil;
    [hint.contentView.layer addSublayer:outline];
    [hint.contentView addSubview:label];
    self.hintEffect = hint.effect;
    self.hint = hint;
    self.hintLabel = label;
    self.hintOutline = outline;
    [self.view insertSubview:hint belowSubview:self.container];
    UIView *ground = LSAddGlassGround(hint, 0.6);
    CGFloat dense = ground.alpha;
    self.hintGround = ground;
    [self layoutHint];
    if (!self.hint) return;
    hint.effect = nil;
    label.alpha = 0;
    CGFloat shift = self.right ? 12 : -12;
    ground.alpha = 0;
    if (LSMapAnimationsEnabled()) hint.transform = ground.transform = CGAffineTransformMakeTranslation(shift, 0);
    UIVisualEffect *effect = self.hintEffect;
    LSAnimate(^{
        hint.effect = effect;
        ground.alpha = dense;
        hint.transform = ground.transform = CGAffineTransformIdentity;
        label.alpha = 1;
    }, nil);
    [self.dimTimer invalidate];
    self.dimTimer = nil;
    __weak typeof(self) weakSelf = self;
    __weak UIVisualEffectView *weakHint = hint;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LSOpenerViewController *strongSelf = weakSelf;
        if (strongSelf && weakHint && strongSelf.hint == weakHint) [strongSelf dismissHint];
    });
}
// One outline for body and tail, so the mask and the stroke never disagree where they meet.
static UIBezierPath *LSHintBubblePath(CGRect body, CGFloat r, BOOL tailOnRight, CGFloat tailY, CGFloat tail) {
    CGFloat minX = CGRectGetMinX(body), maxX = CGRectGetMaxX(body), minY = CGRectGetMinY(body), maxY = CGRectGetMaxY(body);
    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(minX + r, minY)];
    [path addLineToPoint:CGPointMake(maxX - r, minY)];
    [path addArcWithCenter:CGPointMake(maxX - r, minY + r) radius:r startAngle:-M_PI_2 endAngle:0 clockwise:YES];
    if (tailOnRight) {
        [path addLineToPoint:CGPointMake(maxX, tailY - 6)];
        [path addLineToPoint:CGPointMake(maxX + tail - 1, tailY - 1)];
        [path addQuadCurveToPoint:CGPointMake(maxX + tail - 1, tailY + 1) controlPoint:CGPointMake(maxX + tail + 0.5, tailY)];
        [path addLineToPoint:CGPointMake(maxX, tailY + 6)];
    }
    [path addLineToPoint:CGPointMake(maxX, maxY - r)];
    [path addArcWithCenter:CGPointMake(maxX - r, maxY - r) radius:r startAngle:0 endAngle:M_PI_2 clockwise:YES];
    [path addLineToPoint:CGPointMake(minX + r, maxY)];
    [path addArcWithCenter:CGPointMake(minX + r, maxY - r) radius:r startAngle:M_PI_2 endAngle:M_PI clockwise:YES];
    if (!tailOnRight) {
        [path addLineToPoint:CGPointMake(minX, tailY + 6)];
        [path addLineToPoint:CGPointMake(minX - tail + 1, tailY + 1)];
        [path addQuadCurveToPoint:CGPointMake(minX - tail + 1, tailY - 1) controlPoint:CGPointMake(minX - tail - 0.5, tailY)];
        [path addLineToPoint:CGPointMake(minX, tailY - 6)];
    }
    [path addLineToPoint:CGPointMake(minX, minY + r)];
    [path addArcWithCenter:CGPointMake(minX + r, minY + r) radius:r startAngle:M_PI endAngle:3 * M_PI_2 clockwise:YES];
    [path closePath];
    return path;
}
- (void)layoutHint {
    UIVisualEffectView *hint = self.hint;
    UILabel *label = self.hintLabel;
    if (!hint || !label) return;
    CGRect safe = [self safeRect];
    CGPoint center = self.container.center;
    BOOL tailed = hint.maskView != nil;
    CGFloat gap = 16, tail = tailed ? 6 : 0, padX = 14, padY = 10;
    // Beside the opener, on the side facing the screen, with the tail in the gap.
    CGFloat edge = self.right ? center.x - kLSOpenerSize / 2 - gap : center.x + kLSOpenerSize / 2 + gap;
    CGFloat available = self.right ? edge - CGRectGetMinX(safe) - 12 : CGRectGetMaxX(safe) - 12 - edge;
    CGFloat maxWidth = MIN(260, available);
    if (maxWidth < 120) { [self dismissHint]; return; }
    CGSize fit = [label sizeThatFits:CGSizeMake(maxWidth - 2 * padX, CGFLOAT_MAX)];
    CGFloat width = MIN(maxWidth, ceil(fit.width) + 2 * padX), height = ceil(fit.height) + 2 * padY;
    CGFloat y = MAX(CGRectGetMinY(safe) + 8, MIN(CGRectGetMaxY(safe) - 8 - height, center.y - height / 2));
    CGFloat frameX = self.right ? edge - width : edge - tail;
    hint.bounds = CGRectMake(0, 0, width + tail, height);
    hint.center = CGPointMake(frameX + (width + tail) / 2, y + height / 2);
    self.hintGround.bounds = hint.bounds;
    self.hintGround.center = hint.center;
    CGRect body = CGRectMake(self.right ? 0 : tail, 0, width, height);
    CGFloat radius = MIN(LSRadiusM, height / 2);
    // The tail aims at the opener's centre, staying clear of the rounded corners.
    CGFloat low = radius + 6, high = height - radius - 6;
    CGFloat tailY = low <= high ? MAX(low, MIN(high, center.y - y)) : height / 2;
    UIBezierPath *shape = tailed ? LSHintBubblePath(body, radius, self.right, tailY, tail)
                                 : [UIBezierPath bezierPathWithRoundedRect:body cornerRadius:radius];
    if (tailed) {
        hint.maskView.frame = hint.bounds;
        ((CAShapeLayer *)hint.maskView.layer).path = shape.CGPath;
    } else {
        LSSetCornerRadius(hint, radius);
        [self.hintGround setNeedsLayout];
    }
    // The mask (or the glass view's clip) hides the outer half of the stroke: 3 pt under
    // Increase Contrast shows 1.5 pt, like the tab's track. Liquid Glass has its own rim otherwise.
    BOOL contrast = LSIncreaseContrast();
    CGFloat scale = self.traitCollection.displayScale > 0 ? self.traitCollection.displayScale : 2;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.hintOutline.frame = hint.bounds;
    self.hintOutline.path = shape.CGPath;
    self.hintOutline.lineWidth = contrast ? 3 : (tailed ? 2 / scale : 0);
    self.hintOutline.strokeColor = [(contrast ? UIColor.labelColor : UIColor.separatorColor) resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    [CATransaction commit];
    label.frame = CGRectInset(body, padX, padY);
}
- (void)dismissHint {
    UIVisualEffectView *hint = self.hint;
    UILabel *label = self.hintLabel;
    CAShapeLayer *outline = self.hintOutline;
    if (!hint) return;
    self.hint = nil;
    self.hintLabel = nil;
    self.hintOutline = nil;
    UIView *ground = self.hintGround;
    self.hintGround = nil;
    // Mirrors the entrance: it slips back toward the opener as it fades.
    CGAffineTransform away = LSMapAnimationsEnabled() ? CGAffineTransformMakeTranslation(self.right ? 12 : -12, 0) : CGAffineTransformIdentity;
    [UIView animateWithDuration:0.25 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        hint.effect = nil;
        ground.alpha = 0;
        hint.transform = ground.transform = away;
        label.alpha = 0;
    } completion:^(__unused BOOL finished) { [hint removeFromSuperview]; [ground removeFromSuperview]; }];
    outline.opacity = 0;
    [self scheduleDim];
}

// MARK: Quick actions

// Long-press menu: route controls without opening the picker. Its header says what is
// happening now; the items are built when it opens.
- (UIMenu *)openerMenu {
    __weak typeof(self) weakSelf = self;
    return [UIMenu menuWithTitle:LSOpenerStatus(NO) children:@[[UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        LSOpenerViewController *strongSelf = weakSelf;
        completion(strongSelf ? [strongSelf quickActions] : @[]);
    }]]];
}
- (NSArray<UIMenuElement *> *)quickActions {
    __weak typeof(self) weakSelf = self;
    LSSessionMode mode = [self menuMode];
    NSMutableArray<UIMenuElement *> *sections = [NSMutableArray array];
    UIMenu *(^section)(NSString *, NSArray<UIMenuElement *> *) = ^UIMenu *(NSString *title, NSArray<UIMenuElement *> *children) {
        return [UIMenu menuWithTitle:title image:nil identifier:nil options:UIMenuOptionsDisplayInline children:children];
    };
    UIAction *open = [UIAction actionWithTitle:@"Open LSpoof" image:[UIImage systemImageNamed:@"map"] identifier:nil handler:^(__unused UIAction *action) {
        LSOpenerViewController *strongSelf = weakSelf;
        if (strongSelf.openPicker) strongSelf.openPicker();
    }];
    NSString *tuckSymbol = self.tucked ? (self.right ? @"arrow.uturn.left" : @"arrow.uturn.right") : (self.right ? @"arrow.right.to.line" : @"arrow.left.to.line");
    UIAction *tuck = [UIAction actionWithTitle:self.tucked ? @"Bring back" : @"Tuck into edge" image:[UIImage systemImageNamed:tuckSymbol] identifier:nil handler:^(__unused UIAction *action) {
        LSOpenerViewController *strongSelf = weakSelf;
        [strongSelf setTuckedAway:!strongSelf.tucked];
    }];
    if (mode == LSSessionModeMoving || mode == LSSessionModePaused) {
        BOOL paused = mode == LSSessionModePaused;
        UIAction *slower = [UIAction actionWithTitle:@"Slower" image:[UIImage systemImageNamed:@"tortoise.fill"] identifier:nil handler:^(__unused UIAction *action) { [weakSelf nudge:-1]; }];
        UIAction *toggle = [UIAction actionWithTitle:paused ? @"Resume" : @"Pause" image:[UIImage systemImageNamed:paused ? @"play.fill" : @"pause.fill"] identifier:nil
                                             handler:^(__unused UIAction *action) { [weakSelf togglePause]; }];
        UIAction *faster = [UIAction actionWithTitle:@"Faster" image:[UIImage systemImageNamed:@"hare.fill"] identifier:nil handler:^(__unused UIAction *action) { [weakSelf nudge:1]; }];
        // Speed steps keep the menu open; the header is refreshed after each one.
        slower.attributes = UIMenuElementAttributesKeepsMenuPresented;
        faster.attributes = UIMenuElementAttributesKeepsMenuPresented;
        UIMenu *controls = section(@"", @[slower, toggle, faster]);
        controls.preferredElementSize = UIMenuElementSizeMedium;
        [sections addObject:controls];
        UIAction *hold = [UIAction actionWithTitle:@"Stop and hold here" image:[UIImage systemImageNamed:@"stop.fill"] identifier:nil handler:^(__unused UIAction *action) { [weakSelf stopAndHold]; }];
        [sections addObject:section(@"", @[hold])];
        [sections addObject:section(@"", @[open, tuck])];
    } else {
        NSMutableArray<UIMenuElement *> *first = [NSMutableArray array];
        // A route that stopped part-way, after a relaunch or Stop and hold (#20).
        LSResumeOffer *offer = LSSessionController.shared.resumeOffer;
        if (offer) {
            UIAction *resume = [UIAction actionWithTitle:@"Resume route" image:[UIImage systemImageNamed:@"play.fill"] identifier:nil handler:^(__unused UIAction *action) { [weakSelf resumeStoppedRoute]; }];
            resume.subtitle = LSResumeSummary(offer, NO);
            [first addObject:resume];
        }
        if (mode == LSSessionModeOff && PersistenceManager.shared.hasStoredCoordinate) {
            UIAction *apply = [UIAction actionWithTitle:@"Apply last location" image:[UIImage systemImageNamed:@"clock.arrow.circlepath"] identifier:nil handler:^(__unused UIAction *action) { [weakSelf applyLastLocation]; }];
            apply.subtitle = LSKnownPlaceName(PersistenceManager.shared.spoofCoordinate) ?: LSCoordinateText(PersistenceManager.shared.spoofCoordinate);
            [first addObject:apply];
        }
        [first addObject:open];
        [first addObject:tuck];
        [sections addObject:section(@"", first)];
    }
    // Moving by hand (#34): from where the location is, or the real one when nothing is applied.
    BOOL stick = LSSteering.shared.isOpen;
    UIAction *joystick = [UIAction actionWithTitle:stick ? @"Close joystick" : @"Joystick" image:[UIImage systemImageNamed:@"gamecontroller"] identifier:nil
                                           handler:^(__unused UIAction *action) { [weakSelf toggleJoystick]; }];
    if (!stick) joystick.subtitle = mode == LSSessionModeOff ? @"Move by hand, from your real location" : (mode == LSSessionModeStatic ? @"Move the location by hand" : @"Stops the route");
    // Recording the real route goes on beside whatever is applied (#34).
    LSRecorder *recorder = LSRecorder.shared;
    BOOL recording = recorder.state == LSRecorderStateRecording, unsaved = recorder.state == LSRecorderStateStopped;
    UIAction *record = [UIAction actionWithTitle:recording ? @"Stop recording" : (unsaved ? @"Save the recording…" : @"Start recording")
                                           image:[UIImage systemImageNamed:recording ? @"stop.circle" : @"record.circle"] identifier:nil
                                         handler:^(__unused UIAction *action) { [weakSelf toggleRecording]; }];
    // While a route plays there are more rows: kept short, so Turn off is not pushed under the header.
    BOOL full = mode == LSSessionModeMoving || mode == LSSessionModePaused;
    record.subtitle = recording || unsaved ? [NSString stringWithFormat:@"%@ so far", LSDistanceText(recorder.distance, NO)] : (full ? nil : @"Your real route, to save or replay");
    [sections addObject:section(@"", @[joystick, record])];
    if (mode != LSSessionModeOff) {
        UIAction *off = [UIAction actionWithTitle:@"Turn off" image:[UIImage systemImageNamed:@"power"] identifier:nil handler:^(__unused UIAction *action) { [weakSelf turnOff]; }];
        off.attributes = UIMenuElementAttributesDestructive;
        [sections addObject:section(@"", @[off])];
    }
    return sections;
}
- (void)refreshVisibleMenu {
    UIContextMenuInteraction *interaction = self.button.contextMenuInteraction;
    if (!self.menuOpen || !interaction) return;
    NSArray<UIMenuElement *> *children = [self quickActions];
    NSString *status = LSOpenerStatus(NO);
    // The header shows the new speed straight away.
    [interaction updateVisibleMenuWithBlock:^UIMenu *(UIMenu *visible) {
        return [UIMenu menuWithTitle:status image:visible.image identifier:visible.identifier options:visible.options children:children];
    }];
}
// Each action confirms itself with a haptic; the spoken result comes from the state change
// (or, for speed, right here), since the picker is not open to show it.
- (void)togglePause {
    LSSessionController *session = LSSessionController.shared;
    if (session.snapshot.mode == LSSessionModePaused) [session resume];
    else [session pause];
    LSHapticSelection();
}
- (BOOL)nudge:(NSInteger)direction {
    BOOL changed = [LSSessionController.shared nudgeSpeed:direction];
    if (changed) {
        LSHapticSelection();
        LSOpenerAnnounce([NSString stringWithFormat:@"Speed %@", LSOpenerSpeedText()]);
    } else {
        LSHapticWarning();
        LSOpenerAnnounce(direction > 0 ? @"Already at the fastest speed" : @"Already at the slowest speed");
    }
    [self refreshVisibleMenu];
    return changed;
}
// Standing still or moving by hand, the menu offers the same: there is no route to control.
- (LSSessionMode)menuMode {
    LSSessionSnapshot *snapshot = LSSessionController.shared.snapshot;
    return snapshot.steered ? LSSessionModeStatic : snapshot.mode;
}
- (void)toggleJoystick {
    LSSteering *steering = LSSteering.shared;
    LSHapticSelection();
    if (steering.isOpen) { [steering close]; LSOpenerAnnounce(@"Joystick closed"); }
    else { [steering open]; LSOpenerAnnounce(@"Joystick opened"); }
}
- (void)toggleRecording {
    LSRecorder *recorder = LSRecorder.shared;
    if (recorder.state == LSRecorderStateIdle) {
        NSString *reason = nil;
        if ([recorder startWithReason:&reason]) {
            LSHapticSuccess();
            LSOpenerAnnounce(@"Recording started");
            return;
        }
        LSHapticError();
        LSOpenerAnnounce(reason ?: @"Couldn't start recording");
        // The picker says it on the screen as well.
        recorder.startFailure = reason;
        if (self.openPicker) self.openPicker();
        return;
    }
    [recorder stop];
    LSHapticSuccess();
    if (recorder.state == LSRecorderStateIdle) { LSOpenerAnnounce(@"Nothing was recorded"); return; }
    recorder.wantsFinishing = YES;
    if (self.openPicker) self.openPicker();
}
- (void)stopAndHold {
    [LSSessionController.shared stopAndHold];
    LSHapticSuccess();
}
- (void)resumeStoppedRoute {
    if ([LSSessionController.shared resumeRoute]) LSHapticSuccess();
    else { LSHapticError(); LSOpenerAnnounce(@"Couldn't resume the route"); }
}
- (void)applyLastLocation {
    if (!PersistenceManager.shared.hasStoredCoordinate) return;
    CLLocationCoordinate2D last = PersistenceManager.shared.spoofCoordinate;
    // A saved place wanders as far as it was set to.
    LSBookmark *saved = [BookmarksManager.shared bookmarkNearCoordinate:last];
    if ([LSSessionController.shared applyStaticCoordinate:last radiusOverride:saved ? saved.radius : NAN]) LSHapticSuccess();
    else { LSHapticError(); LSOpenerAnnounce(@"Couldn't apply the last location"); }
}
- (void)turnOff {
    // The state change then says that Apply last location can bring it back.
    self.offFromQuickAction = YES;
    [LSSessionController.shared disable];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ weakSelf.offFromQuickAction = NO; });
    LSHapticImpact(UIImpactFeedbackStyleMedium);
}
- (NSArray<UIAccessibilityCustomAction *> *)accessibilityQuickActions {
    __weak typeof(self) weakSelf = self;
    LSSessionMode mode = [self menuMode];
    NSMutableArray<UIAccessibilityCustomAction *> *actions = [NSMutableArray array];
    void (^add)(NSString *, NSString *, dispatch_block_t) = ^(NSString *name, NSString *symbol, dispatch_block_t block) {
        [actions addObject:[[UIAccessibilityCustomAction alloc] initWithName:name image:[UIImage systemImageNamed:symbol]
                                                               actionHandler:^BOOL(__unused UIAccessibilityCustomAction *action) { block(); return YES; }]];
    };
    if (mode == LSSessionModeMoving || mode == LSSessionModePaused) {
        BOOL paused = mode == LSSessionModePaused;
        add(paused ? @"Resume route" : @"Pause route", paused ? @"play.fill" : @"pause.fill", ^{ [weakSelf togglePause]; });
        add(@"Faster", @"hare.fill", ^{ [weakSelf nudge:1]; });
        add(@"Slower", @"tortoise.fill", ^{ [weakSelf nudge:-1]; });
        add(@"Stop and hold here", @"stop.fill", ^{ [weakSelf stopAndHold]; });
    } else if (mode == LSSessionModeOff && PersistenceManager.shared.hasStoredCoordinate) {
        add(@"Apply last location", @"clock.arrow.circlepath", ^{ [weakSelf applyLastLocation]; });
    } else if (LSSessionController.shared.resumeOffer) {
        add(@"Resume route", @"play.fill", ^{ [weakSelf resumeStoppedRoute]; });
    }
    if (mode != LSSessionModeOff) add(@"Turn off", @"power", ^{ [weakSelf turnOff]; });
    add(LSSteering.shared.isOpen ? @"Close joystick" : @"Open joystick", @"gamecontroller", ^{ [weakSelf toggleJoystick]; });
    LSRecorderState recorder = LSRecorder.shared.state;
    add(recorder == LSRecorderStateIdle ? @"Start recording" : (recorder == LSRecorderStateRecording ? @"Stop recording" : @"Save the recording"),
        @"record.circle", ^{ [weakSelf toggleRecording]; });
    BOOL right = self.right;
    add(right ? @"Move to the left side" : @"Move to the right side", right ? @"arrow.left" : @"arrow.right", ^{ [weakSelf moveToRight:!right]; });
    add(@"Move up", @"arrow.up", ^{ [weakSelf moveVertically:-1]; });
    add(@"Move down", @"arrow.down", ^{ [weakSelf moveVertically:1]; });
    BOOL tucked = self.tucked;
    add(tucked ? @"Bring back" : @"Tuck into edge", tucked ? @"arrow.uturn.left" : @"arrow.right.to.line", ^{ [weakSelf setTuckedAway:!tucked]; });
    return actions;
}
@end

@class LSOverlayManager;
@interface LSOverlayState : NSObject <UIAdaptivePresentationControllerDelegate>
@property (nonatomic, weak, nullable) UIWindowScene *scene;
@property (nonatomic, weak, nullable) UIWindow *hostWindow;
@property (nonatomic, strong, nullable) LSOpenerWindow *openerWindow;
@property (nonatomic, strong, nullable) LSOpenerWindow *stickWindow;
@property (nonatomic, weak, nullable) MapPickerViewController *picker;
@property (nonatomic, strong, nullable) NSTimer *holdTimer;
@property (nonatomic) BOOL triggered;
@property (nonatomic) BOOL presenting;
@property (nonatomic) NSInteger activeTouches;
@end
@implementation LSOverlayState
- (void)presentationControllerDidDismiss:(UIPresentationController *)controller {
    (void)controller;
    self.picker = nil;
    self.presenting = NO;
    // The gesture latch is cleared only by an observed touch release.
    [LSOverlayManager refreshOpeners];
}
@end

@interface LSOverlayManager ()
@property (nonatomic) BOOL installed;
@property (nonatomic) BOOL stickOpen;
@property (nonatomic, strong) NSMutableDictionary<NSString *, LSOverlayState *> *states;
+ (instancetype)shared;
- (LSOverlayState *)stateForWindow:(UIWindow *)window;
- (void)presentState:(LSOverlayState *)state;
- (void)updateTouches:(UIEvent *)event;
- (void)refresh;
@end

static __thread NSUInteger ls_eventHookDepth;
static void LSInstallEventHook(void) {
    UIApplication *application = UIApplication.sharedApplication;
    Class cls = [application class];
    if (!LSClassDefinesInstanceMethodLocally(cls, @selector(sendEvent:))) cls = UIApplication.class;
    SEL selector = @selector(sendEvent:);
    LSInstallInstanceHook(cls, selector, ^IMP(IMP implementation) {
        void (*original)(id, SEL, UIEvent *) = (void *)implementation;
        return imp_implementationWithBlock(^(id receiver, UIEvent *event) {
            ls_eventHookDepth++;
            @try { original(receiver, selector, event); }
            @finally { ls_eventHookDepth--; }
            if (ls_eventHookDepth == 0 && event.type == UIEventTypeTouches) [[LSOverlayManager shared] updateTouches:event];
        });
    });
}

@implementation LSOverlayManager
+ (instancetype)shared {
    static LSOverlayManager *manager;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ manager = [[self alloc] init]; manager.states = [NSMutableDictionary dictionary]; });
    return manager;
}
+ (void)install {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self install]; }); return; }
    LSOverlayManager *manager = self.shared;
    LSInstallEventHook();
    if (manager.installed) { [manager refresh]; return; }
    manager.installed = YES;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[UIApplicationDidFinishLaunchingNotification, UIApplicationDidBecomeActiveNotification, UISceneDidActivateNotification]) {
        [center addObserver:manager selector:@selector(activated:) name:name object:nil];
    }
    [center addObserver:manager selector:@selector(steeringChanged:) name:LSSteeringDidChangeNotification object:nil];
    for (NSNotificationName name in @[UIApplicationDidEnterBackgroundNotification, UISceneWillDeactivateNotification]) {
        [center addObserver:manager selector:@selector(deactivated:) name:name object:nil];
    }
    [center addObserver:manager selector:@selector(disconnected:) name:UISceneDidDisconnectNotification object:nil];
    [manager refresh];
}
+ (void)refreshOpeners {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self refreshOpeners]; }); return; }
    [self.shared refresh];
}
+ (void)presentMapPickerInWindow:(UIWindow *)window {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self presentMapPickerInWindow:window]; }); return; }
    if (!window || [window isKindOfClass:LSOpenerWindow.class]) return;
    [self.shared presentState:[self.shared stateForWindow:window]];
}
+ (void)presentMapPicker {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self presentMapPicker]; }); return; }
    NSArray<UIWindow *> *windows = [self.shared foregroundHostWindows];
    // Without a source window, an ambiguous multi-scene request does not guess a scene.
    if (windows.count == 1) [self presentMapPickerInWindow:windows.firstObject];
}
- (NSString *)keyForWindow:(UIWindow *)window {
    return window.windowScene ? window.windowScene.session.persistentIdentifier : [NSString stringWithFormat:@"legacy-%p", window];
}
- (LSOverlayState *)stateForWindow:(UIWindow *)window {
    NSString *key = [self keyForWindow:window];
    LSOverlayState *state = self.states[key];
    if (!state) { state = [[LSOverlayState alloc] init]; self.states[key] = state; }
    state.scene = window.windowScene;
    state.hostWindow = window;
    return state;
}
- (NSArray<UIWindow *> *)foregroundHostWindows {
    NSMutableArray *windows = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
        UIWindow *candidate = nil;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if ([window isKindOfClass:LSOpenerWindow.class] || window.hidden || window.alpha <= 0.01 || window.windowLevel != UIWindowLevelNormal || !window.rootViewController) continue;
            if (!candidate || window.isKeyWindow) candidate = window;
        }
        if (candidate) [windows addObject:candidate];
    }
    if (!windows.count && UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
        id<UIApplicationDelegate> delegate = UIApplication.sharedApplication.delegate;
        UIWindow *legacy = [delegate respondsToSelector:@selector(window)] ? delegate.window : nil;
        if (legacy && !legacy.windowScene && !legacy.hidden && legacy.rootViewController) [windows addObject:legacy];
    }
    return windows;
}
- (BOOL)isForeground:(LSOverlayState *)state {
    return state.hostWindow && !state.hostWindow.hidden &&
        (state.scene ? state.scene.activationState == UISceneActivationStateForegroundActive : UIApplication.sharedApplication.applicationState == UIApplicationStateActive);
}
- (void)refresh {
    for (UIWindow *window in [self foregroundHostWindows]) [self stateForWindow:window];
    for (LSOverlayState *state in self.states.allValues) {
        BOOL visible = [self isForeground:state] && PersistenceManager.shared.showFloatingButton && !state.picker && !state.presenting;
        if (visible && !state.openerWindow) [self createOpener:state];
        [self setOpener:state visible:visible animated:YES];
    }
    [self refreshSticks];
}
// The joystick shows in every scene in front, except under the picker.
- (void)refreshSticks {
    BOOL covered = NO, open = LSSteering.shared.isOpen;
    for (LSOverlayState *state in self.states.allValues) {
        BOOL front = [self isForeground:state];
        covered = covered || (front && (state.picker || state.presenting));
        BOOL visible = open && front && !state.picker && !state.presenting;
        if (visible && !state.stickWindow) [self createStick:state];
        LSOpenerWindow *window = state.stickWindow;
        if (!window || window.hidden == !visible) continue;
        window.hidden = !visible;
        if (visible) [(LSStickViewController *)window.rootViewController stickWillAppear];
    }
    LSSteering.shared.suspended = open && covered;
}
- (void)createStick:(LSOverlayState *)state {
    LSOpenerWindow *window = state.scene ? [[LSOpenerWindow alloc] initWithWindowScene:state.scene] : [[LSOpenerWindow alloc] initWithFrame:state.hostWindow.bounds];
    // Under the floating button, so its menu opens over the joystick.
    window.windowLevel = UIWindowLevelNormal + 0.5;
    window.backgroundColor = UIColor.clearColor;
    LSStickViewController *controller = [[LSStickViewController alloc] init];
    window.rootViewController = controller;
    (void)controller.view;
    window.opener = controller.panel;
    window.hidden = YES;
    state.stickWindow = window;
}
- (void)steeringChanged:(NSNotification *)note {
    (void)note;
    // Many times a second while it moves; only opening and closing concern the windows.
    BOOL open = LSSteering.shared.isOpen;
    if (open == self.stickOpen) return;
    self.stickOpen = open;
    [self refresh];
}
// animated: the opener shrinks away first (and a fade already under way is left to finish);
// otherwise it hides at once, as for backgrounding.
- (void)setOpener:(LSOverlayState *)state visible:(BOOL)visible animated:(BOOL)animated {
    LSOpenerWindow *window = state.openerWindow;
    if (!window) return;
    LSOpenerViewController *controller = [window.rootViewController isKindOfClass:LSOpenerViewController.class] ? (LSOpenerViewController *)window.rootViewController : nil;
    if (visible) {
        if (!window.hidden && !controller.leaving) return;
        // Setting hidden does not change the host's key window or keyboard focus.
        window.hidden = NO;
        [controller openerDidAppear];
        return;
    }
    if (window.hidden) return;
    if (animated && controller) {
        if (controller.leaving) return;
        __weak LSOpenerWindow *weakWindow = window;
        __weak LSOpenerViewController *weakController = controller;
        [controller leaveWithCompletion:^{
            weakController.leaving = NO;
            weakWindow.hidden = YES;
        }];
        return;
    }
    [controller openerWillHide];
    window.hidden = YES;
}
- (void)createOpener:(LSOverlayState *)state {
    LSOpenerWindow *window = state.scene ? [[LSOpenerWindow alloc] initWithWindowScene:state.scene] : [[LSOpenerWindow alloc] initWithFrame:state.hostWindow.bounds];
    window.windowLevel = UIWindowLevelNormal + 1;
    window.backgroundColor = UIColor.clearColor;
    LSOpenerViewController *controller = [[LSOpenerViewController alloc] init];
    __weak LSOverlayState *weakState = state;
    controller.openPicker = ^{
        LSOverlayState *state = weakState;
        if (state) [[LSOverlayManager shared] presentState:state];
    };
    window.rootViewController = controller;
    (void)controller.view;
    window.opener = controller.opener;
    window.player = controller.player;
    state.openerWindow = window;
    // Stays hidden until refresh shows it, so it can animate in.
}
- (void)presentState:(LSOverlayState *)state {
    if (![self isForeground:state] || state.presenting || state.picker) return;
    UIViewController *host = state.hostWindow.rootViewController;
    while (host.presentedViewController) host = host.presentedViewController;
    if (!host || host.isBeingDismissed || host.isBeingPresented || !host.view.window) return;
    MapPickerViewController *picker = [[MapPickerViewController alloc] init];
    picker.modalPresentationStyle = UIModalPresentationPageSheet;
    picker.preferredContentSize = CGSizeMake(620, 760);
    picker.sheetPresentationController.detents = @[[UISheetPresentationControllerDetent largeDetent]];
    picker.sheetPresentationController.prefersGrabberVisible = YES;
    picker.sheetPresentationController.preferredCornerRadius = 24;
    picker.presentationController.delegate = state;
    state.picker = picker;
    state.presenting = YES;
    [state.holdTimer invalidate]; state.holdTimer = nil;
    [self setOpener:state visible:NO animated:YES];
    [self refreshSticks];
    __weak LSOverlayState *weakState = state;
    picker.didDismiss = ^{
        LSOverlayState *state = weakState;
        if (!state) return;
        state.picker = nil; state.presenting = NO;
        [LSOverlayManager refreshOpeners];
    };
    [host presentViewController:picker animated:LSMapAnimationsEnabled() completion:^{
        LSOverlayState *state = weakState;
        state.presenting = NO;
        [LSOverlayManager refreshOpeners];
    }];
    __weak MapPickerViewController *weakPicker = picker;
    // Recover from a refused host presentation by inspecting the actual presentation relationship.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LSOverlayState *state = weakState;
        MapPickerViewController *picker = weakPicker;
        if (state.picker == picker && !picker.presentingViewController && !picker.view.window) {
            state.picker = nil; state.presenting = NO; [LSOverlayManager refreshOpeners];
        }
    });
}
- (void)closePlayersInScene:(nullable UIWindowScene *)scene {
    for (LSOverlayState *state in self.states.allValues) {
        if (state.scene != scene || state.openerWindow.hidden) continue;
        UIViewController *controller = state.openerWindow.rootViewController;
        if ([controller isKindOfClass:LSOpenerViewController.class]) [(LSOpenerViewController *)controller touchedElsewhere];
    }
}
- (void)updateTouches:(UIEvent *)event {
    if (!NSThread.isMainThread) return;
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, LSOverlayState *> *touchedStates = [NSMutableDictionary dictionary];
    for (UITouch *touch in event.allTouches) {
        UIWindow *window = touch.window;
        // A touch in the app closes the player, and is still the app's.
        if (window && touch.phase == UITouchPhaseBegan && ![window isKindOfClass:LSOpenerWindow.class]) [self closePlayersInScene:window.windowScene];
        if (!window || [window isKindOfClass:LSOpenerWindow.class] || window.windowLevel != UIWindowLevelNormal) continue;
        LSOverlayState *state = [self stateForWindow:window];
        NSString *key = [self keyForWindow:window];
        BOOL active = touch.phase == UITouchPhaseBegan || touch.phase == UITouchPhaseMoved || touch.phase == UITouchPhaseStationary;
        counts[key] = @([counts[key] integerValue] + (active ? 1 : 0));
        touchedStates[key] = state;
    }
    for (NSString *key in touchedStates) {
        LSOverlayState *state = touchedStates[key];
        state.activeTouches = [counts[key] integerValue];
        if (state.activeTouches < 3) {
            state.triggered = NO;
            [state.holdTimer invalidate]; state.holdTimer = nil;
            continue;
        }
        if (state.picker || state.presenting || ![self isForeground:state]) {
            [state.holdTimer invalidate]; state.holdTimer = nil; continue;
        }
        if (state.triggered || state.holdTimer) continue;
        __weak LSOverlayState *weakState = state;
        state.holdTimer = [NSTimer timerWithTimeInterval:0.8 repeats:NO block:^(__unused NSTimer *timer) {
            LSOverlayState *state = weakState;
            state.holdTimer = nil;
            if (!state || state.triggered || state.activeTouches < 3 || state.picker || state.presenting) return;
            state.triggered = YES;
            [[LSOverlayManager shared] presentState:state];
        }];
        [NSRunLoop.mainRunLoop addTimer:state.holdTimer forMode:NSRunLoopCommonModes];
    }
}
- (void)activated:(NSNotification *)note { (void)note; LSInstallEventHook(); [self refresh]; }
- (void)deactivated:(NSNotification *)note {
    for (LSOverlayState *state in self.states.allValues) {
        if ([note.object isKindOfClass:UIScene.class] && state.scene != note.object) continue;
        [state.holdTimer invalidate]; state.holdTimer = nil;
        if (state.activeTouches >= 3) state.triggered = YES;
        [self setOpener:state visible:NO animated:NO];
        state.stickWindow.hidden = YES;
        // Preserve the picker reference and release latch through background/foreground.
    }
    [LSSteering.shared appWentAway];
}
- (void)disconnected:(NSNotification *)note {
    for (NSString *key in self.states.allKeys) {
        LSOverlayState *state = self.states[key];
        if (state.scene == note.object) {
            [state.holdTimer invalidate];
            [self setOpener:state visible:NO animated:NO];
            state.openerWindow = nil;
            state.stickWindow.hidden = YES;
            state.stickWindow = nil;
            [self.states removeObjectForKey:key];
        }
    }
}
@end
