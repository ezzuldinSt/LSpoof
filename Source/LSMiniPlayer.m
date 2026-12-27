#import "LSMiniPlayer.h"
#import "LSRoads.h"
#import "LSUI.h"
#import "LSUnits.h"
#import "SessionController.h"

static const CGFloat kLSPlayerButton = 40;

static void LSPlayerSetText(UILabel *label, NSString *text) { if (![label.text isEqualToString:text]) label.text = text; }

// In the words the picker and the button's menu use.
static NSString *LSPlayerDetail(BOOL narrow) {
    LSRouteSimulator *engine = LSRouteSimulator.shared;
    double wait = NAN, rest = engine.remainingTimeEstimate;
    BOOL heldUp = NO;
    NSString *state = LSPlaybackState(engine, NULL, &heldUp, &wait);
    if (isfinite(wait)) return [NSString stringWithFormat:@"%@ · %@", state, LSCountdownText(wait)];
    // On the narrowest screens the time and the speed only fit without the word.
    NSString *left = isfinite(rest) ? [LSTimeLeftText(rest, NO) stringByAppendingString:narrow && !heldUp ? @"" : @" left"]
                                    : [NSString stringWithFormat:@"%@ to go", LSDistanceText(MAX(0, engine.totalDistance - engine.distanceCovered), NO)];
    if (heldUp) return [NSString stringWithFormat:@"%@ · %@", state, left];
    // On the street the name and the numbers say it; in a garage or a drive-thru it is worth a word.
    NSString *speed = LSSpeedText(engine.currentSpeed * 3.6);
    return [NSString stringWithFormat:@"%@ · %@", LSVisitState(engine) ?: left, speed];
}

@implementation LSMiniPlayer {
    UIView *_ground; // Behind the glass, so the app does not shine through the words.
    UIVisualEffectView *_glass;
    UIVisualEffect *_effect;
    UIView *_content; // As wide as the open bar: the glass uncovers it as it grows.
    UIControl *_bar;
    UILabel *_title, *_detail;
    UIStackView *_text;
    UIButton *_slower, *_play, *_faster;
    NSLayoutConstraint *_left, *_right;
    CGRect _button; // In the bar's own coordinates.
    BOOL _onRight, _arrived, _paused;
    NSUInteger _generation, _wordsGeneration;
    BOOL _words;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.hidden = YES;
    self.layer.shadowColor = UIColor.blackColor.CGColor;
    self.layer.shadowOffset = CGSizeMake(0, 4);
    self.layer.shadowRadius = 10;
    self.layer.shadowOpacity = 0;
    _ground = [[UIView alloc] init];
    _ground.backgroundColor = UIColor.systemBackgroundColor;
    LSSetCornerRadius(_ground, 28);
    _ground.userInteractionEnabled = NO;
    [self addSubview:_ground];
    _glass = LSGlassView(28, NO);
    _glass.translatesAutoresizingMaskIntoConstraints = YES;
    _effect = _glass.effect;
    [self addSubview:_glass];
    _content = [[UIView alloc] init];
    [_glass.contentView addSubview:_content];

    _bar = [[UIControl alloc] initWithFrame:CGRectZero];
    _bar.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _bar.isAccessibilityElement = YES;
    _bar.accessibilityTraits = UIAccessibilityTraitButton | UIAccessibilityTraitUpdatesFrequently;
    _bar.accessibilityHint = @"Opens LSpoof.";
    [_bar addTarget:self action:@selector(barTapped) forControlEvents:UIControlEventTouchUpInside];
    [_bar addTarget:self action:@selector(barPressed) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
    [_bar addTarget:self action:@selector(barReleased) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
    [_content addSubview:_bar];

    // The bar is as high as the button, so its text stops growing where two lines fill it.
    _title = LSLabel(@"", UIFontTextStyleSubheadline);
    _title.font = LSFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, 19);
    _detail = LSLabel(@"", UIFontTextStyleFootnote);
    _detail.font = LSNumberFont(UIFontTextStyleFootnote, UIFontWeightMedium, 17);
    _detail.textColor = [UIColor.labelColor colorWithAlphaComponent:0.75];
    for (UILabel *label in @[_title, _detail]) {
        label.numberOfLines = 1;
        label.adjustsFontSizeToFitWidth = YES;
        label.minimumScaleFactor = 0.85;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        label.isAccessibilityElement = NO;
    }
    _text = LSStack(@[_title, _detail], 1);
    _text.userInteractionEnabled = NO;
    [_text setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    _slower = LSTransportButton(@"tortoise.fill", @"Slower", kLSPlayerButton, NO);
    _play = LSTransportButton(@"pause.fill", @"Pause route", kLSPlayerButton, YES);
    _faster = LSTransportButton(@"hare.fill", @"Faster", kLSPlayerButton, NO);
    [_slower addTarget:self action:@selector(slowerTapped) forControlEvents:UIControlEventTouchUpInside];
    [_play addTarget:self action:@selector(playTapped) forControlEvents:UIControlEventTouchUpInside];
    [_faster addTarget:self action:@selector(fasterTapped) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *row = LSRow(@[_text, _slower, _play, _faster], 6);
    row.alignment = UIStackViewAlignmentCenter;
    [row setCustomSpacing:10 afterView:_text];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [_content addSubview:row];
    _left = [row.leftAnchor constraintEqualToAnchor:_content.leftAnchor];
    _right = [row.rightAnchor constraintEqualToAnchor:_content.rightAnchor];
    // The content is as wide as the bar only once it opens.
    _right.priority = 999;
    [NSLayoutConstraint activateConstraints:@[_left, _right, [row.centerYAnchor constraintEqualToAnchor:_content.centerYAnchor]]];
    _content.accessibilityElements = @[_bar, _slower, _play, _faster];
    return self;
}

- (void)setExtent:(CGRect)frame shown:(BOOL)shown {
    _glass.frame = _ground.frame = frame;
    _glass.effect = shown ? _effect : nil;
    // The blur before Liquid Glass is dense enough by itself.
    _ground.alpha = !shown ? 0 : (LSLiquidGlassAvailable() ? 0.75 : 0);
}
- (NSArray<UIView *> *)parts { return _onRight ? @[_faster, _play, _slower, _text] : @[_text, _slower, _play, _faster]; }

#pragma mark - Opening and closing

- (void)openInFrame:(CGRect)frame button:(CGRect)button right:(BOOL)right {
    NSUInteger generation = ++_generation;
    (void)generation;
    BOOL again = _isShowing;
    _isOpen = _isShowing = YES;
    _arrived = _words = NO;
    [UIView performWithoutAnimation:^{
        self->_onRight = right;
        self.frame = frame;
        self->_button = CGRectOffset(button, -frame.origin.x, -frame.origin.y);
        CGFloat beside = button.size.width + 6;
        self->_left.constant = right ? 20 : beside + 2;
        self->_right.constant = right ? -beside : -8;
        if (!again) {
            // Laid out at full size, then the glass goes back to the button and leaves it in place.
            [self setExtent:self.bounds shown:YES];
            self->_content.autoresizingMask = UIViewAutoresizingNone;
            self->_content.frame = self.bounds;
            self->_content.autoresizingMask = right ? UIViewAutoresizingFlexibleLeftMargin : UIViewAutoresizingFlexibleRightMargin;
            self->_content.alpha = 1;
        }
        for (UIView *part in self.parts) part.hidden = NO;
        [self refresh];
        [self->_content layoutIfNeeded];
        if (!again) {
            CGFloat shift = right ? 18 : -18;
            BOOL motion = LSMapAnimationsEnabled();
            [self setExtent:motion ? self->_button : self.bounds shown:motion];
            for (UIView *part in self.parts) {
                part.alpha = 0;
                part.transform = motion ? CGAffineTransformMakeTranslation(shift, 0) : CGAffineTransformIdentity;
            }
        }
        self.hidden = NO;
        self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:28].CGPath;
    }];
    UIViewAnimationOptions options = UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction;
    BOOL motion = LSMapAnimationsEnabled();
    dispatch_block_t grow = ^{ [self setExtent:self.bounds shown:YES]; };
    if (motion) [UIView animateWithDuration:0.46 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.5 options:options animations:grow completion:nil];
    else [UIView animateWithDuration:0.2 delay:0 options:options animations:grow completion:nil];
    // What is next to the button comes first, as the glass reaches it.
    NSTimeInterval delay = motion ? 0.05 : 0;
    for (UIView *part in self.parts) {
        [UIView animateWithDuration:motion ? 0.36 : 0.2 delay:delay usingSpringWithDamping:0.86 initialSpringVelocity:0 options:options animations:^{
            part.alpha = 1;
            part.transform = CGAffineTransformIdentity;
        } completion:nil];
        if (motion) delay += 0.035;
    }
    // Liquid Glass has a depth of its own.
    if (!LSLiquidGlassAvailable()) [self fadeShadowTo:0.2 after:motion ? 0.16 : 0];
}

- (void)fadeShadowTo:(float)opacity after:(NSTimeInterval)delay {
    CALayer *layer = self.layer;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"shadowOpacity"];
    fade.fromValue = @((layer.presentationLayer ?: layer).shadowOpacity);
    fade.toValue = @(opacity);
    fade.duration = 0.2;
    fade.beginTime = CACurrentMediaTime() + delay;
    fade.fillMode = kCAFillModeBackwards;
    [layer addAnimation:fade forKey:@"shadow"];
    layer.shadowOpacity = opacity;
}

- (void)close {
    if (!_isOpen) return;
    _isOpen = NO;
    NSUInteger generation = ++_generation;
    if (self.layer.shadowOpacity > 0) [self fadeShadowTo:0 after:0];
    BOOL motion = LSMapAnimationsEnabled();
    UIViewAnimationOptions options = UIViewAnimationOptionBeginFromCurrentState;
    CGFloat shift = _onRight ? 18 : -18;
    [UIView animateWithDuration:0.14 delay:0 options:options animations:^{
        for (UIView *part in self.parts) {
            part.alpha = 0;
            if (motion) part.transform = CGAffineTransformMakeTranslation(shift, 0);
        }
    } completion:nil];
    void (^done)(BOOL) = ^(__unused BOOL finished) {
        // Opened again meanwhile, or gone with the button.
        if (generation != self->_generation) return;
        [self reset];
        if (self.closed) self.closed();
    };
    if (motion) [UIView animateWithDuration:0.34 delay:0.02 usingSpringWithDamping:0.95 initialSpringVelocity:0 options:options animations:^{ [self setExtent:self->_button shown:YES]; } completion:done];
    else [UIView animateWithDuration:0.2 delay:0 options:options animations:^{ [self setExtent:self.bounds shown:NO]; } completion:done];
}

- (void)vanish {
    _isOpen = _isShowing = NO;
    _generation++;
    [self setExtent:self.bounds shown:NO];
    _content.alpha = 0;
    [self.layer removeAnimationForKey:@"shadow"];
    self.layer.shadowOpacity = 0;
}

- (void)reset {
    _isOpen = _isShowing = NO;
    _generation++;
    self.hidden = YES;
    [self.layer removeAnimationForKey:@"shadow"];
    self.layer.shadowOpacity = 0;
}

#pragma mark - What it shows

- (void)refresh {
    if (!_isOpen || _arrived) return;
    LSRoute *route = LSSessionController.shared.retainedRoute;
    LSPlayerSetText(_title, route.destinationTitle ?: @"Route");
    BOOL paused = LSSessionController.shared.snapshot.mode == LSSessionModePaused;
    if (paused != _paused || !_play.tag) {
        _paused = paused;
        _words = NO;
        _play.tag = 1;
        UIButtonConfiguration *config = _play.configuration;
        config.image = [UIImage systemImageNamed:paused ? @"play.fill" : @"pause.fill"];
        _play.configuration = config;
        _play.accessibilityLabel = _play.largeContentTitle = paused ? @"Resume route" : @"Pause route";
    }
    if (!_words) LSPlayerSetText(_detail, LSPlayerDetail(self.bounds.size.width < 340));
    NSString *label = [NSString stringWithFormat:@"%@, %@", _title.text, _detail.text];
    if (![_bar.accessibilityLabel isEqualToString:label]) _bar.accessibilityLabel = label;
}

- (void)say:(NSString *)words {
    if (!_isOpen || _arrived) return;
    _words = YES;
    LSPlayerSetText(_detail, words);
    NSUInteger generation = ++_wordsGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (!self || generation != self->_wordsGeneration) return;
        self->_words = NO;
        [self refresh];
    });
}

- (void)showArrival {
    if (!_isOpen || _arrived) return;
    _arrived = YES;
    [UIView transitionWithView:_text duration:0.25 options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    animations:^{ self->_detail.text = @"Arrived"; } completion:nil];
    LSAnimate(^{ for (UIView *button in @[self->_slower, self->_play, self->_faster]) button.alpha = 0; }, nil);
}

#pragma mark - Touches

// The buttons are smaller than a fingertip; the bar's whole height and half the gaps belong to them.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || !_isOpen || ![self pointInside:point withEvent:event]) return nil;
    if (!_arrived) {
        for (UIButton *button in @[_slower, _play, _faster]) {
            if (CGRectContainsPoint(CGRectInset([self convertRect:button.bounds fromView:button], -3, -8), point)) return button;
        }
    }
    return _bar;
}
- (void)barPressed { [UIView animateWithDuration:0.1 animations:^{ self->_text.alpha = 0.5; }]; }
- (void)barReleased { if (_isOpen) [UIView animateWithDuration:0.25 animations:^{ self->_text.alpha = 1; }]; }
- (void)barTapped { if (self.tapped) self.tapped(); }
- (void)playTapped { if (self.toggled) self.toggled(); }
- (void)slowerTapped { if (self.stepped) self.stepped(-1); }
- (void)fasterTapped { if (self.stepped) self.stepped(1); }
@end
