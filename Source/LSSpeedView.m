#import "LSSpeedView.h"
#import "LSSpeed.h"
#import "LSUI.h"
#import "LSUnits.h"

static NSString *const kLSNotchNames[LSSpeedNotchCount] = {@"Walk", @"Jog", @"Run", @"Bike", @"Drive"};
static NSString *const kLSNotchSymbols[LSSpeedNotchCount] = {@"figure.walk", @"figure.walk.motion", @"figure.run", @"bicycle", @"car.fill"};

// Swiping up or down with VoiceOver goes through the same steps as Slower and Faster, and never past
// a preset.
@interface LSSpeedSlider : UISlider
@property (nonatomic) double kmh;
@property (nonatomic, copy, nullable) void (^stepped)(double kmh);
@property (nonatomic, copy, nullable) NSString *spoken;
@end
@implementation LSSpeedSlider
- (void)stepBy:(int)direction {
    double next = LSNextSpeedKmh(self.kmh, direction, LSUsesMiles());
    for (int i = 0; i < LSSpeedNotchCount; i++) {
        double preset = LSSpeedOfNotch(direction > 0 ? i : LSSpeedNotchCount - 1 - i);
        if (direction > 0 ? preset > self.kmh + 0.01 && preset < next : preset < self.kmh - 0.01 && preset > next) { next = preset; break; }
    }
    if (self.stepped && fabs(next - self.kmh) > 0.001) self.stepped(next);
}
- (void)accessibilityIncrement { [self stepBy:1]; }
- (void)accessibilityDecrement { [self stepBy:-1]; }
- (NSString *)accessibilityValue { return self.spoken ?: LSSpokenSpeed(self.kmh); }
@end

// A preset under the slider: a mark, the speed and the name. A tap goes there.
@interface LSSpeedNotchControl : UIControl
@property (nonatomic, strong) UIView *mark;
@property (nonatomic, strong) UILabel *value, *name;
@end
@implementation LSSpeedNotchControl
- (instancetype)initWithName:(NSString *)name symbol:(NSString *)symbol {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _mark = [[UIView alloc] init];
    _mark.layer.cornerRadius = 1;
    _value = [[UILabel alloc] init];
    _name = [[UILabel alloc] init];
    _name.text = name;
    for (UIView *view in @[_mark, _value, _name]) { view.userInteractionEnabled = NO; [self addSubview:view]; }
    for (UILabel *label in @[_value, _name]) label.textAlignment = NSTextAlignmentCenter;
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = name;
    // The names have to stay side by side, so they grow little; holding one shows it large.
    self.showsLargeContentViewer = YES;
    self.largeContentTitle = name;
    self.largeContentImage = [UIImage systemImageNamed:symbol];
    [self addInteraction:[[UILargeContentViewerInteraction alloc] init]];
    LSAddPressFeedback(self);
    [self updateFonts];
    [self updateColors];
    return self;
}
- (void)updateFonts {
    _value.font = LSNumberFont(UIFontTextStyleCaption1, UIFontWeightSemibold, 15);
    _name.font = LSFont(UIFontTextStyleCaption1, self.selected ? UIFontWeightSemibold : UIFontWeightRegular, 14);
}
- (void)updateColors {
    _mark.backgroundColor = self.selected ? LSAccentColor() : UIColor.tertiaryLabelColor;
    _value.textColor = self.selected ? UIColor.labelColor : UIColor.secondaryLabelColor;
    _name.textColor = _value.textColor;
}
- (void)setSelected:(BOOL)selected {
    if (selected == self.selected) return;
    [super setSelected:selected];
    [self updateFonts];
    [self updateColors];
    [self setNeedsLayout];
}
- (UIAccessibilityTraits)accessibilityTraits { return UIAccessibilityTraitButton | (self.selected ? UIAccessibilityTraitSelected : 0); }
- (CGFloat)wantedHeight { return ceil(10 + _value.font.lineHeight + _name.font.lineHeight + 4); }
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width, y = 10;
    _mark.frame = CGRectMake(floor(width / 2) - 1, 0, 2, 7);
    for (UILabel *label in @[_value, _name]) {
        // Wider than its place if need be: "Limits" beside an empty stretch of the slider.
        CGFloat own = MAX(width, ceil([label sizeThatFits:CGSizeMake(200, 40)].width));
        label.frame = CGRectMake((width - own) / 2, y, own, ceil(label.font.lineHeight));
        y += ceil(label.font.lineHeight);
    }
}
@end

@interface LSSpeedView () <UITextFieldDelegate, UIGestureRecognizerDelegate>
@end
@implementation LSSpeedView {
    UITextField *_field;
    UILabel *_unit, *_mode, *_error;
    LSSpeedSlider *_slider;
    UIView *_track;
    NSArray<LSSpeedNotchControl *> *_notches;
    NSLayoutConstraint *_notchHeight;
    // What is in use, and what the thumb or the field is at.
    double _kmh, _live;
    NSString *_phrase, *_typedFrom, *_modeKey;
    BOOL _muted, _limits, _dragging, _typing;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    _kmh = _live = LSSpeedOfNotch(0);

    _field = [[UITextField alloc] init];
    _field.translatesAutoresizingMaskIntoConstraints = NO;
    _field.backgroundColor = UIColor.tertiarySystemFillColor;
    _field.layer.cornerRadius = LSRadiusS;
    _field.layer.cornerCurve = kCACornerCurveContinuous;
    _field.keyboardType = UIKeyboardTypeDecimalPad;
    _field.autocorrectionType = UITextAutocorrectionTypeNo;
    _field.returnKeyType = UIReturnKeyDone; // A hardware keyboard has one.
    _field.adjustsFontSizeToFitWidth = YES;
    _field.minimumFontSize = 15;
    _field.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 14, 44)];
    _field.leftViewMode = UITextFieldViewModeAlways;
    _field.rightView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 14, 44)];
    _field.rightViewMode = UITextFieldViewModeAlways;
    _field.delegate = self;
    _field.accessibilityLabel = @"Speed";
    [_field addTarget:self action:@selector(typed) forControlEvents:UIControlEventEditingChanged];
    LSInstallNumberToolbar(_field, self, @selector(doneTyping));
    [_field setContentHuggingPriority:UILayoutPriorityDefaultHigh + 1 forAxis:UILayoutConstraintAxisHorizontal];
    [NSLayoutConstraint activateConstraints:@[[_field.heightAnchor constraintGreaterThanOrEqualToConstant:50], [_field.widthAnchor constraintGreaterThanOrEqualToConstant:84]]];
    _unit = LSLabel(@"", UIFontTextStyleSubheadline);
    _unit.font = LSFont(UIFontTextStyleSubheadline, UIFontWeightMedium, 24);
    _unit.textColor = UIColor.secondaryLabelColor;
    _unit.isAccessibilityElement = NO;
    [_unit setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
    [_unit setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    _mode = LSLabel(@"", UIFontTextStyleSubheadline);
    _mode.numberOfLines = 1;
    _mode.adjustsFontSizeToFitWidth = YES;
    _mode.minimumScaleFactor = 0.7;
    _mode.isAccessibilityElement = NO; // The selected preset says it.
    _mode.textAlignment = NSTextAlignmentRight;
    UIView *spacer = [[UIView alloc] init];
    [spacer setContentHuggingPriority:1 forAxis:UILayoutConstraintAxisHorizontal];
    [spacer setContentCompressionResistancePriority:1 forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *top = LSRow(@[_field, _unit, spacer, _mode], 8);

    _slider = [[LSSpeedSlider alloc] init];
    _slider.translatesAutoresizingMaskIntoConstraints = NO;
    // Slow is on the left in every language: the notches are placed to match.
    _slider.semanticContentAttribute = UISemanticContentAttributeForceLeftToRight;
    _slider.accessibilityLabel = @"Speed";
    _slider.accessibilityHint = @"Swipe up or down to go faster or slower.";
    [_slider addTarget:self action:@selector(began) forControlEvents:UIControlEventTouchDown];
    [_slider addTarget:self action:@selector(slid) forControlEvents:UIControlEventValueChanged];
    [_slider addTarget:self action:@selector(released) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    __weak typeof(self) weakSelf = self;
    _slider.stepped = ^(double kmh) { [weakSelf use:kmh tapped:NO]; };
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(trackTapped:)];
    tap.delegate = self;
    [_slider addGestureRecognizer:tap];
    NSMutableArray<LSSpeedNotchControl *> *notches = [NSMutableArray array];
    UIView *track = [[UIView alloc] init];
    track.translatesAutoresizingMaskIntoConstraints = NO;
    for (int i = 0; i < LSSpeedNotchCount; i++) {
        LSSpeedNotchControl *notch = [[LSSpeedNotchControl alloc] initWithName:kLSNotchNames[i] symbol:kLSNotchSymbols[i]];
        notch.tag = i;
        [notch addTarget:self action:@selector(notchTapped:) forControlEvents:UIControlEventTouchUpInside];
        [track addSubview:notch];
        [notches addObject:notch];
    }
    _notches = notches;
    _track = track;
    [track addSubview:_slider]; // Above the notches, whose touch area reaches up to it.
    _notchHeight = [track.heightAnchor constraintEqualToConstant:80];
    [NSLayoutConstraint activateConstraints:@[
        [_slider.topAnchor constraintEqualToAnchor:track.topAnchor],
        [_slider.leadingAnchor constraintEqualToAnchor:track.leadingAnchor],
        [_slider.trailingAnchor constraintEqualToAnchor:track.trailingAnchor],
        [_slider.heightAnchor constraintEqualToConstant:44],
        _notchHeight
    ]];
    _error = LSLabel(@"", UIFontTextStyleFootnote);
    _error.textColor = LSErrorColor();
    _error.hidden = YES;
    UIStackView *stack = LSStack(@[top, _error, track], 4);
    [self addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:self.topAnchor], [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor], [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor]
    ]];
    [self updateFonts];
    [self render];
    return self;
}

- (BOOL)typing { return _typing; }

#pragma mark - Showing

- (void)showSpeed:(double)kmh phrase:(NSString *)phrase muted:(BOOL)muted driveFollowsLimits:(BOOL)limits {
    if (fabs(kmh - _kmh) > 0.001 || muted != _muted) [self showError:nil];
    _kmh = kmh;
    _phrase = [phrase copy];
    _muted = muted;
    _limits = limits;
    // Under a finger or a cursor it shows what is being chosen.
    if (!_dragging && !_typing) _live = kmh;
    [self render];
}

- (void)render {
    BOOL chosen = _dragging || _typing, muted = _muted && !chosen;
    int notch = muted ? -1 : LSSpeedNotch(_live);
    // Drive has no one speed while it keeps to the limits.
    NSString *phrase = !chosen ? _phrase : (_dragging && _limits && notch == LSSpeedNotchCount - 1 ? @"Speed limits" : nil);
    if (!_typing) {
        _field.font = phrase ? LSRoundedFont(UIFontTextStyleTitle3, UIFontWeightSemibold, 30) : LSNumberFont(UIFontTextStyleTitle1, UIFontWeightSemibold, 40);
        NSString *text = phrase ?: LSSpeedNumber(_live);
        if (![_field.text isEqualToString:text]) { _field.text = text; [_field invalidateIntrinsicContentSize]; }
    }
    _unit.text = LSSpeedUnit();
    BOOL unit = phrase == nil;
    if (_unit.hidden == unit) _unit.hidden = !unit;
    _field.accessibilityValue = _typing ? nil : (phrase ?: LSSpokenSpeed(_live));
    _field.accessibilityHint = [NSString stringWithFormat:@"Enter any speed from %@.", LSSpeedRangeText()];
    if (_mode.hidden != muted) _mode.hidden = muted;
    [self renderMode:notch];
    float position = (float)LSSpeedPosition(_live);
    if (!_dragging && fabsf(_slider.value - position) > 0.0001) [_slider setValue:position animated:self.window && LSMapAnimationsEnabled()];
    _slider.kmh = _live;
    _slider.spoken = phrase;
    _slider.minimumTrackTintColor = muted ? UIColor.tertiaryLabelColor : LSAccentColor();
    for (LSSpeedNotchControl *control in _notches) {
        double kmh = LSSpeedOfNotch((int)control.tag);
        BOOL limits = _limits && control.tag == LSSpeedNotchCount - 1;
        NSString *value = limits ? @"Limits" : LSSpeedNumber(kmh);
        if (![control.value.text isEqualToString:value]) { control.value.text = value; [control setNeedsLayout]; }
        control.selected = control.tag == notch;
        control.accessibilityValue = limits ? @"at the speed limits" : LSSpokenSpeed(kmh);
        control.largeContentTitle = [NSString stringWithFormat:@"%@, %@", kLSNotchNames[control.tag], limits ? @"speed limits" : LSSpeedText(kmh)];
    }
}

- (void)renderMode:(int)notch {
    NSString *name = notch >= 0 ? kLSNotchNames[notch] : @"Custom";
    NSString *key = [NSString stringWithFormat:@"%@|%@", name, self.traitCollection.preferredContentSizeCategory];
    if ([_modeKey isEqualToString:key]) return;
    _modeKey = key;
    UIFont *font = LSFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, 24);
    NSDictionary *style = @{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.secondaryLabelColor};
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] init];
    if (notch >= 0) {
        UIImage *image = [[UIImage systemImageNamed:kLSNotchSymbols[notch] withConfiguration:[UIImageSymbolConfiguration configurationWithFont:font]] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        [text appendAttributedString:[NSAttributedString attributedStringWithAttachment:[NSTextAttachment textAttachmentWithImage:image]]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"\u00A0"]];
    }
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:name]];
    [text addAttributes:style range:NSMakeRange(0, text.length)];
    _mode.attributedText = text;
}

- (void)updateFonts {
    for (LSSpeedNotchControl *notch in _notches) { [notch updateFonts]; [notch setNeedsLayout]; }
    _notchHeight.constant = 34 + MAX(40, _notches.firstObject.wantedHeight);
    [self setNeedsLayout];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if ([previous.preferredContentSizeCategory isEqualToString:self.traitCollection.preferredContentSizeCategory]) return;
    [self updateFonts];
    [self render];
}

// The middle of the thumb for a position from 0 to 1.
- (CGFloat)thumbAt:(double)position {
    CGRect bounds = _slider.bounds, track = [_slider trackRectForBounds:bounds];
    return CGRectGetMidX([_slider thumbRectForBounds:bounds trackRect:track value:(float)position]);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [_track layoutIfNeeded];
    if (_slider.bounds.size.width < 1) return;
    CGFloat height = _track.bounds.size.height - 34;
    CGFloat before = [self thumbAt:LSSpeedPosition(LSSpeedOfNotch(0))] - [self thumbAt:LSSpeedPosition(LSSpeedOfNotch(1))];
    for (LSSpeedNotchControl *notch in _notches) {
        CGFloat x = [self thumbAt:LSSpeedPosition(LSSpeedOfNotch((int)notch.tag))];
        CGFloat width = MIN(56, fabs(before));
        // Not through frame: pressing one shrinks it.
        notch.bounds = CGRectMake(0, 0, width, height);
        notch.center = CGPointMake(x, 34 + height / 2);
    }
}

// The slider covers the marks' upper part; a touch below its thumb is meant for the preset.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit != _slider) return hit;
    CGPoint inside = [self convertPoint:point toView:_track];
    if (inside.y < 38) return hit;
    for (LSSpeedNotchControl *notch in _notches) if (CGRectContainsPoint(notch.frame, inside)) return notch;
    return hit;
}

#pragma mark - Choosing

- (void)use:(double)kmh tapped:(BOOL)tapped {
    _live = kmh;
    [self showError:nil];
    if (self.chosen) self.chosen(kmh, tapped);
    // Whether it was taken or not, it now shows what is in use.
    _live = _kmh;
    [self render];
}

- (void)began {
    [_field resignFirstResponder];
    _dragging = YES;
    _live = _kmh;
    LSHapticPrepare();
    [self showError:nil];
    [self render];
}

- (void)slid {
    if (!_dragging) return;
    double kmh = LSSpeedAtPosition(_slider.value, LSUsesMiles());
    if (LSSpeedMeetsNotch(_live, kmh)) LSHapticSelection();
    // A notch holds the value, not the thumb: moved by its own slider's code, a slow thumb would never
    // get off it again. It settles on the notch when it is let go.
    if (fabs(kmh - _live) < 0.001) return;
    _live = kmh;
    [self render];
    if (self.previewed) self.previewed(kmh);
}

- (void)released {
    if (!_dragging) return;
    _dragging = NO;
    double kmh = _live;
    if (fabs(kmh - _kmh) < 0.001) { [self render]; if (self.settled) self.settled(); return; } // Back where it was.
    [self use:kmh tapped:NO];
}

- (void)notchTapped:(LSSpeedNotchControl *)notch {
    [_field resignFirstResponder];
    LSHapticSelection();
    [self use:LSSpeedOfNotch((int)notch.tag) tapped:YES];
}

// Only close to a preset. A stray tap on the empty right end would mean 500 km/h.
- (void)trackTapped:(UITapGestureRecognizer *)tap {
    CGFloat x = [tap locationInView:_slider].x;
    for (LSSpeedNotchControl *notch in _notches) if (fabs(notch.center.x - x) <= 20) { [self notchTapped:notch]; return; }
}

// The thumb itself is dragged, not tapped.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    return fabs([touch locationInView:_slider].x - [self thumbAt:_slider.value]) > 24;
}

#pragma mark - Typing

- (void)textFieldDidBeginEditing:(UITextField *)field {
    _typing = YES;
    _live = _kmh;
    _field.font = LSNumberFont(UIFontTextStyleTitle1, UIFontWeightSemibold, 40);
    _field.text = _typedFrom = LSSpeedFieldText(_kmh);
    [self showError:nil];
    [self render];
    if (self.typingChanged) self.typingChanged();
    dispatch_async(dispatch_get_main_queue(), ^{ if (field.isFirstResponder) [field selectAll:nil]; });
}

- (BOOL)textFieldShouldReturn:(UITextField *)field { [field resignFirstResponder]; return NO; }
- (void)doneTyping { [_field resignFirstResponder]; }

- (nullable NSNumber *)typedSpeed {
    NSNumber *number = LSParseDecimal(_field.text, NSLocale.currentLocale);
    return number && LSTypedSpeedIsValid(number.doubleValue) ? @(LSKmhFromTypedSpeed(number.doubleValue)) : nil;
}

- (void)typed {
    [_field invalidateIntrinsicContentSize];
    NSNumber *kmh = [self typedSpeed];
    if (!kmh) return;
    _live = kmh.doubleValue;
    [self render];
    if (self.previewed) self.previewed(_live);
}

- (void)textFieldDidEndEditing:(UITextField *)field {
    (void)field;
    // The field shows a rounded speed. Left as it is, the speed stays exactly what it was.
    BOOL changed = ![_field.text isEqualToString:_typedFrom];
    NSNumber *kmh = [self typedSpeed];
    _typing = NO;
    _live = _kmh;
    if (self.typingChanged) self.typingChanged();
    if (!changed) { [self render]; if (self.settled) self.settled(); return; }
    if (kmh) { [self use:kmh.doubleValue tapped:NO]; return; }
    [self render];
    if (self.settled) self.settled();
    [self showError:[NSString stringWithFormat:@"Not applied. Enter a speed from %@.", LSSpeedRangeText()]];
    LSHapticWarning();
    LSAnnounce(_error.text);
}

- (void)showError:(nullable NSString *)text {
    if (text) _error.text = text;
    if (_error.hidden != (text == nil)) LSSetHidden(_error, text == nil, self.window != nil);
}
@end
