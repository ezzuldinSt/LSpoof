#import "LSStickView.h"
#import "LSSteering.h"
#import "LSStick.h"
#import "LSUI.h"
#import "LSUnits.h"
#import "RouteSimulator.h"

static NSString * const kLSStickXKey = @"LSStickX";
static NSString * const kLSStickYKey = @"LSStickY";
static const CGFloat kLSPadSize = 148, kLSKnobSize = 60, kLSPanelInset = 10, kLSPanelWidth = kLSPadSize + 2 * kLSPanelInset;
// With a game controller in use, the panel is this long out of the app's way after the last touch.
static const NSTimeInterval kLSStickShrinkAfter = 3;

static NSUserDefaults *LSStickDefaults(void) {
    static NSUserDefaults *defaults;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ defaults = [[NSUserDefaults alloc] initWithSuiteName:@"com.locationspoofer.dylib"]; });
    return defaults;
}

// The pad: a touch anywhere on it points from its middle.
@interface LSStickPad : UIControl
@property (nonatomic, strong) UIView *knob;
@property (nonatomic, strong) CAShapeLayer *rim;
// The side it is pushed to lights up, the more the further out: a soft light and an arc on the rim.
@property (nonatomic, strong) CAGradientLayer *glow;
@property (nonatomic, strong) CAShapeLayer *arc;
@property (nonatomic) BOOL atRim;
- (void)showEast:(double)east north:(double)north animated:(BOOL)animated;
@end

@implementation LSStickPad
- (instancetype)init {
    self = [super initWithFrame:CGRectMake(0, 0, kLSPadSize, kLSPadSize)];
    if (!self) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[[self.widthAnchor constraintEqualToConstant:kLSPadSize], [self.heightAnchor constraintEqualToConstant:kLSPadSize]]];
    self.rim = [CAShapeLayer layer];
    self.rim.path = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(self.bounds, 1, 1)].CGPath;
    [self.layer addSublayer:self.rim];
    CALayer *lights = [CALayer layer];
    lights.frame = self.bounds;
    CAShapeLayer *inside = [CAShapeLayer layer];
    inside.path = self.rim.path;
    lights.mask = inside;
    [self.layer addSublayer:lights];
    self.glow = [CAGradientLayer layer];
    self.glow.type = kCAGradientLayerRadial;
    self.glow.frame = self.bounds;
    self.glow.opacity = 0;
    [lights addSublayer:self.glow];
    // Drawn at the top and turned to where it goes.
    self.arc = [CAShapeLayer layer];
    self.arc.frame = self.bounds;
    self.arc.path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(kLSPadSize / 2, kLSPadSize / 2) radius:kLSPadSize / 2 - 2.5
                                               startAngle:-M_PI_2 - 0.62 endAngle:-M_PI_2 + 0.62 clockwise:YES].CGPath;
    self.arc.fillColor = nil;
    self.arc.lineCap = kCALineCapRound;
    self.arc.lineWidth = 3;
    self.arc.opacity = 0;
    [self.layer addSublayer:self.arc];
    // Which way is up, as the app's map may be turned.
    CGFloat middle = kLSPadSize / 2;
    NSArray<NSString *> *names = @[@"N", @"E", @"S", @"W"];
    for (NSUInteger index = 0; index < names.count; index++) {
        UILabel *name = [[UILabel alloc] init];
        name.text = names[index];
        name.font = [UIFont systemFontOfSize:index ? 11 : 13 weight:index ? UIFontWeightMedium : UIFontWeightBold];
        name.textColor = index ? UIColor.secondaryLabelColor : UIColor.labelColor;
        [name sizeToFit];
        double angle = index * M_PI_2;
        name.center = CGPointMake(middle + sin(angle) * (middle - 13), middle - cos(angle) * (middle - 13));
        [self addSubview:name];
    }
    self.knob = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kLSKnobSize, kLSKnobSize)];
    self.knob.center = CGPointMake(middle, middle);
    self.knob.layer.cornerRadius = kLSKnobSize / 2;
    self.knob.layer.shadowColor = UIColor.blackColor.CGColor;
    self.knob.layer.shadowOpacity = 0.25;
    self.knob.layer.shadowRadius = 5;
    self.knob.layer.shadowOffset = CGSizeMake(0, 2);
    self.knob.layer.shadowPath = [UIBezierPath bezierPathWithOvalInRect:self.knob.bounds].CGPath;
    self.knob.userInteractionEnabled = NO;
    [self addSubview:self.knob];
    [self applyColors];
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = @"Joystick";
    self.accessibilityHint = @"Up is north. The actions make it go in a direction, and stop.";
    return self;
}
- (void)applyColors {
    UITraitCollection *traits = self.traitCollection;
    BOOL contrast = LSIncreaseContrast();
    self.rim.fillColor = [[UIColor.labelColor colorWithAlphaComponent:contrast ? 0.12 : 0.06] resolvedColorWithTraitCollection:traits].CGColor;
    self.rim.strokeColor = [(contrast ? UIColor.labelColor : UIColor.separatorColor) resolvedColorWithTraitCollection:traits].CGColor;
    self.rim.lineWidth = contrast ? 2 : 1;
    // The knob is green while it moves, and so is its light.
    UIColor *light = [LSSuccessColor() resolvedColorWithTraitCollection:traits];
    self.arc.strokeColor = light.CGColor;
    self.glow.colors = @[(id)[light colorWithAlphaComponent:0.55].CGColor, (id)[light colorWithAlphaComponent:0.16].CGColor, (id)[light colorWithAlphaComponent:0].CGColor];
    self.glow.locations = @[@0, @0.5, @1];
}
- (void)lightEast:(double)east north:(double)north animated:(BOOL)animated {
    double length = MIN(1, hypot(east, north));
    BOOL full = length >= 0.999;
    [CATransaction begin];
    [CATransaction setDisableActions:!animated || !LSMapAnimationsEnabled()];
    [CATransaction setAnimationDuration:0.25];
    // Let go, the light fades out where it is.
    if (length > 0) {
        CGPoint side = CGPointMake(0.5 + 0.5 * east / length, 0.5 - 0.5 * north / length);
        self.glow.startPoint = side;
        self.glow.endPoint = CGPointMake(side.x + 0.62, side.y + 0.62);
        self.arc.transform = CATransform3DMakeRotation(atan2(east, north), 0, 0, 1);
    }
    self.glow.opacity = (float)length;
    self.arc.opacity = (float)(length * length);
    self.arc.lineWidth = full ? 5 : 3;
    [CATransaction commit];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous { [super traitCollectionDidChange:previous]; [self applyColors]; }
- (void)showEast:(double)east north:(double)north animated:(BOOL)animated {
    CGFloat reach = (kLSPadSize - kLSKnobSize) / 2;
    CGPoint center = CGPointMake(kLSPadSize / 2 + east * reach, kLSPadSize / 2 - north * reach);
    [self lightEast:east north:north animated:animated];
    if (CGPointEqualToPoint(center, self.knob.center)) return;
    if (animated) LSAnimateBouncy(^{ self.knob.center = center; }, nil);
    else self.knob.center = center;
}
- (void)follow:(UITouch *)touch {
    CGPoint point = [touch locationInView:self];
    // All the way out is where the knob's middle meets its reach.
    CGFloat reach = (kLSPadSize - kLSKnobSize) / 2;
    double east = (point.x - kLSPadSize / 2) / reach, north = (kLSPadSize / 2 - point.y) / reach, length = hypot(east, north);
    if (length > 1) { east /= length; north /= length; }
    [self.knob.layer removeAllAnimations];
    [self showEast:east north:north animated:NO];
    [LSSteering.shared pushEast:east north:north];
    // Full speed can be felt, so the thumb needs no look.
    bool out = self.atRim;
    if (LSStickReachesRim(&out, hypot(LSSteering.shared.east, LSSteering.shared.north))) LSHapticImpact(UIImpactFeedbackStyleRigid);
    self.atRim = out;
}
- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    (void)event;
    if (!LSSteering.shared.isReady) return NO;
    LSHapticImpact(UIImpactFeedbackStyleLight);
    self.atRim = NO;
    [self follow:touch];
    return YES;
}
- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event { (void)event; [self follow:touch]; return YES; }
- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event { (void)touch; (void)event; [LSSteering.shared letGo]; }
- (void)cancelTrackingWithEvent:(UIEvent *)event { (void)event; [LSSteering.shared letGo]; }
@end

// Tells about every touch that begins on it.
@interface LSStickPanel : UIView
@property (nonatomic, copy, nullable) dispatch_block_t touched;
@end
@implementation LSStickPanel
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit && self.touched) self.touched();
    return hit;
}
@end

@interface LSStickViewController () <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UIVisualEffectView *glass;
@property (nonatomic, strong) UIView *ground;
@property (nonatomic, strong) UIStackView *content;
// What is left of the panel while a game controller moves the location: the speed.
@property (nonatomic, strong) UIButton *smallButton;
@property (nonatomic, copy, nullable) NSString *smallKey;
@property (nonatomic, copy) NSArray<NSLayoutConstraint *> *wholeLayout;
@property (nonatomic, copy) NSArray<NSLayoutConstraint *> *smallLayout;
@property (nonatomic) BOOL small;
@property (nonatomic) BOOL hasController;
@property (nonatomic, strong) LSStickPad *pad;
@property (nonatomic, strong) UIButton *speedButton;
@property (nonatomic, strong) UIButton *keepButton;
@property (nonatomic, strong) UILabel *status;
@property (nonatomic) CGPoint dragOrigin;
@property (nonatomic) BOOL dragging;
@property (nonatomic) BOOL announcedReady;
@end

@implementation LSStickViewController

- (void)loadView {
    UIView *view = [[UIView alloc] init];
    view.backgroundColor = UIColor.clearColor;
    self.view = view;
}

static UIButton *LSStickButton(Class type, NSString *symbol, NSString *label) {
    UIButtonConfiguration *config = UIButtonConfiguration.plainButtonConfiguration;
    config.image = [UIImage systemImageNamed:symbol];
    config.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightSemibold];
    config.baseForegroundColor = UIColor.labelColor;
    config.contentInsets = NSDirectionalEdgeInsetsZero;
    UIButton *button = [type buttonWithType:UIButtonTypeSystem];
    button.configuration = config;
    LSSetCornerRadius(button, 22);
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.accessibilityLabel = label;
    button.largeContentTitle = label;
    button.showsLargeContentViewer = YES;
    [button addInteraction:[[UILargeContentViewerInteraction alloc] init]];
    [NSLayoutConstraint activateConstraints:@[[button.widthAnchor constraintEqualToConstant:44], [button.heightAnchor constraintEqualToConstant:44]]];
    return button;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    __weak typeof(self) weakSelf = self;
    self.speedButton = LSStickButton(LSMenuButton.class, @"figure.walk", @"Joystick speed");
    for (NSLayoutConstraint *size in self.speedButton.constraints) if (size.firstAttribute == NSLayoutAttributeWidth && size.constant == 44) size.active = NO;
    self.speedButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    self.speedButton.showsMenuAsPrimaryAction = YES;
    self.speedButton.accessibilityHint = @"How fast it goes with the stick all the way out.";
    self.speedButton.menu = [UIMenu menuWithTitle:@"Speed with the stick all the way out" children:@[[UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        completion([weakSelf speedItems] ?: @[]);
    }]]];
    UIButton *close = LSStickButton(UIButton.class, @"xmark", @"Close the joystick");
    close.accessibilityHint = @"The location stays where it is.";
    [close addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[self.speedButton, close]];

    self.pad = [[LSStickPad alloc] init];

    self.status = [[UILabel alloc] init];
    self.status.numberOfLines = 0;
    self.status.adjustsFontForContentSizeCategory = YES;
    [self.status setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    self.keepButton = LSStickButton(UIButton.class, @"lock.open", @"Keep going");
    self.keepButton.accessibilityHint = @"Goes on in the last direction without a finger on the stick.";
    [self.keepButton addTarget:self action:@selector(keepTapped) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *bottom = [[UIStackView alloc] initWithArrangedSubviews:@[self.status, self.keepButton]];
    bottom.alignment = UIStackViewAlignmentCenter;
    bottom.spacing = 4;
    // The words begin under the speed's symbol.
    bottom.layoutMarginsRelativeArrangement = YES;
    bottom.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 6, 0, 0);

    UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:@[top, self.pad, bottom]];
    content.axis = UILayoutConstraintAxisVertical;
    content.alignment = UIStackViewAlignmentFill;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    UIVisualEffectView *glass = LSGlassView(LSRadiusM, NO);
    glass.translatesAutoresizingMaskIntoConstraints = NO;
    [glass.contentView addSubview:content];
    [self buildSmallButton];
    [glass.contentView addSubview:self.smallButton];
    self.glass = glass;
    self.content = content;
    LSStickPanel *panel = [[LSStickPanel alloc] init];
    panel.touched = ^{ [weakSelf shrinkLater]; };
    [panel addSubview:glass];
    self.ground = LSAddGlassGround(glass, 0.5);
    // Moved by its frame, so a layout pass never puts it back.
    panel.translatesAutoresizingMaskIntoConstraints = YES;
    [NSLayoutConstraint activateConstraints:@[
        [glass.topAnchor constraintEqualToAnchor:panel.topAnchor], [glass.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor],
        [glass.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor], [glass.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [content.topAnchor constraintEqualToAnchor:glass.contentView.topAnchor constant:4],
        [content.leadingAnchor constraintEqualToAnchor:glass.contentView.leadingAnchor constant:kLSPanelInset],
        [content.widthAnchor constraintEqualToConstant:kLSPadSize],
        [self.smallButton.topAnchor constraintEqualToAnchor:glass.contentView.topAnchor],
        [self.smallButton.leadingAnchor constraintEqualToAnchor:glass.contentView.leadingAnchor]]];
    // Only one of the two sizes the panel; the other stays where it is, clipped and invisible.
    self.wholeLayout = @[[content.trailingAnchor constraintEqualToAnchor:glass.contentView.trailingAnchor constant:-kLSPanelInset],
                         [content.bottomAnchor constraintEqualToAnchor:glass.contentView.bottomAnchor constant:-4]];
    self.smallLayout = @[[self.smallButton.trailingAnchor constraintEqualToAnchor:glass.contentView.trailingAnchor],
                         [self.smallButton.bottomAnchor constraintEqualToAnchor:glass.contentView.bottomAnchor]];
    [NSLayoutConstraint activateConstraints:self.wholeLayout];
    if (!LSLiquidGlassAvailable()) {
        panel.layer.shadowColor = UIColor.blackColor.CGColor;
        panel.layer.shadowOpacity = 0.2;
        panel.layer.shadowRadius = 12;
        panel.layer.shadowOffset = CGSizeMake(0, 4);
    }
    [self.view addSubview:panel];
    self.panel = panel;

    UIPanGestureRecognizer *move = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(moved:)];
    move.delegate = self;
    [panel addGestureRecognizer:move];

    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(refresh) name:LSSteeringDidChangeNotification object:nil];
    [self refresh];
}

- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }

- (void)stickWillAppear {
    [self setSmall:NO animated:NO];
    [self refresh];
    [self shrinkLater];
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
    self.panel.alpha = 0;
    if (LSMapAnimationsEnabled()) self.panel.transform = CGAffineTransformMakeScale(0.9, 0.9);
    LSAnimateBouncy(^{
        self.panel.alpha = 1;
        self.panel.transform = CGAffineTransformIdentity;
    }, nil);
    if (UIAccessibilityIsVoiceOverRunning()) UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, self.pad);
}

#pragma mark - Out of the way of a game controller

- (void)buildSmallButton {
    UIButtonConfiguration *config = UIButtonConfiguration.plainButtonConfiguration;
    config.baseForegroundColor = UIColor.labelColor;
    config.imagePadding = 6;
    config.contentInsets = NSDirectionalEdgeInsetsMake(0, 14, 0, 14);
    config.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleSubheadline scale:UIImageSymbolScaleMedium];
    config.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = LSNumberFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, 22);
        return result;
    };
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    LSCapSymbol(button);
    button.configuration = config;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.alpha = 0;
    button.hidden = YES;
    button.accessibilityHint = @"Shows the joystick.";
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [button addTarget:self action:@selector(smallTapped) forControlEvents:UIControlEventTouchUpInside];
    self.smallButton = button;
}

- (void)smallTapped {
    LSHapticSelection();
    [self setSmall:NO animated:YES];
    [self shrinkLater];
}

// Each touch starts the time over. Without a controller the panel stays: it is the joystick.
- (void)shrinkLater {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(shrink) object:nil];
    if (self.hasController && !self.small) [self performSelector:@selector(shrink) withObject:nil afterDelay:kLSStickShrinkAfter inModes:@[NSRunLoopCommonModes]];
}

- (void)shrink {
    if (!self.hasController || self.small || UIAccessibilityIsVoiceOverRunning()) return;
    BOOL menu = NO;
    for (UIView *view in self.view.subviews) menu = menu || [view isKindOfClass:LSMenuCatcher.class];
    if (menu || self.dragging || self.pad.isTracking) { [self shrinkLater]; return; }
    [self setSmall:YES animated:YES];
}

- (void)setSmall:(BOOL)small animated:(BOOL)animated {
    if (self.small == small) return;
    self.small = small;
    [NSLayoutConstraint deactivateConstraints:small ? self.wholeLayout : self.smallLayout];
    [NSLayoutConstraint activateConstraints:small ? self.smallLayout : self.wholeLayout];
    self.smallButton.hidden = self.content.hidden = NO;
    dispatch_block_t change = ^{
        self.content.alpha = small ? 0 : 1;
        self.smallButton.alpha = small ? 1 : 0;
        LSSetCornerRadius(self.glass, small ? 22 : LSRadiusM);
        [self.ground setNeedsLayout];
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
    };
    // Hidden once it is out of sight, so it takes no touches and VoiceOver passes it by.
    dispatch_block_t done = ^{
        self.content.hidden = self.small;
        self.smallButton.hidden = !self.small;
    };
    if (animated) LSAnimate(change, done);
    else { change(); done(); }
}

#pragma mark - What it shows

static NSString *LSStickSymbol(double kmh) {
    switch (LSTransportModeForKmh(kmh)) {
        case LSTransportModeWalking: return @"figure.walk";
        case LSTransportModeJogging:
        case LSTransportModeRunning: return @"figure.run";
        case LSTransportModeCycling: return @"bicycle";
        case LSTransportModeDriving: return @"car.fill";
        case LSTransportModeCustom: break;
    }
    return kmh <= 7 ? @"figure.walk" : (kmh <= 14 ? @"figure.run" : (kmh <= 25 ? @"bicycle" : @"car.fill"));
}

- (void)refresh {
    if (!self.isViewLoaded) return;
    LSSteering *steering = LSSteering.shared;
    double kmh = steering.speedKmh;
    NSString *speed = LSSpeedText(kmh);
    UIButtonConfiguration *config = self.speedButton.configuration;
    if (![config.title isEqualToString:speed]) {
        config.title = speed;
        config.image = [UIImage systemImageNamed:LSStickSymbol(kmh)];
        config.imagePadding = 6;
        config.contentInsets = NSDirectionalEdgeInsetsMake(0, 6, 0, 0);
        config.titleLineBreakMode = NSLineBreakByTruncatingTail;
        UIFont *font = LSNumberFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, 18);
        void (^use)(UIFont *) = ^(UIFont *size) {
            config.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
                NSMutableDictionary *result = [attributes mutableCopy];
                result[NSFontAttributeName] = size;
                return result;
            };
            self.speedButton.configuration = config;
        };
        use(font);
        // There is little room beside the close button: "500 km/h" or a wide symbol gets smaller text.
        CGFloat over = self.speedButton.intrinsicContentSize.width - (kLSPadSize - 44), width = [speed sizeWithAttributes:@{NSFontAttributeName: font}].width;
        if (over > 0 && width > 0) use([font fontWithSize:floor(font.pointSize * MAX(0.65, (width - over - 1) / width) * 2) / 2]);
        self.speedButton.accessibilityValue = LSSpokenSpeed(kmh);
    }
    BOOL ready = steering.isReady, controller = ready && steering.controllerName != nil;
    if (controller != self.hasController) {
        self.hasController = controller;
        if (!controller) [self setSmall:NO animated:self.view.window != nil];
        [self shrinkLater];
    }
    [self refreshSmallButton];
    if (self.pad.enabled != ready) self.pad.enabled = ready;
    self.pad.knob.backgroundColor = !ready ? UIColor.systemGray3Color : (steering.isMoving ? LSFillColor(LSSuccessColor()) : LSFillColor(LSAccentColor()));
    // A finger on it moves the knob itself.
    if (!self.pad.isTracking) [self.pad showEast:steering.east north:steering.north animated:steering.east == 0 && steering.north == 0];
    NSString *text, *spoken;
    if (steering.problem) text = spoken = steering.problem;
    else if (!ready) text = spoken = @"Finding your real location…";
    else if (steering.isMoving) {
        text = [NSString stringWithFormat:@"%@\n%@", LSSpeedText(steering.currentKmh), steering.direction];
        spoken = [NSString stringWithFormat:@"%@, %@", steering.direction, LSSpokenSpeed(steering.currentKmh)];
    } else {
        text = steering.controllerName ? [NSString stringWithFormat:@"Holding\n%@", steering.controllerName] : @"Holding\nUp is north";
        spoken = @"Holding";
    }
    if (![self.status.text isEqualToString:text]) {
        BOOL small = steering.problem == nil;
        self.status.numberOfLines = small ? 2 : 0;   // A controller can have a long name.
        self.status.font = small ? LSNumberFont(UIFontTextStyleFootnote, UIFontWeightMedium, 16) : LSFont(UIFontTextStyleFootnote, UIFontWeightRegular, 18);
        self.status.textColor = steering.problem ? UIColor.labelColor : UIColor.secondaryLabelColor;
        self.status.text = text;
        [self.view setNeedsLayout];
    }
    self.pad.accessibilityValue = spoken;
    BOOL keeps = steering.keepsGoing;
    if (self.keepButton.isSelected != keeps || !self.pad.accessibilityCustomActions) {
        self.keepButton.selected = keeps;
        UIButtonConfiguration *lock = self.keepButton.configuration;
        lock.image = [UIImage systemImageNamed:keeps ? @"lock.fill" : @"lock.open"];
        lock.baseForegroundColor = keeps ? LSAccentTextColor() : UIColor.labelColor;
        self.keepButton.configuration = lock;
    }
    self.keepButton.hidden = !ready;
    if (!self.pad.accessibilityCustomActions) self.pad.accessibilityCustomActions = [self padActions];
    if (steering.problem && steering.isOpen && !self.announcedReady) LSAnnounce(steering.problem);
    self.announcedReady = steering.problem != nil;
}

// The speed the controller's shoulder buttons set, with a lock while it goes on by itself.
- (void)refreshSmallButton {
    LSSteering *steering = LSSteering.shared;
    double kmh = steering.speedKmh;
    NSString *title = LSSpeedText(kmh), *symbol = steering.keepsGoing ? @"lock.fill" : LSStickSymbol(kmh);
    UIColor *color = steering.isMoving ? LSSuccessColor() : LSAccentTextColor();
    NSString *key = [NSString stringWithFormat:@"%@|%@|%d", title, symbol, steering.isMoving];
    if ([key isEqualToString:self.smallKey]) return;
    self.smallKey = key;
    UIButtonConfiguration *config = self.smallButton.configuration;
    BOOL stepped = config.title.length && ![config.title isEqualToString:title];
    config.title = title;
    config.image = [UIImage systemImageNamed:symbol];
    config.imageColorTransformer = ^UIColor *(__unused UIColor *base) { return color; };
    self.smallButton.configuration = config;
    self.smallButton.accessibilityLabel = [NSString stringWithFormat:@"Joystick, %@", LSSpokenSpeed(kmh)];
    if (!self.small) return;
    [self.view setNeedsLayout];
    if (stepped) LSBump(self.smallButton);
}

- (NSArray<UIAccessibilityCustomAction *> *)padActions {
    NSMutableArray<UIAccessibilityCustomAction *> *actions = [NSMutableArray array];
    NSArray<NSArray *> *ways = @[@[@"Stop", @0, @0], @[@"Go north", @0, @1], @[@"Go northeast", @(M_SQRT1_2), @(M_SQRT1_2)], @[@"Go east", @1, @0], @[@"Go southeast", @(M_SQRT1_2), @(-M_SQRT1_2)],
                                 @[@"Go south", @0, @-1], @[@"Go southwest", @(-M_SQRT1_2), @(-M_SQRT1_2)], @[@"Go west", @-1, @0], @[@"Go northwest", @(-M_SQRT1_2), @(M_SQRT1_2)]];
    for (NSArray *way in ways) {
        [actions addObject:[[UIAccessibilityCustomAction alloc] initWithName:way[0] actionHandler:^BOOL(__unused UIAccessibilityCustomAction *action) {
            if (!LSSteering.shared.isReady) return NO;
            [LSSteering.shared keepGoingEast:[way[1] doubleValue] north:[way[2] doubleValue]];
            LSHapticSelection();
            return YES;
        }]];
    }
    return actions;
}

- (NSArray<UIMenuElement *> *)speedItems {
    __weak typeof(self) weakSelf = self;
    double current = LSSteering.shared.speedKmh;
    NSArray<NSArray *> *presets = @[@[@"Walk", @(LSTransportModeWalking)], @[@"Jog", @(LSTransportModeJogging)], @[@"Run", @(LSTransportModeRunning)], @[@"Bike", @(LSTransportModeCycling)], @[@"Drive", @(LSTransportModeDriving)]];
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
    for (NSArray *preset in presets) {
        double kmh = LSPresetSpeedKmh((LSTransportMode)[preset[1] integerValue]);
        UIAction *action = [UIAction actionWithTitle:preset[0] image:[UIImage systemImageNamed:LSStickSymbol(kmh)] identifier:nil handler:^(__unused UIAction *item) {
            LSSteering.shared.speedKmh = kmh;
            LSHapticSelection();
        }];
        action.subtitle = LSSpeedText(kmh);
        action.state = fabs(current - kmh) < 0.01 ? UIMenuElementStateOn : UIMenuElementStateOff;
        [items addObject:action];
    }
    UIAction *slower = [UIAction actionWithTitle:@"Slower" image:[UIImage systemImageNamed:@"tortoise.fill"] identifier:nil handler:^(__unused UIAction *item) { [weakSelf step:-1]; }];
    UIAction *faster = [UIAction actionWithTitle:@"Faster" image:[UIImage systemImageNamed:@"hare.fill"] identifier:nil handler:^(__unused UIAction *item) { [weakSelf step:1]; }];
    slower.attributes = faster.attributes = UIMenuElementAttributesKeepsMenuPresented;
    UIMenu *steps = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[slower, faster]];
    steps.preferredElementSize = UIMenuElementSizeMedium;
    return @[[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline | UIMenuOptionsSingleSelection children:items], steps];
}

- (void)step:(NSInteger)direction {
    if ([LSSteering.shared stepSpeed:direction]) LSHapticSelection();
    else LSHapticWarning();
}

- (void)keepTapped {
    LSSteering *steering = LSSteering.shared;
    steering.keepsGoing = !steering.keepsGoing;
    LSHapticSelection();
    LSAnnounce(steering.keepsGoing ? @"Keeps going" : @"Stops when you let go");
}

- (void)closeTapped {
    [LSSteering.shared close];
    LSHapticSelection();
    LSAnnounce(@"Joystick closed. Holding location");
}

#pragma mark - Where it is

- (CGRect)allowed {
    CGRect safe = CGRectInset(UIEdgeInsetsInsetRect(self.view.bounds, self.view.safeAreaInsets), 8, 8);
    CGSize size = self.panel.bounds.size;
    return CGRectMake(CGRectGetMinX(safe) + size.width / 2, CGRectGetMinY(safe) + size.height / 2, MAX(0, safe.size.width - size.width), MAX(0, safe.size.height - size.height));
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGSize fit = self.small ? [self.panel systemLayoutSizeFittingSize:UILayoutFittingCompressedSize]
        : [self.panel systemLayoutSizeFittingSize:CGSizeMake(kLSPanelWidth, 0) withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    self.panel.bounds = CGRectMake(0, 0, self.small ? ceil(fit.width) : kLSPanelWidth, ceil(fit.height));
    if (self.dragging) return;
    CGRect allowed = [self allowed];
    id x = [LSStickDefaults() objectForKey:kLSStickXKey], y = [LSStickDefaults() objectForKey:kLSStickYKey];
    // At first by the left thumb, clear of a tab bar.
    double across = [x isKindOfClass:NSNumber.class] ? [x doubleValue] : 0, down = [y isKindOfClass:NSNumber.class] ? [y doubleValue] : 0.88;
    if (!isfinite(across) || !isfinite(down)) { across = 0; down = 0.88; }
    self.panel.center = CGPointMake(CGRectGetMinX(allowed) + allowed.size.width * MAX(0, MIN(1, across)), CGRectGetMinY(allowed) + allowed.size.height * MAX(0, MIN(1, down)));
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    (void)recognizer;
    return ![touch.view isDescendantOfView:self.pad];
}

- (void)moved:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan) {
        self.dragging = YES;
        self.dragOrigin = self.panel.center;
        LSHapticImpact(UIImpactFeedbackStyleLight);
    }
    CGPoint shift = [pan translationInView:self.view];
    CGRect allowed = [self allowed];
    CGPoint center = CGPointMake(MAX(CGRectGetMinX(allowed), MIN(CGRectGetMaxX(allowed), self.dragOrigin.x + shift.x)),
                                 MAX(CGRectGetMinY(allowed), MIN(CGRectGetMaxY(allowed), self.dragOrigin.y + shift.y)));
    self.panel.center = center;
    if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled || pan.state == UIGestureRecognizerStateFailed) {
        self.dragging = NO;
        [LSStickDefaults() setDouble:allowed.size.width > 0 ? (center.x - CGRectGetMinX(allowed)) / allowed.size.width : 0 forKey:kLSStickXKey];
        [LSStickDefaults() setDouble:allowed.size.height > 0 ? (center.y - CGRectGetMinY(allowed)) / allowed.size.height : 0 forKey:kLSStickYKey];
        LSHapticImpact(UIImpactFeedbackStyleSoft);
    }
}
@end
