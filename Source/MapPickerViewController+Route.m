#import "MapPickerViewController+Private.h"
#import "LSPlaceNames.h"
#import "PersistenceManager.h"
#import "LSMapLinks.h"
#import "LSTrackIO.h"
#import "LSRoads.h"
#import "LSUnits.h"
#import "LSSpeed.h"
#import "RouteMotion.h"
#import "RouteGeometry.h"
#import "LSLineArrows.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>

static const NSUInteger kLSMaximumStops = 10;
static const double kLSLongestTripMinutes = 30 * 24 * 60;
// The ends of the engine's steps for a recorded pace (LSSessionController nudgeSpeed:), so
// the slower and faster buttons can say when they cannot go further.
static const double kLSSlowestPace = 0.25, kLSFastestPace = 10;
// What a gate or barrier takes to open (#34).
static const double kLSGateWait = 60;
// What Undo calls a change of the playback speed.
static NSString *const kLSSpeedEdit = @"changed the speed";
static NSString *const kLSStoppedHint = @"Stopped part-way. Resume where it left off, or replay it from the start.";

#pragma mark - Formatting (reused: playback refreshes up to four times a second)

static NSString *LSDistance(double meters) { return LSDistanceText(meters, NO); }
static NSString *LSSpokenDistance(double meters) { return LSDistanceText(meters, YES); }
static NSString *LSDuration(double seconds) {
    return isfinite(seconds) && seconds < 60 ? @"under 1 min" : LSTimeLeftText(seconds, NO);
}
static NSString *LSClockTime(NSDate *date) {
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [[NSDateFormatter alloc] init];
        formatter.dateStyle = NSDateFormatterNoStyle;
        formatter.timeStyle = NSDateFormatterShortStyle;
    });
    return [formatter stringFromDate:date];
}
static NSString *LSPercentText(double fraction) {
    static NSNumberFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [[NSNumberFormatter alloc] init];
        formatter.numberStyle = NSNumberFormatterPercentStyle;
        formatter.maximumFractionDigits = 0;
        formatter.roundingMode = NSNumberFormatterRoundFloor;
    });
    return [formatter stringFromNumber:@(MIN(1, MAX(0, fraction)))] ?: @"";
}
static NSString *LSWaitText(double seconds) {
    if (!isfinite(seconds) || seconds <= 0) return @"No wait";
    if (seconds < 60) return [NSString stringWithFormat:@"%.0f s", seconds];
    NSInteger minutes = (NSInteger)(seconds / 60), rest = (NSInteger)fmod(seconds, 60);
    return rest ? [NSString stringWithFormat:@"%ld min %ld s", (long)minutes, (long)rest] : [NSString stringWithFormat:@"%ld min", (long)minutes];
}
// The speed presets, in the order they are offered.
static const LSTransportMode kLSSpeedModes[] = {LSTransportModeWalking, LSTransportModeJogging, LSTransportModeRunning, LSTransportModeCycling, LSTransportModeDriving};
static const NSUInteger kLSSpeedModeCount = sizeof kLSSpeedModes / sizeof *kLSSpeedModes;
static NSString *LSSpeedModeName(LSTransportMode mode) {
    switch (mode) {
        case LSTransportModeWalking: return @"Walk";
        case LSTransportModeJogging: return @"Jog";
        case LSTransportModeRunning: return @"Run";
        case LSTransportModeCycling: return @"Bike";
        case LSTransportModeDriving: return @"Drive";
        case LSTransportModeCustom: break;
    }
    return @"Custom";
}
// The activity names of track files.
static NSString *LSActivityForKmh(double kmh) {
    switch (LSMotionKindForKmh(kmh)) {
        case LSMotionKindWalking: return @"walking";
        case LSMotionKindRunning: return @"running";
        default: return kmh < 30 ? @"cycling" : @"driving";
    }
}
// An average says less than a chosen speed: a ride through town is no faster than a run.
static NSString *LSActivityForAverageKmh(double kmh) {
    return kmh < 8 ? @"walking" : (kmh < 30 ? @"cycling" : @"driving");
}
static NSString *const kLSVariationNames[] = {@"Off", @"1 · Barely", @"2 · Slight", @"3 · Natural", @"4 · Uneven", @"5 · Loose"};

#pragma mark - Colours and type

static UIColor *LSRouteDynamic(UIColor *light, UIColor *dark) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark ? dark : light;
    }];
}
// Travelled part of a playing route: quiet, like the road already driven in Maps.
static UIColor *LSRouteTraveledColor(void) {
    static UIColor *color;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ color = LSRouteDynamic([UIColor colorWithRed:0.56 green:0.60 blue:0.63 alpha:1], [UIColor colorWithRed:0.44 green:0.49 blue:0.52 alpha:1]); });
    return color;
}
// Outline under the route so it reads on busy streets and satellite imagery.
static UIColor *LSRouteCasingColor(void) {
    static UIColor *color;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ color = LSRouteDynamic(UIColor.whiteColor, [UIColor colorWithRed:0.02 green:0.08 blue:0.08 alpha:0.9]); });
    return color;
}
// Cached once so the 4 Hz refresh can compare colours by identity.
static UIColor *LSCachedRouteColor(void) {
    static UIColor *color;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ color = LSRouteColor(); });
    return color;
}
static UIColor *LSCachedWarningColor(void) {
    static UIColor *color;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ color = LSWarningColor(); });
    return color;
}
static CGFloat LSRouteLineWidth(void) { return LSIncreaseContrast() ? 7 : 6; }

static UILabel *LSRouteLabel(UIFontTextStyle style, UIFontWeight weight, CGFloat maximum, UIColor *color) {
    UILabel *label = LSLabel(@"", style);
    label.font = LSNumberFont(style, weight, maximum);
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = color;
    return label;
}
// UILabel redraws and relayouts on every text assignment; the 4 Hz refresh skips repeats.
static void LSSetText(UILabel *label, NSString *text) {
    if (label.text == text || [label.text isEqualToString:text]) return;
    label.text = text;
}

// Digits (and the separators between them) in the value font, everything else (units) smaller
// and secondary, so "4.2 km", "12 min" and "1 hr, 5 min" read like an instrument.
static NSAttributedString *LSRouteNumberText(NSString *text, UIFont *valueFont, UIFont *unitFont, UIColor *color) {
    NSMutableAttributedString *result = [[NSMutableAttributedString alloc] initWithString:text
        attributes:@{NSFontAttributeName: unitFont, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}];
    NSCharacterSet *digits = NSCharacterSet.decimalDigitCharacterSet;
    NSUInteger length = text.length;
    BOOL any = NO;
    for (NSUInteger index = 0; index < length; index++) {
        unichar character = [text characterAtIndex:index];
        BOOL digit = [digits characterIsMember:character];
        BOOL joiner = !digit && index > 0 && index + 1 < length && (character == '.' || character == ',' || character == ':' || character == 0x066B) &&
            [digits characterIsMember:[text characterAtIndex:index - 1]] && [digits characterIsMember:[text characterAtIndex:index + 1]];
        if (!digit && !joiner) continue;
        any = YES;
        [result addAttributes:@{NSFontAttributeName: valueFont, NSForegroundColorAttributeName: color} range:NSMakeRange(index, 1)];
    }
    if (!any) [result setAttributes:@{NSFontAttributeName: valueFont, NSForegroundColorAttributeName: color} range:NSMakeRange(0, length)];
    return result;
}

// Wraps content that a stack view may hide. The trailing and bottom edges give way (999) to
// the stack's zero-size hiding constraint instead of conflicting with the content's own sizes.
static UIView *LSRouteCollapsible(UIView *content) {
    UIView *wrap = [[UIView alloc] init];
    wrap.translatesAutoresizingMaskIntoConstraints = NO;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:content];
    NSLayoutConstraint *trailing = [content.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor];
    NSLayoutConstraint *bottom = [content.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor];
    trailing.priority = 999;
    bottom.priority = 999;
    [NSLayoutConstraint activateConstraints:@[[content.topAnchor constraintEqualToAnchor:wrap.topAnchor],
                                              [content.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor], trailing, bottom]];
    return wrap;
}

#pragma mark - Views

// A row that stacks its items once text reaches a size, and reports text-size and appearance
// changes so layer colours and attributed text can be rebuilt.
@interface LSTraitStack : UIStackView
@property (nonatomic, copy, nullable) UIContentSizeCategory stackFrom;
@property (nonatomic) UIStackViewAlignment rowAlignment;
// Alignment once stacked; Fill unless set (a chip at Fill would stretch across the card).
@property (nonatomic) UIStackViewAlignment stackedAlignment;
@property (nonatomic, copy, nullable) dispatch_block_t traitsChanged;
// When the row is one VoiceOver element, what a double tap does.
@property (nonatomic, copy, nullable) dispatch_block_t activated;
@end
@implementation LSTraitStack
- (BOOL)accessibilityActivate {
    if (!self.activated) return [super accessibilityActivate];
    self.activated();
    return YES;
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self applyAxis];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self applyAxis];
    BOOL size = ![previous.preferredContentSizeCategory isEqualToString:self.traitCollection.preferredContentSizeCategory];
    if (self.traitsChanged && (size || [self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previous])) self.traitsChanged();
}
- (void)applyAxis {
    if (!self.stackFrom) return;
    BOOL stacked = UIContentSizeCategoryCompareToCategory(self.traitCollection.preferredContentSizeCategory, self.stackFrom) != NSOrderedAscending;
    UILayoutConstraintAxis axis = stacked ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    if (self.axis == axis) return;
    self.axis = axis;
    self.alignment = stacked ? self.stackedAlignment : self.rowAlignment;
}
@end
static LSTraitStack *LSRouteRow(NSArray<UIView *> *views, CGFloat spacing, UIStackViewAlignment alignment, UIContentSizeCategory stackFrom) {
    LSTraitStack *row = [[LSTraitStack alloc] initWithArrangedSubviews:views];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = spacing;
    row.alignment = alignment;
    row.rowAlignment = alignment;
    row.stackedAlignment = UIStackViewAlignmentFill;
    row.stackFrom = stackFrom;
    LSRowPrefersText(row);
    return row;
}

// A big rounded figure with a caption under it ("12 min / left").
@interface LSRouteStatView : UIView
@property (nonatomic, readonly) UILabel *valueLabel;
@property (nonatomic, readonly) UILabel *captionLabel;
@property (nonatomic, strong) UIColor *valueColor;
- (instancetype)initHero:(BOOL)hero trailing:(BOOL)trailing;
- (void)setValue:(NSString *)value caption:(NSString *)caption spoken:(nullable NSString *)spoken;
@end
@implementation LSRouteStatView {
    BOOL _hero, _trailing;
    NSString *_value;
    UIStackView *_stack;
}
- (instancetype)initHero:(BOOL)hero trailing:(BOOL)trailing {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    _hero = hero;
    _trailing = trailing;
    _valueColor = UIColor.labelColor;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.isAccessibilityElement = YES;
    _valueLabel = [[UILabel alloc] init];
    _valueLabel.numberOfLines = 0;
    _captionLabel = LSLabel(@"", UIFontTextStyleFootnote);
    _captionLabel.font = LSFont(UIFontTextStyleFootnote, UIFontWeightMedium, 22);
    _captionLabel.textColor = UIColor.secondaryLabelColor;
    UIStackView *stack = LSStack(@[_valueLabel, _captionLabel], 0);
    _stack = stack;
    [self addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:self.topAnchor], [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor], [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor]
    ]];
    [self applyAlignment];
    return self;
}
- (UIView *)viewForFirstBaselineLayout { return self.valueLabel; }
- (UIView *)viewForLastBaselineLayout { return self.captionLabel; }
// This view has no size of its own, so its priorities would do nothing; they apply to its labels,
// which decide which figure in a row stretches or wraps first.
- (void)setContentHuggingPriority:(UILayoutPriority)priority forAxis:(UILayoutConstraintAxis)axis {
    [super setContentHuggingPriority:priority forAxis:axis];
    [self.valueLabel setContentHuggingPriority:priority forAxis:axis];
    [self.captionLabel setContentHuggingPriority:priority forAxis:axis];
}
- (void)setContentCompressionResistancePriority:(UILayoutPriority)priority forAxis:(UILayoutConstraintAxis)axis {
    [super setContentCompressionResistancePriority:priority forAxis:axis];
    [self.valueLabel setContentCompressionResistancePriority:priority forAxis:axis];
    [self.captionLabel setContentCompressionResistancePriority:priority forAxis:axis];
}
- (void)applyAlignment {
    BOOL stacked = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    NSTextAlignment alignment = NSTextAlignmentNatural;
    if (_trailing && !stacked) {
        BOOL rtl = [UIView userInterfaceLayoutDirectionForSemanticContentAttribute:self.semanticContentAttribute] == UIUserInterfaceLayoutDirectionRightToLeft;
        alignment = rtl ? NSTextAlignmentLeft : NSTextAlignmentRight;
    }
    self.valueLabel.textAlignment = alignment;
    self.captionLabel.textAlignment = alignment;
}
- (void)setValue:(NSString *)value caption:(NSString *)caption spoken:(NSString *)spoken {
    if (![_value isEqualToString:value]) {
        _value = [value copy];
        [self render];
    }
    LSSetText(self.captionLabel, caption);
    self.accessibilityLabel = caption;
    self.accessibilityValue = spoken ?: value;
}
- (void)setValueColor:(UIColor *)color {
    if (_valueColor == color) return;
    _valueColor = color;
    [self render];
}
- (void)render {
    UIFont *value = _hero ? LSHeroNumberFont(48, UIFontWeightBold) : LSNumberFont(UIFontTextStyleTitle1, UIFontWeightBold, 44);
    UIFont *unit = _hero ? LSNumberFont(UIFontTextStyleTitle3, UIFontWeightSemibold, 30) : LSNumberFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, 24);
    self.valueLabel.attributedText = LSRouteNumberText(_value ?: @"", value, unit, _valueColor);
    // Beside the big number both captions share a baseline; this lifts the smaller number to the
    // big one's, which has more room below it.
    if (_trailing) [_stack setCustomSpacing:MAX(0, value.descender - LSHeroNumberFont(48, UIFontWeightBold).descender) afterView:self.valueLabel];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if ([previous.preferredContentSizeCategory isEqualToString:self.traitCollection.preferredContentSizeCategory]) return;
    [self applyAlignment];
    [self render];
}
@end

// Capsule progress with the planned stops as dots and a knob at the current point. Layers
// animate between the throttled refreshes, so the fill glides instead of stepping.
@interface LSRouteProgressBar : UIView
@property (nonatomic, readonly) double progress;
@property (nonatomic, copy) NSArray<NSNumber *> *stopFractions;
@property (nonatomic) NSUInteger stopsPassed;
@property (nonatomic, strong) UIColor *fillColor;
- (void)setProgress:(double)progress animated:(BOOL)animated;
@end
@implementation LSRouteProgressBar {
    CALayer *_track, *_fill, *_knob;
    NSMutableArray<CALayer *> *_stops;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.userInteractionEnabled = NO;
    _track = [CALayer layer];
    _fill = [CALayer layer];
    _knob = [CALayer layer];
    _knob.borderWidth = 3;
    _knob.shadowColor = UIColor.blackColor.CGColor;
    _knob.shadowOpacity = 0.22;
    _knob.shadowRadius = 2;
    _knob.shadowOffset = CGSizeMake(0, 1);
    [self.layer addSublayer:_track];
    [self.layer addSublayer:_fill];
    [self.layer addSublayer:_knob];
    _stops = [NSMutableArray array];
    _stopFractions = @[];
    _fillColor = LSCachedRouteColor();
    [self setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [self updateColors];
    return self;
}
- (CGSize)intrinsicContentSize { return CGSizeMake(UIViewNoIntrinsicMetric, 22); }
- (void)setStopFractions:(NSArray<NSNumber *> *)fractions {
    _stopFractions = [fractions copy] ?: @[];
    for (CALayer *layer in _stops) [layer removeFromSuperlayer];
    [_stops removeAllObjects];
    for (NSUInteger index = 0; index < _stopFractions.count; index++) {
        CALayer *dot = [CALayer layer];
        dot.borderWidth = 2;
        [self.layer insertSublayer:dot below:_knob];
        [_stops addObject:dot];
    }
    [self updateColors];
    [self setNeedsLayout];
}
- (void)setStopsPassed:(NSUInteger)passed {
    if (_stopsPassed == passed) return;
    _stopsPassed = passed;
    [self updateColors];
}
- (void)setFillColor:(UIColor *)color {
    if (_fillColor == color) return;
    _fillColor = color;
    [self updateColors];
}
- (void)updateColors {
    UITraitCollection *traits = self.traitCollection;
    UIColor *fill = [_fillColor resolvedColorWithTraitCollection:traits];
    UIColor *track = [UIColor.tertiarySystemFillColor resolvedColorWithTraitCollection:traits];
    UIColor *card = [LSCardColor() resolvedColorWithTraitCollection:traits];
    UIColor *upcoming = [LSWarningColor() resolvedColorWithTraitCollection:traits];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _track.backgroundColor = track.CGColor;
    _fill.backgroundColor = fill.CGColor;
    _knob.backgroundColor = UIColor.whiteColor.CGColor;
    _knob.borderColor = fill.CGColor;
    for (NSUInteger index = 0; index < _stops.count; index++) {
        _stops[index].backgroundColor = index < _stopsPassed ? fill.CGColor : upcoming.CGColor;
        _stops[index].borderColor = card.CGColor;
    }
    [CATransaction commit];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self layoutBar];
    // An explicit shadow path spares Core Animation an offscreen pass for the knob's shadow.
    _knob.shadowPath = [UIBezierPath bezierPathWithOvalInRect:_knob.bounds].CGPath;
    [CATransaction commit];
}
- (void)layoutBar {
    CGRect bounds = self.bounds;
    CGFloat width = bounds.size.width, height = 8, y = round((bounds.size.height - height) / 2);
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat (^place)(CGFloat, CGFloat) = ^CGFloat(CGFloat origin, CGFloat length) { return rtl ? width - origin - length : origin; };
    _track.frame = CGRectMake(0, y, width, height);
    _track.cornerRadius = height / 2;
    CGFloat end = width * MIN(1, MAX(0, _progress));
    CGFloat fillWidth = MIN(width, MAX(height, end));
    _fill.frame = CGRectMake(place(0, fillWidth), y, fillWidth, height);
    _fill.cornerRadius = height / 2;
    CGFloat dot = 10;
    for (NSUInteger index = 0; index < _stops.count; index++) {
        CGFloat center = width * MIN(1, MAX(0, _stopFractions[index].doubleValue));
        CGFloat origin = MIN(MAX(0, width - dot), MAX(0, center - dot / 2));
        _stops[index].frame = CGRectMake(place(origin, dot), round((bounds.size.height - dot) / 2), dot, dot);
        _stops[index].cornerRadius = dot / 2;
    }
    CGFloat knob = 16;
    CGFloat knobOrigin = MIN(MAX(0, width - knob), MAX(0, end - knob / 2));
    _knob.frame = CGRectMake(place(knobOrigin, knob), round((bounds.size.height - knob) / 2), knob, knob);
    _knob.cornerRadius = knob / 2;
}
- (void)setProgress:(double)progress animated:(BOOL)animated {
    if (!isfinite(progress)) progress = 0;
    progress = MIN(1, MAX(0, progress));
    if (fabs(progress - _progress) < 0.0002) return;
    _progress = progress;
    [CATransaction begin];
    [CATransaction setDisableActions:!animated || !LSMapAnimationsEnabled() || !self.window];
    // About one refresh interval, so consecutive updates join into continuous movement.
    [CATransaction setAnimationDuration:0.3];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear]];
    [self layoutBar];
    [CATransaction commit];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previous]) [self updateColors];
}
@end

// The marker column of the planner: a symbol per row joined by a dotted line, with a soft
// halo on the row that the next map tap sets.
@interface LSRouteRailView : UIView
@property (nonatomic) BOOL lineAbove, lineBelow, active;
// A smaller marker on the line between two places (a leg's path), in the same column.
@property (nonatomic) BOOL compact;
- (instancetype)initWithSymbol:(NSString *)symbol color:(UIColor *)color;
- (void)setSymbol:(NSString *)symbol color:(UIColor *)color;
@end
@implementation LSRouteRailView {
    UIImageView *_icon;
    UIView *_halo;
    CAShapeLayer *_line;
    NSString *_symbol;
    UIColor *_color;
    NSLayoutConstraint *_width, *_haloWidth, *_haloHeight;
}
- (instancetype)initWithSymbol:(NSString *)symbol color:(UIColor *)color {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.isAccessibilityElement = NO;
    self.userInteractionEnabled = NO;
    _line = [CAShapeLayer layer];
    _line.lineWidth = 3;
    _line.lineCap = kCALineCapRound;
    _line.lineDashPattern = @[@0, @6];
    _line.fillColor = nil;
    [self.layer addSublayer:_line];
    _halo = [[UIView alloc] init];
    _halo.translatesAutoresizingMaskIntoConstraints = NO;
    _halo.alpha = 0;
    _halo.transform = CGAffineTransformMakeScale(0.6, 0.6);
    _icon = [[UIImageView alloc] init];
    _icon.translatesAutoresizingMaskIntoConstraints = NO;
    _icon.contentMode = UIViewContentModeCenter;
    [self addSubview:_halo];
    [self addSubview:_icon];
    _width = [self.widthAnchor constraintEqualToConstant:36];
    _haloWidth = [_halo.widthAnchor constraintEqualToConstant:36];
    _haloHeight = [_halo.heightAnchor constraintEqualToConstant:36];
    [NSLayoutConstraint activateConstraints:@[
        _width, _haloWidth, _haloHeight,
        [_icon.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [_icon.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_halo.centerXAnchor constraintEqualToAnchor:_icon.centerXAnchor],
        [_halo.centerYAnchor constraintEqualToAnchor:_icon.centerYAnchor]
    ]];
    [self setSymbol:symbol color:color];
    [self updateLineColor];
    return self;
}
- (void)setSymbol:(NSString *)symbol color:(UIColor *)color {
    _symbol = [symbol copy];
    _color = color;
    [self renderIcon];
}
- (void)setCompact:(BOOL)compact {
    if (_compact == compact) return;
    _compact = compact;
    [self renderIcon];
}
// The marker grows with the text beside it, up to about one and a half times. A compact one
// is smaller but keeps the column as wide as the full markers, so the dotted line stays straight.
- (void)renderIcon {
    UIFontMetrics *metrics = [UIFontMetrics metricsForTextStyle:UIFontTextStyleBody];
    CGFloat full = MIN(34, [metrics scaledValueForValue:22 compatibleWithTraitCollection:self.traitCollection]);
    CGFloat point = _compact ? MIN(24, [metrics scaledValueForValue:16 compatibleWithTraitCollection:self.traitCollection]) : full;
    CGFloat halo = round(point + 14);
    _width.constant = MAX(36, round(full + 14));
    _haloWidth.constant = halo;
    _haloHeight.constant = halo;
    _halo.layer.cornerRadius = halo / 2;
    UIImageSymbolConfiguration *size = [UIImageSymbolConfiguration configurationWithPointSize:point weight:UIImageSymbolWeightSemibold];
    UIImageSymbolConfiguration *palette = [UIImageSymbolConfiguration configurationWithPaletteColors:@[UIColor.whiteColor, LSFillColor(_color)]];
    _icon.image = [UIImage systemImageNamed:_symbol withConfiguration:[size configurationByApplyingConfiguration:palette]];
    _halo.backgroundColor = LSTintWash(_color);
}
- (void)setLineAbove:(BOOL)above { _lineAbove = above; [self setNeedsLayout]; }
- (void)setLineBelow:(BOOL)below { _lineBelow = below; [self setNeedsLayout]; }
- (void)setActive:(BOOL)active {
    if (_active == active) return;
    _active = active;
    UIView *halo = _halo;
    void (^apply)(void) = ^{
        halo.alpha = active ? 1 : 0;
        halo.transform = active ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.6, 0.6);
    };
    if (self.window) LSAnimateBouncy(apply, nil); else apply();
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds, icon = _icon.frame;
    CGFloat mid = CGRectGetMidX(bounds), gap = 6;
    UIBezierPath *path = [UIBezierPath bezierPath];
    if (_lineAbove && CGRectGetMinY(icon) - gap > 0) {
        [path moveToPoint:CGPointMake(mid, 0)];
        [path addLineToPoint:CGPointMake(mid, CGRectGetMinY(icon) - gap)];
    }
    if (_lineBelow && CGRectGetMaxY(icon) + gap < bounds.size.height) {
        [path moveToPoint:CGPointMake(mid, CGRectGetMaxY(icon) + gap)];
        [path addLineToPoint:CGPointMake(mid, bounds.size.height)];
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _line.frame = bounds;
    _line.path = path.CGPath;
    [CATransaction commit];
}
- (void)updateLineColor {
    UIColor *color = [UIColor.tertiaryLabelColor resolvedColorWithTraitCollection:self.traitCollection];
    _line.strokeColor = color.CGColor;
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previous]) [self updateLineColor];
    if (![previous.preferredContentSizeCategory isEqualToString:self.traitCollection.preferredContentSizeCategory]) {
        [self renderIcon];
        [self setNeedsLayout];
    }
}
@end

// Forwards a map gesture's start to the draw-in, without the recognizer pointing at the picker.
@interface LSRouteGestureRelay : NSObject
@property (nonatomic, copy, nullable) dispatch_block_t moved;
- (void)fire:(UIGestureRecognizer *)gesture;
@end
@implementation LSRouteGestureRelay
// Pans, pinches and rotations move the map as they begin; a double-tap or two-finger tap zoom once it ends.
- (void)fire:(UIGestureRecognizer *)gesture {
    BOOL tap = [gesture isKindOfClass:UITapGestureRecognizer.class];
    if (gesture.state == (tap ? UIGestureRecognizerStateEnded : UIGestureRecognizerStateBegan) && self.moved) self.moved();
}
@end
static char ls_routeRelayKey;

// VoiceOver swipes up or down on the speed line to step the speed.
@interface LSAdjustableLabel : UILabel
@property (nonatomic, copy, nullable) dispatch_block_t increment, decrement;
@end
@implementation LSAdjustableLabel
- (UIAccessibilityTraits)accessibilityTraits { return [super accessibilityTraits] | UIAccessibilityTraitAdjustable; }
- (void)accessibilityIncrement { if (self.increment) self.increment(); }
- (void)accessibilityDecrement { if (self.decrement) self.decrement(); }
@end

// Live playback: the time left as the one big number, speed now, progress with stops, distance
// done and to go, and the transport controls. What the route is doing stands in the header above,
// once; only the arrival is told here. The readout is one VoiceOver element.
@interface LSRouteInstrumentView : UIView
@property (nonatomic, readonly) UIView *readout;
@property (nonatomic, readonly) LSStatusChip *stateChip;
@property (nonatomic, readonly) UIView *arrivalRow;
@property (nonatomic, readonly) UILabel *headingLabel;
@property (nonatomic, readonly) LSRouteStatView *timeLeft;
@property (nonatomic, readonly) LSRouteStatView *speedNow;
@property (nonatomic, readonly) LSRouteProgressBar *bar;
@property (nonatomic, readonly) UILabel *percentLabel;
@property (nonatomic, readonly) UILabel *doneLabel;
@property (nonatomic, readonly) UILabel *leftLabel;
@property (nonatomic, readonly) UILabel *detailLabel;
@property (nonatomic, readonly) UIView *transport;
@property (nonatomic, readonly) UIStackView *transportRow;
@property (nonatomic, readonly) UIButton *slowerButton, *playButton, *fasterButton;
@property (nonatomic, readonly) LSAdjustableLabel *speedLabel;
@property (nonatomic, weak, nullable) LSRoute *boundRoute;
- (void)setPaused:(BOOL)paused;
// Without the big button, where the footer has the same one, the speed stands between Slower and Faster.
- (void)setShowsPlay:(BOOL)shows;
@end
@implementation LSRouteInstrumentView {
    BOOL _paused, _hasPlayState, _playHidden;
    UIStackView *_content, *_centered;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    UIContentSizeCategory large = UIContentSizeCategoryAccessibilityMedium;
    _stateChip = [[LSStatusChip alloc] init];
    // Leading, so the chip is as wide as its words.
    UIStackView *arrival = LSStack(@[_stateChip], 0);
    arrival.alignment = UIStackViewAlignmentLeading;
    _arrivalRow = arrival;
    _headingLabel = LSLabel(@"", UIFontTextStyleHeadline);
    _headingLabel.font = LSFont(UIFontTextStyleHeadline, UIFontWeightSemibold, 28);
    _timeLeft = [[LSRouteStatView alloc] initHero:YES trailing:NO];
    _speedNow = [[LSRouteStatView alloc] initHero:NO trailing:YES];
    // Time left takes the spare width and wraps first; the speed keeps its size. Both are
    // wrapping labels on a baseline row, so equal priorities could make Auto Layout alternate.
    [_timeLeft setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
    [_timeLeft setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh - 1 forAxis:UILayoutConstraintAxisHorizontal];
    [_speedNow setContentHuggingPriority:UILayoutPriorityDefaultLow + 1 forAxis:UILayoutConstraintAxisHorizontal];
    [_speedNow setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh + 1 forAxis:UILayoutConstraintAxisHorizontal];
    LSTraitStack *figures = LSRouteRow(@[_timeLeft, _speedNow], 12, UIStackViewAlignmentLastBaseline, large);
    _bar = [[LSRouteProgressBar alloc] init];
    _percentLabel = LSRouteLabel(UIFontTextStyleFootnote, UIFontWeightSemibold, 22, UIColor.secondaryLabelColor);
    [_percentLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_percentLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *barRow = LSRow(@[_bar, _percentLabel], 10);
    _doneLabel = LSRouteLabel(UIFontTextStyleFootnote, UIFontWeightMedium, 22, UIColor.secondaryLabelColor);
    _leftLabel = LSRouteLabel(UIFontTextStyleFootnote, UIFontWeightMedium, 22, UIColor.secondaryLabelColor);
    [_doneLabel setContentHuggingPriority:UILayoutPriorityDefaultLow + 1 forAxis:UILayoutConstraintAxisHorizontal];
    // "To go" wraps first when both no longer fit; equal priorities left that to chance.
    [_leftLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh - 1 forAxis:UILayoutConstraintAxisHorizontal];
    LSTraitStack *distances = LSRouteRow(@[_doneLabel, _leftLabel], 8, UIStackViewAlignmentFirstBaseline, large);
    _detailLabel = LSLabel(@"", UIFontTextStyleSubheadline);
    _detailLabel.textColor = UIColor.secondaryLabelColor;
    _detailLabel.hidden = YES;
    UIStackView *readout = LSStack(@[_arrivalRow, _headingLabel, figures, barRow, distances, _detailLabel], 10);
    [readout setCustomSpacing:4 afterView:_headingLabel];
    [readout setCustomSpacing:14 afterView:figures];
    [readout setCustomSpacing:4 afterView:barRow];
    readout.isAccessibilityElement = YES;
    readout.accessibilityLabel = @"Applied route";
    readout.accessibilityTraits = UIAccessibilityTraitUpdatesFrequently;
    _readout = readout;

    _slowerButton = LSTransportButton(@"tortoise.fill", @"Slower", 52, NO);
    _slowerButton.accessibilityHint = @"Slows the route down one step.";
    _playButton = LSTransportButton(@"pause.fill", @"Pause route", 64, YES);
    _fasterButton = LSTransportButton(@"hare.fill", @"Faster", 52, NO);
    _fasterButton.accessibilityHint = @"Speeds the route up one step.";
    _transportRow = LSRow(@[_slowerButton, _playButton, _fasterButton], 28);
    _centered = LSStack(@[_transportRow], 0);
    _centered.alignment = UIStackViewAlignmentCenter;
    _transport = LSRouteCollapsible(_centered);
    _speedLabel = [[LSAdjustableLabel alloc] init];
    _speedLabel.font = LSNumberFont(UIFontTextStyleFootnote, UIFontWeightSemibold, 22);
    _speedLabel.adjustsFontForContentSizeCategory = YES;
    _speedLabel.numberOfLines = 0;
    _speedLabel.textAlignment = NSTextAlignmentCenter;
    _speedLabel.textColor = UIColor.secondaryLabelColor;
    _speedLabel.accessibilityHint = @"Swipe up or down to change the speed.";
    UIStackView *content = LSStack(@[readout, _transport, _speedLabel], 14);
    _content = content;
    [content setCustomSpacing:18 afterView:readout];
    [content setCustomSpacing:8 afterView:_transport];
    [self addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:self.topAnchor], [content.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [content.leadingAnchor constraintEqualToAnchor:self.leadingAnchor], [content.trailingAnchor constraintEqualToAnchor:self.trailingAnchor]
    ]];
    [self alignDistances];
    return self;
}
// "To go" stands at the far end, and under "done" where very large text stacks the two.
- (void)alignDistances {
    BOOL stacked = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    BOOL mirrored = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    self.leftLabel.textAlignment = stacked ? NSTextAlignmentNatural : (mirrored ? NSTextAlignmentLeft : NSTextAlignmentRight);
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self alignDistances];
}
- (void)setShowsPlay:(BOOL)shows {
    if (_playHidden == !shows) return;
    _playHidden = !shows;
    self.playButton.hidden = !shows;
    [self.speedLabel removeFromSuperview];
    if (shows) [_content addArrangedSubview:self.speedLabel];
    else [_transportRow insertArrangedSubview:self.speedLabel atIndex:1];
    // The buttons have fixed widths: filling the row gives the rest to the speed.
    _centered.alignment = shows ? UIStackViewAlignmentCenter : UIStackViewAlignmentFill;
    _transportRow.spacing = shows ? 28 : 12;
}
- (void)setPaused:(BOOL)paused {
    if (_hasPlayState && _paused == paused) return;
    _paused = paused;
    _hasPlayState = YES;
    UIButton *button = self.playButton;
    UIButtonConfiguration *config = button.configuration;
    config.image = [UIImage systemImageNamed:paused ? @"play.fill" : @"pause.fill"];
    NSString *label = paused ? @"Resume route" : @"Pause route";
    button.accessibilityLabel = label;
    button.largeContentTitle = label;
    BOOL animate = LSMapAnimationsEnabled() && self.window;
    [UIView transitionWithView:button duration:animate ? 0.2 : 0 options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    animations:^{ button.configuration = config; } completion:nil];
}
@end

// Route line. The travelled part is left out of the stroke, which shows the grey line under it.
// Not a gradient renderer: MapKit at times drew that one twice as wide, over its own outline.
@interface LSRouteLineRenderer : MKPolylineRenderer
@property (nonatomic) CGFloat traveled;
- (void)applyTraveled:(CGFloat)location traits:(UITraitCollection *)traits;
@end
@implementation LSRouteLineRenderer {
    BOOL _configured;
}
- (void)applyTraveled:(CGFloat)location traits:(UITraitCollection *)traits {
    _configured = YES;
    _traveled = location;
    BOOL all = location >= 1;
    self.strokeStart = all ? 0 : MAX(0, location);
    [super setStrokeColor:[all ? LSRouteTraveledColor() : LSRouteColor() resolvedColorWithTraitCollection:traits]];
}
// The picker re-tints every polyline when the appearance changes; take that as the cue to
// resolve this route's own colours again.
- (void)setStrokeColor:(UIColor *)color {
    [super setStrokeColor:color];
    if (_configured) [self applyTraveled:_traveled traits:UITraitCollection.currentTraitCollection];
}
@end

// Drawn under the route line: its outline, and the grey of the travelled part. Keeps its own colour
// through appearance changes.
@interface LSRouteCasingRenderer : MKPolylineRenderer
@property (nonatomic, strong) UIColor *color; // LSRouteCasingColor unless set.
- (void)applyTraits:(UITraitCollection *)traits;
@end
@implementation LSRouteCasingRenderer
- (void)applyTraits:(UITraitCollection *)traits {
    [super setStrokeColor:[self.color ?: LSRouteCasingColor() resolvedColorWithTraitCollection:traits]];
}
- (void)setStrokeColor:(UIColor *)color {
    (void)color;
    [self applyTraits:UITraitCollection.currentTraitCollection];
}
@end

// Arrows along the line, at even distances on the screen. An overlay of its own above the line.
@interface LSRouteArrows : NSObject <MKOverlay>
@property (nonatomic, readonly) CLLocationCoordinate2D coordinate;
@property (nonatomic, readonly) MKMapRect boundingMapRect;
@property (nonatomic, strong, readonly) MKPolyline *line;
@property (nonatomic, strong, readonly) NSData *along; // How far along the line each point is, in map points.
- (instancetype)initWithLine:(MKPolyline *)line;
@end
@implementation LSRouteArrows
- (instancetype)initWithLine:(MKPolyline *)line {
    self = [super init];
    if (!self) return nil;
    _line = line;
    _coordinate = line.coordinate;
    // An arrow reaches a little past the line, which may have no width at all.
    MKMapRect rect = line.boundingMapRect;
    double spare = MAX(400, MAX(rect.size.width, rect.size.height) * 0.12);
    _boundingMapRect = MKMapRectInset(rect, -spare, -spare);
    NSUInteger count = line.pointCount;
    const MKMapPoint *points = line.points;
    NSMutableData *along = [NSMutableData dataWithLength:count * sizeof(double)];
    double *at = along.mutableBytes;
    for (NSUInteger i = 1; i < count; i++) at[i] = at[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y);
    _along = along;
    return self;
}
@end

@interface LSRouteArrowRenderer : MKOverlayRenderer
// Screen points per map point. The arrows are drawn into the map and would grow with it.
@property (atomic) double zoom;
- (void)applyTraits:(UITraitCollection *)traits;
@end
@implementation LSRouteArrowRenderer {
    UIColor *_fill, *_outline;
}
- (void)applyTraits:(UITraitCollection *)traits {
    BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
    UIColor *outline = [dark ? LSRouteCasingColor() : LSRouteColor() resolvedColorWithTraitCollection:traits];
    // Drawn off the main thread.
    @synchronized (self) { _fill = UIColor.whiteColor; _outline = [outline colorWithAlphaComponent:1]; }
}
- (void)drawMapRect:(MKMapRect)rect zoomScale:(MKZoomScale)zoomScale inContext:(CGContextRef)context {
    LSRouteArrows *arrows = (LSRouteArrows *)self.overlay;
    UIColor *fill, *outline;
    @synchronized (self) { fill = _fill; outline = _outline; }
    if (![arrows isKindOfClass:LSRouteArrows.class] || !fill) return;
    double zoom = self.zoom > 0 ? self.zoom : zoomScale, point = 1 / zoom;
    const double *along = arrows.along.bytes;
    NSUInteger count = arrows.line.pointCount;
    double gap = count > 1 ? LSArrowGap(along[count - 1], 84 * point, 40 * point) : 0;
    enum { most = 400 };
    LSLineArrow found[most];
    MKMapRect near = MKMapRectInset(rect, -12 * point, -12 * point);
    LSLineRect area = {near.origin.x, near.origin.y, near.size.width, near.size.height};
    size_t shown = LSArrowsInRect((const LSLinePoint *)arrows.line.points, along, count, gap, 9 * point, area, found, most);
    if (!shown) return;
    CGContextSetFillColorWithColor(context, fill.CGColor);
    CGContextSetStrokeColorWithColor(context, outline.CGColor);
    CGContextSetLineJoin(context, kCGLineJoinRound);
    CGContextSetLineWidth(context, 3 * point);
    // The tip ahead, a notch behind.
    static const CGPoint shape[] = {{6.5, 0}, {-4.5, 5.5}, {-2, 0}, {-4.5, -5.5}};
    for (size_t i = 0; i < shown; i++) {
        CGPoint middle = [self pointForMapPoint:MKMapPointMake(found[i].x, found[i].y)];
        CGMutablePathRef path = CGPathCreateMutable();
        for (int corner = 0; corner < 4; corner++) {
            CGFloat ahead = shape[corner].x * point, side = shape[corner].y * point;
            CGPoint at = CGPointMake(middle.x + found[i].dx * ahead - found[i].dy * side, middle.y + found[i].dy * ahead + found[i].dx * side);
            if (corner) CGPathAddLineToPoint(path, NULL, at.x, at.y); else CGPathMoveToPoint(path, NULL, at.x, at.y);
        }
        CGPathCloseSubpath(path);
        // The outline first, so the fill keeps its size.
        CGContextAddPath(context, path);
        CGContextStrokePath(context);
        CGContextAddPath(context, path);
        CGContextFillPath(context);
        CGPathRelease(path);
    }
}
@end

#pragma mark - Controls

// Text that starts at the button's edge: rounded corners grow with large text and cut its first letters.
static void LSSquareCorners(UIButtonConfiguration *config) {
    config.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    config.background.cornerRadius = 0;
}
static UIButton *LSEndpointButton(NSString *caption) {
    UIButtonConfiguration *config = UIButtonConfiguration.plainButtonConfiguration;
    config.title = caption;
    config.titlePadding = 2;
    config.baseForegroundColor = UIColor.labelColor;
    config.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    config.titleLineBreakMode = NSLineBreakByWordWrapping;
    config.subtitleLineBreakMode = NSLineBreakByWordWrapping;
    config.contentInsets = NSDirectionalEdgeInsetsMake(10, 0, 10, 4);
    LSSquareCorners(config);
    config.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = LSFont(UIFontTextStyleFootnote, UIFontWeightSemibold, 22);
        result[NSForegroundColorAttributeName] = UIColor.secondaryLabelColor;
        return result;
    };
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.configuration = config;
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.titleLabel.numberOfLines = 0;
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:52].active = YES;
    return button;
}
// The place under a row's caption; placeholders are quieter than chosen places.
static void LSSetEndpointText(UIButton *button, NSString *text, BOOL placeholder) {
    UIButtonConfiguration *config = button.configuration;
    config.subtitle = text;
    UIColor *color = placeholder ? UIColor.secondaryLabelColor : UIColor.labelColor;
    UIFontWeight weight = placeholder ? UIFontWeightRegular : UIFontWeightMedium;
    config.subtitleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = LSFont(UIFontTextStyleBody, weight, 30);
        result[NSForegroundColorAttributeName] = color;
        return result;
    };
    button.configuration = config;
}
static void LSSetEndpointCaption(UIButton *button, NSString *caption) {
    UIButtonConfiguration *config = button.configuration;
    if ([config.title isEqualToString:caption]) return;
    config.title = caption;
    button.configuration = config;
}
static UIButton *LSAddStopButton(void) {
    UIButtonConfiguration *config = UIButtonConfiguration.plainButtonConfiguration;
    config.title = @"Add stop";
    config.titlePadding = 2;
    config.baseForegroundColor = LSAccentTextColor();
    config.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    config.subtitleLineBreakMode = NSLineBreakByWordWrapping;
    config.contentInsets = NSDirectionalEdgeInsetsMake(10, 0, 10, 4);
    LSSquareCorners(config);
    config.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = LSFont(UIFontTextStyleBody, UIFontWeightSemibold, 30);
        return result;
    };
    config.subtitleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = LSFont(UIFontTextStyleFootnote, UIFontWeightRegular, 22);
        result[NSForegroundColorAttributeName] = UIColor.secondaryLabelColor;
        return result;
    };
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.configuration = config;
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:48].active = YES;
    return button;
}
static UIButton *LSRowIconButton(NSString *symbol, NSString *label) {
    UIButtonConfiguration *config = UIButtonConfiguration.plainButtonConfiguration;
    config.image = [UIImage systemImageNamed:symbol];
    config.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightSemibold];
    config.baseForegroundColor = UIColor.secondaryLabelColor;
    config.contentInsets = NSDirectionalEdgeInsetsZero;
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.configuration = config;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.accessibilityLabel = label;
    button.largeContentTitle = label;
    button.showsLargeContentViewer = YES;
    [button addInteraction:[[UILargeContentViewerInteraction alloc] init]];
    [NSLayoutConstraint activateConstraints:@[[button.widthAnchor constraintEqualToConstant:44], [button.heightAnchor constraintEqualToConstant:44]]];
    return button;
}
// Tag of a planner row's hairline, so it can move under the leg row that follows the place.
static const NSInteger kLSPlannerSeparatorTag = 0x1E95;
// One planner row: rail, the row's button, an optional trailing control and a hairline under it.
static UIView *LSPlannerRow(LSRouteRailView *rail, UIButton *button, UIView *accessory, BOOL separator) {
    UIView *row = [[UIView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:rail];
    [row addSubview:button];
    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
        [rail.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [rail.topAnchor constraintEqualToAnchor:row.topAnchor],
        [rail.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
        [button.leadingAnchor constraintEqualToAnchor:rail.trailingAnchor constant:8],
        [button.topAnchor constraintEqualToAnchor:row.topAnchor],
        [button.bottomAnchor constraintEqualToAnchor:row.bottomAnchor]
    ]];
    if (accessory) {
        [row addSubview:accessory];
        [constraints addObjectsFromArray:@[[accessory.leadingAnchor constraintEqualToAnchor:button.trailingAnchor constant:4],
                                           [accessory.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
                                           [accessory.centerYAnchor constraintEqualToAnchor:row.centerYAnchor]]];
    } else {
        [constraints addObject:[button.trailingAnchor constraintEqualToAnchor:row.trailingAnchor]];
    }
    if (separator) {
        UIView *line = LSSeparator();
        line.tag = kLSPlannerSeparatorTag;
        [row addSubview:line];
        [constraints addObjectsFromArray:@[[line.leadingAnchor constraintEqualToAnchor:button.leadingAnchor],
                                           [line.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
                                           [line.bottomAnchor constraintEqualToAnchor:row.bottomAnchor]]];
    }
    [NSLayoutConstraint activateConstraints:constraints];
    return row;
}

static UIButton *LSMenuChip(NSString *title, NSString *symbol) {
    UIButton *chip = LSChipButton(title, symbol);
    chip.showsMenuAsPrimaryAction = YES;
    return chip;
}
static void LSSetChipTitle(UIButton *chip, NSString *title) {
    UIButtonConfiguration *config = chip.configuration;
    config.title = title;
    chip.configuration = config;
    chip.accessibilityLabel = title;
}
// A choice with its value spelled out under the name ("Recorded / As timed").
static UIButton *LSSpeedChip(NSString *title, NSString *symbol, NSString *value) {
    UIButton *chip = LSChipButton(title, symbol);
    UIButtonConfiguration *config = chip.configuration;
    config.subtitle = value;
    config.imagePlacement = NSDirectionalRectEdgeLeading;
    config.imagePadding = 8;
    config.titlePadding = 1;
    config.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    config.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    config.contentInsets = NSDirectionalEdgeInsetsMake(10, 8, 10, 8);
    config.titleLineBreakMode = NSLineBreakByWordWrapping;
    config.subtitleLineBreakMode = NSLineBreakByWordWrapping;
    config.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = LSFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, 22);
        return result;
    };
    config.subtitleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = LSNumberFont(UIFontTextStyleCaption1, UIFontWeightMedium, 20);
        return result;
    };
    chip.configuration = config;
    return chip;
}
// A menu built when it opens, so menus that show current values cost nothing between taps.
static UIMenu *LSLiveMenu(NSString *title, UIMenuOptions options, UIMenu * _Nullable (^build)(void)) {
    UIDeferredMenuElement *element = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        completion(build().children ?: @[]);
    }];
    return [UIMenu menuWithTitle:title image:nil identifier:nil options:options children:@[element]];
}
static void LSSetChipSubtitle(UIButton *chip, NSString *subtitle) {
    UIButtonConfiguration *config = chip.configuration;
    if ([config.subtitle isEqualToString:subtitle]) return;
    config.subtitle = subtitle;
    chip.configuration = config;
}

// The row under a place that shows and sets how the leg leaving it is travelled: the path on
// the rail, the path and speed as text, and a menu.
static UIButton *LSLegButton(void) {
    UIButtonConfiguration *config = UIButtonConfiguration.plainButtonConfiguration;
    config.image = [UIImage systemImageNamed:@"chevron.up.chevron.down"];
    config.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleCaption2 scale:UIImageSymbolScaleSmall];
    config.imagePlacement = NSDirectionalRectEdgeTrailing;
    config.imagePadding = 4;
    config.baseForegroundColor = UIColor.secondaryLabelColor;
    config.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    config.titleLineBreakMode = NSLineBreakByWordWrapping;
    config.contentInsets = NSDirectionalEdgeInsetsMake(6, 0, 6, 4);
    LSSquareCorners(config);
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    LSCapSymbol(button);
    button.configuration = config;
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.titleLabel.numberOfLines = 0;
    button.showsMenuAsPrimaryAction = YES;
    button.accessibilityHint = @"Opens the path and speed for this part of the route.";
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    return button;
}
static char ls_legOwnKey;
static void LSSetLegText(UIButton *button, NSString *text, BOOL own) {
    UIButtonConfiguration *config = button.configuration;
    if ([config.title isEqualToString:text] && [objc_getAssociatedObject(button, &ls_legOwnKey) boolValue] == own) return;
    objc_setAssociatedObject(button, &ls_legOwnKey, @(own), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    config.title = text;
    // A leg set on its own reads like a choice; one that follows the route stays quiet.
    config.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = LSFont(UIFontTextStyleFootnote, own ? UIFontWeightSemibold : UIFontWeightMedium, 24);
        result[NSForegroundColorAttributeName] = own ? UIColor.labelColor : UIColor.secondaryLabelColor;
        return result;
    };
    button.configuration = config;
}

// How the leg leaving a place (From or a stop) is travelled, when it differs from the route.
// Kept on the place, so it moves with a stop that is moved and comes back with an undone removal.
@interface LSLegChoice : NSObject <NSCopying>
@property (nonatomic) MKDirectionsTransportType transport;   // 0: the route's path.
@property (nonatomic) double speedKmh;                       // NAN: the route's playback speed.
// A direct leg drawn on the map: the points between its two places, and where those were. See
// LSDrawingOf for when they count.
@property (nonatomic, copy, nullable) NSData *drawn;
@property (nonatomic, weak, nullable) MKPointAnnotation *drawnEnd;
@property (nonatomic) CLLocationCoordinate2D drawnFromAt, drawnToAt;
@property (nonatomic) double wait;                           // Seconds at this stop; NAN: like the others.
@property (nonatomic, copy, nullable) LSPlaceVisit *visit;   // What kind of place it is (#34),
@property (nonatomic) CLLocationCoordinate2D visitAt;        // and where the pin was then.
@end
@implementation LSLegChoice
- (instancetype)init {
    self = [super init];
    if (self) { _speedKmh = NAN; _wait = NAN; }
    return self;
}
- (id)copyWithZone:(NSZone *)zone {
    LSLegChoice *copy = [[self.class allocWithZone:zone] init];
    copy.transport = self.transport;
    copy.speedKmh = self.speedKmh;
    copy.drawn = self.drawn;
    copy.drawnEnd = self.drawnEnd;
    copy.drawnFromAt = self.drawnFromAt;
    copy.drawnToAt = self.drawnToAt;
    copy.wait = self.wait;
    copy.visit = self.visit;
    copy.visitAt = self.visitAt;
    return copy;
}
@end
static char ls_legChoiceKey;
static LSLegChoice *LSLegChoiceOf(MKPointAnnotation *place) {
    LSLegChoice *choice = objc_getAssociatedObject(place, &ls_legChoiceKey);
    if (!choice && place) {
        choice = [[LSLegChoice alloc] init];
        objc_setAssociatedObject(place, &ls_legChoiceKey, choice, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return choice;
}
// The paths in the order of the segments and menus.
static const NSInteger kLSPathTypeCount = 3;
static MKDirectionsTransportType LSPathTypeAt(NSInteger index) {
    return index == 2 ? LSTransportTypeDirect : (index == 1 ? MKDirectionsTransportTypeAutomobile : MKDirectionsTransportTypeWalking);
}
// Exact enough for places a few steps apart.
static double LSMetersApart(CLLocationCoordinate2D a, CLLocationCoordinate2D b) {
    return MKMetersBetweenMapPoints(MKMapPointForCoordinate(a), MKMapPointForCoordinate(b));
}
// What the location follows. Not "walking" or "driving": those are speeds.
static NSString *const kLSStraightLine = @"Straight line", *const kLSDrawnLine = @"Drawn line";
static NSString *LSPathName(MKDirectionsTransportType type) {
    if (type == LSTransportTypeDirect) return kLSStraightLine;
    return type == MKDirectionsTransportTypeAutomobile ? @"Roads" : @"Streets on foot";
}
static NSString *LSPathSymbol(MKDirectionsTransportType type) {
    if (type == LSTransportTypeDirect) return @"scribble";
    return type == MKDirectionsTransportTypeAutomobile ? @"car.fill" : @"figure.walk";
}
static NSString *LSLegSymbol(MKDirectionsTransportType type) {
    if (type == LSTransportTypeDirect) return @"arrow.up.right.circle.fill";
    return type == MKDirectionsTransportTypeAutomobile ? @"car.circle.fill" : @"figure.walk.circle.fill";
}
// The speed preset that goes with a path, for a leg set to a path of its own.
static double LSPresetForPath(MKDirectionsTransportType type) {
    return LSPresetSpeedKmh(type == MKDirectionsTransportTypeAutomobile ? LSTransportModeDriving : LSTransportModeWalking);
}
// A leg of a built route starts at the point where the one before it ended. Where that is not
// the place itself, but the next point is, the leg on its own starts at the place.
static LSRouteLegPath *LSLegFromPlace(LSRouteLegPath *path, CLLocationCoordinate2D place) {
    NSUInteger count = path.polyline.pointCount;
    if (count < 3) return path;
    CLLocationCoordinate2D first[2];
    [path.polyline getCoordinates:first range:NSMakeRange(0, 2)];
    double next = LSMetersApart(first[1], place);
    if (next >= 1 || LSMetersApart(first[0], place) <= next) return path;
    MKPolyline *line = [MKPolyline polylineWithPoints:path.polyline.points + 1 count:count - 1];
    return [LSRouteLegPath pathWithPolyline:line expectedTravelTime:path.expectedTravelTime transportType:path.transportType] ?: path;
}
static void LSSetDrawing(LSLegChoice *choice, NSData *points, CLLocationCoordinate2D from, CLLocationCoordinate2D to, MKPointAnnotation *end) {
    choice.drawn = points.length ? points : nil;
    choice.drawnEnd = end;
    choice.drawnFromAt = from;
    choice.drawnToAt = to;
}
// The points drawn for a leg, while it still joins the places it was drawn between: not after
// stops were reordered, nor once an end was moved to another part of town. Nudging a pin keeps them.
static NSData *LSDrawingOf(LSLegChoice *choice, CLLocationCoordinate2D from, MKPointAnnotation *end) {
    if (!choice.drawn.length || !end || choice.drawnEnd != end) return nil;
    double reach = MAX(150, LSMetersApart(choice.drawnFromAt, choice.drawnToAt));
    BOOL near = LSMetersApart(from, choice.drawnFromAt) <= reach && LSMetersApart(end.coordinate, choice.drawnToAt) <= reach;
    return near ? choice.drawn : nil;
}
static NSData *LSReversedPoints(NSData *points) {
    NSUInteger count = points.length / sizeof(CLLocationCoordinate2D);
    if (!count) return nil;
    NSMutableData *reversed = [NSMutableData dataWithLength:count * sizeof(CLLocationCoordinate2D)];
    const CLLocationCoordinate2D *from = points.bytes;
    CLLocationCoordinate2D *to = reversed.mutableBytes;
    for (NSUInteger index = 0; index < count; index++) to[index] = from[count - 1 - index];
    return reversed;
}
static double LSMetersToLine(MKPolyline *line, LSRouteCoordinate point, size_t *part) {
    NSUInteger count = line.pointCount;
    NSMutableData *points = [NSMutableData dataWithLength:count * sizeof(CLLocationCoordinate2D)];
    _Static_assert(sizeof(CLLocationCoordinate2D) == sizeof(LSRouteCoordinate), "both are a latitude and a longitude");
    [line getCoordinates:points.mutableBytes range:NSMakeRange(0, count)];
    return LSRouteMetersToLine(points.bytes, count, point, part);
}
// The points of a direct leg between its two places; nil for a straight line.
static NSData *LSPointsBetween(MKPolyline *line, CLLocationCoordinate2D from, CLLocationCoordinate2D to) {
    NSUInteger count = line.pointCount;
    NSMutableData *points = [NSMutableData dataWithLength:sizeof(CLLocationCoordinate2D) * count];
    CLLocationCoordinate2D *values = points.mutableBytes;
    [line getCoordinates:values range:NSMakeRange(0, count)];
    NSUInteger start = 0, end = count;
    while (start < end && LSMetersApart(values[start], from) < 0.1) start++;
    while (end > start && LSMetersApart(values[end - 1], to) < 0.1) end--;
    return end > start ? [points subdataWithRange:NSMakeRange(start * sizeof *values, (end - start) * sizeof *values)] : nil;
}
// Directions for one leg are reused while both of its ends and its path type stay the same.
static NSString *LSLegCacheKey(CLLocationCoordinate2D from, CLLocationCoordinate2D to, MKDirectionsTransportType type) {
    return [NSString stringWithFormat:@"%.6f,%.6f>%.6f,%.6f/%lu", from.latitude, from.longitude, to.latitude, to.longitude, (unsigned long)type];
}

// Marker symbols and colours for From, a stop and To.
// A, 1, 2, B: the same in the list, on the map and in the one-line summary.
static NSString *const kLSTargetSymbols[] = {@"a.circle.fill", @"plus.circle.fill", @"b.circle.fill"};
static UIColor *LSTargetColor(NSInteger target) {
    return target == LSEndpointFrom ? LSSuccessColor() : (target == LSEndpointStop ? LSWarningColor() : LSErrorColor());
}

#pragma mark - Map drawing

// The route converted to screen points for the draw-in, thinned to points at least 2 pt apart.
static UIBezierPath *LSTracePath(MKMapView *map, MKPolyline *polyline, CGFloat *length) {
    NSUInteger count = polyline.pointCount;
    if (count < 2) return nil;
    MKMapPoint *points = polyline.points;
    double world = MKMapSizeWorld.width;
    for (NSUInteger index = 0; index < count; index++) if (points[index].x < 0 || points[index].x > world) return nil; // Across the 180th meridian.
    NSUInteger stride = MAX((NSUInteger)1, count / 3000);
    UIBezierPath *path = [UIBezierPath bezierPath];
    CGPoint last = CGPointZero;
    CGFloat total = 0;
    for (NSUInteger index = 0; ; index = MIN(index + stride, count - 1)) {
        CGPoint point = [map convertCoordinate:MKCoordinateForMapPoint(points[index]) toPointToView:map];
        if (!isfinite(point.x) || !isfinite(point.y)) return nil;
        if (index == 0) {
            [path moveToPoint:point];
            last = point;
        } else {
            CGFloat step = hypot(point.x - last.x, point.y - last.y);
            if (step >= 2 || index == count - 1) {
                [path addLineToPoint:point];
                total += step;
                last = point;
            }
        }
        if (index == count - 1) break;
    }
    if (length) *length = total;
    return total >= 12 ? path : nil;
}
static CAShapeLayer *LSTraceLayer(UIBezierPath *path, UIColor *color, CGFloat width) {
    CAShapeLayer *layer = [CAShapeLayer layer];
    layer.path = path.CGPath;
    layer.strokeColor = color.CGColor;
    layer.fillColor = nil;
    layer.lineWidth = width;
    layer.lineCap = kCALineCapRound;
    layer.lineJoin = kCALineJoinRound;
    return layer;
}

#pragma mark - Background work

NSURL *LSWriteTrackFile(NSData *trackPoints, NSString *name, NSString *activity, NSString *format) {
    const LSTrackPoint *points = trackPoints.bytes;
    NSUInteger count = trackPoints.length / sizeof(LSTrackPoint);
    NSData *data = nil;
    if ([format isEqualToString:@"GPX"]) data = [LSTrackIO GPXDataForPoints:points count:count name:name activity:activity];
    else if ([format isEqualToString:@"TCX"]) data = [LSTrackIO TCXDataForPoints:points count:count name:name activity:activity];
    else data = [LSTrackIO FITDataForPoints:points count:count activity:activity];
    NSURL *folder = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"LSpoof Export"] isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    NSURL *file = [folder URLByAppendingPathComponent:[LSTrackIO safeFileName:name extension:format.lowercaseString]];
    return data && [data writeToURL:file atomically:YES] ? file : nil;
}

static NSURL *LSExportRoute(LSRoute *route, LSPlaybackOptions *options, NSString *format, double altitude) {
    double duration = [LSRouteSimulator estimatedDurationForRoute:route options:options];
    NSTimeInterval interval = isfinite(duration) && duration > 20000 ? duration / 20000 : 1.0;
    NSDate *start = options.recordedPace && route.recordedStartDate ? route.recordedStartDate : NSDate.date;
    double begin = floor(start.timeIntervalSince1970);
    NSMutableData *points = [NSMutableData data];
    [LSRouteSimulator enumerateSamplesForRoute:route options:options interval:interval block:^(NSTimeInterval time, CLLocationCoordinate2D coordinate, double speed, double distance, __unused CLLocationDirection heading) {
        // A real recorder has a gap here too.
        if ([LSRouteSimulator signalLostAt:distance onRoute:route options:options]) return;
        LSTrackPoint point = { begin + time, coordinate.latitude, coordinate.longitude, altitude + [LSRouteSimulator heightAt:distance onRoute:route], distance, speed };
        [points appendBytes:&point length:sizeof point];
    }];
    NSUInteger count = points.length / sizeof(LSTrackPoint);
    if (count < 2) return nil;
    // The file names one activity; with legs at their own speeds, the longest leg's. The
    // points themselves are timed leg by leg, like playback.
    double kmh = options.speedKmh, longest = -1;
    for (LSRouteLeg *leg in options.recordedPace ? @[] : route.legs) {
        double length = leg.endDistance - leg.startDistance;
        if (length > longest) { longest = length; kmh = leg.hasOwnSpeed ? leg.speedKmh : options.speedKmh; }
    }
    NSString *activity = options.recordedPace ? LSActivityForAverageKmh(route.distance / MAX(1, duration) * 3.6) : LSActivityForKmh(kmh);
    return LSWriteTrackFile(points, route.title, activity, format);
}

static LSRoute *LSRouteFromTrackFile(NSURL *url, LSTrack **trackOut, NSString **errorOut) {
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSNumber *size = nil;
    [url getResourceValue:&size forKey:NSURLFileSizeKey error:NULL];
    NSData *data = size.unsignedLongLongValue <= 64 * 1024 * 1024 ? [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:NULL] : nil;
    if (scoped) [url stopAccessingSecurityScopedResource];
    NSString *error = nil;
    LSTrack *track = data ? [LSTrackIO trackFromData:data fileName:url.lastPathComponent error:&error] : nil;
    if (!track) {
        if (errorOut) *errorOut = error ?: @"The file could not be read.";
        return nil;
    }
    NSUInteger count = track.count;
    const LSTrackPoint *points = track.points;
    NSMutableData *coordinates = [NSMutableData dataWithLength:count * sizeof(CLLocationCoordinate2D)];
    NSMutableData *times = track.hasTimes ? [NSMutableData dataWithLength:count * sizeof(double)] : nil;
    CLLocationCoordinate2D *coordinateBytes = coordinates.mutableBytes;
    double *timeBytes = times.mutableBytes;
    for (NSUInteger index = 0; index < count; index++) {
        coordinateBytes[index] = CLLocationCoordinate2DMake(points[index].latitude, points[index].longitude);
        if (timeBytes) timeBytes[index] = points[index].time - points[0].time;
    }
    MKDirectionsTransportType transport = [track.activity isEqualToString:@"driving"] ? MKDirectionsTransportTypeAutomobile : MKDirectionsTransportTypeWalking;
    NSDate *start = track.hasTimes && count ? [NSDate dateWithTimeIntervalSince1970:points[0].time] : nil;
    LSRoute *route = count ? [LSRoute routeWithCoordinates:coordinateBytes times:timeBytes count:count name:track.name transportType:transport startDate:start] : nil;
    if (!route || route.distance < 5) {
        if (errorOut) *errorOut = @"The track is too short to play back.";
        return nil;
    }
    if (trackOut) *trackOut = track;
    return route;
}

@implementation MapPickerViewController (LSRouteUI)

#pragma mark - Building the panels

- (void)buildRouteUI {
    self.endpoint = LSEndpointFrom;
    self.draftSpeedKmh = LSPresetSpeedKmh(LSTransportModeWalking);
    self.draftPaceMultiplier = 1;
    self.draftVariationSeed = LSNewVariationSeed();
    self.routeStops = [NSMutableArray array];
    self.routeFeedbackIsHint = YES;
    __weak typeof(self) weakSelf = self;

    // Playback instrument: first on the tab while a route plays or has just arrived.
    LSRouteInstrumentView *gauge = [[LSRouteInstrumentView alloc] init];
    self.routeInstrument = gauge;
    self.progressPercentLabel = gauge.percentLabel;
    self.progressLabel = gauge.detailLabel;
    self.liveSpeedRow = gauge.transportRow;
    self.liveSpeedLabel = gauge.speedLabel;
    self.slowerButton = gauge.slowerButton;
    self.fasterButton = gauge.fasterButton;
    [self.slowerButton addTarget:self action:@selector(slowerTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.fasterButton addTarget:self action:@selector(fasterTapped) forControlEvents:UIControlEventTouchUpInside];
    [gauge.playButton addTarget:self action:@selector(instrumentPlayPause) forControlEvents:UIControlEventTouchUpInside];
    gauge.speedLabel.increment = ^{ [weakSelf fasterTapped]; };
    gauge.speedLabel.decrement = ^{ [weakSelf slowerTapped]; };
    self.progressPanel = LSInsetPanel(gauge);
    self.progressPanel.hidden = YES;

    // From, stops and To on one connected rail, like a directions card.
    self.fromButton = LSEndpointButton(@"From");
    self.toButton = LSEndpointButton(@"To");
    [self.fromButton addTarget:self action:@selector(chooseEndpoint:) forControlEvents:UIControlEventTouchUpInside];
    [self.toButton addTarget:self action:@selector(chooseEndpoint:) forControlEvents:UIControlEventTouchUpInside];
    self.routeFromRail = [[LSRouteRailView alloc] initWithSymbol:kLSTargetSymbols[LSEndpointFrom] color:LSSuccessColor()];
    self.routeFromRail.lineBelow = YES;
    self.routeToRail = [[LSRouteRailView alloc] initWithSymbol:kLSTargetSymbols[LSEndpointTo] color:LSErrorColor()];
    self.routeToRail.lineAbove = YES;
    self.routeAddRail = [[LSRouteRailView alloc] initWithSymbol:@"plus.circle.fill" color:LSAccentColor()];
    self.routeAddRail.lineAbove = YES;
    self.routeAddRail.lineBelow = YES;
    self.stopsStack = LSStack(@[], 0);
    self.addStopButton = LSAddStopButton();
    self.addStopButton.accessibilityHint = @"Adds a place to pass through, where it is on the way from From to To. Up to 10 stops.";
    [self.addStopButton addTarget:self action:@selector(addStopTapped) forControlEvents:UIControlEventTouchUpInside];
    // With stops, a leg row under From and under each stop sets how that leg is travelled.
    self.fromVisitButton = LSRowIconButton(@"building.2", @"Type of place for From");
    self.toVisitButton = LSRowIconButton(@"building.2", @"Type of place for To");
    self.routeFromRow = LSPlannerRow(self.routeFromRail, self.fromButton, self.fromVisitButton, YES);
    self.routeFirstLegStack = LSStack(@[], 0);
    self.routeFailedLeg = -1;
    self.routeLegCache = [NSMutableDictionary dictionary];
    UIStackView *list = LSStack(@[self.routeFromRow, self.routeFirstLegStack, self.stopsStack,
                                  LSPlannerRow(self.routeAddRail, self.addStopButton, nil, YES),
                                  LSPlannerRow(self.routeToRail, self.toButton, self.toVisitButton, NO)], 0);
    [self buildVisitButtons];
    self.swapButton = LSIconButton(@"arrow.up.arrow.down", @"Reverse the route");
    self.swapButton.accessibilityHint = @"Swaps From and To and runs the stops backwards.";
    [self.swapButton addTarget:self action:@selector(swapEndpoints) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *endpointRow = LSRow(@[list, self.swapButton], 8);

    // What a map tap sets: a plain segmented control (the shell also moves it to To after From
    // is tapped). The rail beside From, the stops and To highlights the same choice.
    self.endpointSegment = [[LSSegments alloc] initWithItems:@[@"From", @"Stop", @"To"]];
    self.endpointSegment.translatesAutoresizingMaskIntoConstraints = NO;
    self.endpointSegment.selectedSegmentIndex = LSEndpointFrom;
    self.endpointSegment.accessibilityLabel = @"Map taps set";
    [self.endpointSegment.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [self.endpointSegment addTarget:self action:@selector(endpointSegmentTapped) forControlEvents:UIControlEventValueChanged];
    UIView *targets = self.endpointSegment;
    UILabel *targetTitle = LSSectionLabel(@"Map taps set");
    self.importButton = LSMenuChip(@"Import", @"square.and.arrow.down");
    self.importButton.accessibilityLabel = @"Import a route";
    self.importButton.accessibilityHint = @"Paste an Apple Maps, Google Maps or Waze link, or open a GPX, TCX or FIT file.";
    self.recordButton = LSChipButton(@"Record", @"record.circle");
    self.recordButton.accessibilityLabel = @"Record a route";
    self.recordButton.accessibilityHint = @"Records where the phone really goes, to save, export or replay.";
    [self.recordButton addTarget:self action:@selector(recordTapped) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *importRow = LSStack(@[LSAdaptiveRow(@[self.importButton, self.recordButton], 8)], 0);
    importRow.alignment = UIStackViewAlignmentLeading;
    // Shown while the planner is open over the route that is playing, to fold it away again.
    UIButton *done = LSTextButton(@"Done", nil);
    done.accessibilityHint = @"Folds the route back into one line.";
    [done addTarget:self action:@selector(closeRouteEditor) forControlEvents:UIControlEventTouchUpInside];
    self.routeEditHeader = LSRouteCollapsible(LSSectionHeader(@"Applied route", done));
    self.routeEditHeader.hidden = YES;
    UIStackView *endpointContent = LSStack(@[self.routeEditHeader, endpointRow, targetTitle, targets, importRow], 12);
    [endpointContent setCustomSpacing:16 afterView:endpointRow];
    [endpointContent setCustomSpacing:6 afterView:targetTitle];
    [endpointContent setCustomSpacing:14 afterView:targets];
    self.routeEndpointsCard = LSInsetPanel(endpointContent);

    // While the drafted route plays, the planner folds into this one line.
    self.routeTripLabel = LSLabel(@"", UIFontTextStyleSubheadline);
    self.routeTripLabel.font = LSFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, 28);
    self.routeTripLabel.numberOfLines = 0;
    [self.routeTripLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UIButton *edit = LSTextButton(@"Edit route", @"pencil");
    edit.accessibilityHint = @"Shows From, the stops and To again.";
    [edit setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [edit setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [edit addTarget:self action:@selector(openRouteEditor) forControlEvents:UIControlEventTouchUpInside];
    LSTraitStack *trip = LSRouteRow(@[self.routeTripLabel, edit], 10, UIStackViewAlignmentCenter, UIContentSizeCategoryAccessibilityMedium);
    // At Fill, the button's own width became that of the whole planner with very large text, even
    // while this card is hidden.
    trip.stackedAlignment = UIStackViewAlignmentLeading;
    // One VoiceOver element: the trip opens the editor; Pause or Resume is its action.
    trip.isAccessibilityElement = YES;
    trip.accessibilityTraits = UIAccessibilityTraitButton;
    trip.accessibilityHint = @"Shows From, the stops and To again.";
    trip.accessibilityUserInputLabels = @[@"Edit route", @"Trip"];
    trip.activated = ^{ [weakSelf openRouteEditor]; };
    // The place symbols are drawn into the text, so rebuild it for new sizes and appearances.
    trip.traitsChanged = ^{ [weakSelf updateTripSummary]; };
    self.routeTripRow = trip;
    self.routeTripCard = LSInsetPanel(trip);
    self.routeTripCard.hidden = YES;
    // In the panel over the map, pausing takes the footer's place, and this stands with the trip.
    self.sheetHold = LSButton(@"Hold here", @"stop.fill", NO);
    self.sheetHold.accessibilityHint = @"Stops movement and holds the current point.";
    [self.sheetHold addTarget:self action:@selector(holdHere) forControlEvents:UIControlEventTouchUpInside];
    self.sheetHold.hidden = YES;
    self.routeCardsStack = LSStack(@[[self buildRecordCard], self.progressPanel, self.routeTripCard, self.sheetHold, self.routeEndpointsCard], 14);
    self.routeEndpointsPanel = LSRouteCollapsible(self.routeCardsStack);

    // Status card: one line of guidance, progress of the lookup, errors with a way out, and the
    // result. The planner and the map hint already teach, so there is no large empty state.
    self.routeFeedbackIcon = [[UIImageView alloc] init];
    LSCapSymbol(self.routeFeedbackIcon);
    self.routeFeedbackIcon.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleSubheadline scale:UIImageSymbolScaleMedium];
    [self.routeFeedbackIcon setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [self.routeFeedbackIcon setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    self.routeSpinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.routeSpinner.hidesWhenStopped = YES;
    [self.routeSpinner setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    self.routeFeedback = LSLabel(@"", UIFontTextStyleSubheadline);
    self.routeFeedback.textColor = UIColor.secondaryLabelColor;
    self.routeFeedbackWrap = LSRouteCollapsible(LSRow(@[self.routeFeedbackIcon, self.routeSpinner, self.routeFeedback], 8));
    LSRouteStatView *distance = [[LSRouteStatView alloc] initHero:NO trailing:NO];
    LSRouteStatView *time = [[LSRouteStatView alloc] initHero:NO trailing:NO];
    LSRouteStatView *stops = [[LSRouteStatView alloc] initHero:NO trailing:NO];
    self.routeStats = @[distance, time, stops];
    // When the row runs short, the stop count wraps first and the distance last.
    [distance setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh + 1 forAxis:UILayoutConstraintAxisHorizontal];
    [stops setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh - 1 forAxis:UILayoutConstraintAxisHorizontal];
    UIView *stopsWrap = LSRouteCollapsible(stops);
    UIView *spacer = [[UIView alloc] init];
    [spacer setContentHuggingPriority:1 forAxis:UILayoutConstraintAxisHorizontal];
    LSTraitStack *statsRow = LSRouteRow(@[distance, time, stopsWrap, spacer], 20, UIStackViewAlignmentLastBaseline, UIContentSizeCategoryAccessibilityMedium);
    self.routeStatsWrap = LSRouteCollapsible(statsRow);
    self.routeSummary = LSLabel(@"", UIFontTextStyleSubheadline);
    self.routeSummary.textColor = UIColor.secondaryLabelColor;
    self.buildRouteButton = LSButton(@"Build route", @"point.topleft.down.to.point.bottomright.curvepath", NO);
    [self.buildRouteButton addTarget:self action:@selector(fetchRoute) forControlEvents:UIControlEventTouchUpInside];
    self.routeRecoveryButton = LSButton(@"Follow roads", @"car.fill", NO);
    self.routeRecoveryButton.hidden = YES;
    [self.routeRecoveryButton addTarget:self action:@selector(tryOtherPath) forControlEvents:UIControlEventTouchUpInside];
    self.finishButton = LSMenuChip(@"Finish in…", @"flag.checkered");
    self.finishButton.accessibilityHint = @"Sets the speed so the trip takes the time you choose, such as another app's arrival estimate.";
    self.shareButton = LSMenuChip(@"Share", @"square.and.arrow.up");
    self.shareButton.accessibilityLabel = @"Share or export the route";
    // A bookmark, like Share an icon people know; it fills once the route is saved (#20).
    self.saveRouteButton = LSChipButton(@"Save", @"bookmark");
    UIButtonConfiguration *saveConfig = self.saveRouteButton.configuration;
    saveConfig.title = nil;
    self.saveRouteButton.configuration = saveConfig;
    self.saveRouteButton.accessibilityLabel = @"Save route";
    self.saveRouteButton.accessibilityHint = @"Names this route and keeps it on the Saved tab.";
    self.saveRouteButton.showsLargeContentViewer = YES;
    self.saveRouteButton.largeContentTitle = @"Save route";
    [self.saveRouteButton addTarget:self action:@selector(saveCurrentRoute) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *tools = LSRow(@[self.finishButton, self.shareButton, self.saveRouteButton], 8);
    UIStackView *toolsWrap = LSStack(@[tools], 0);
    toolsWrap.alignment = UIStackViewAlignmentLeading;
    self.routeToolsWrap = LSRouteCollapsible(toolsWrap);
    // Shown over a route that stopped part-way: after a relaunch, or Stop and hold (#20).
    self.resumeRouteButton = LSButton(@"Resume route", @"play.fill", NO);
    self.resumeRouteButton.hidden = YES;
    self.resumeRouteButton.accessibilityHint = @"Goes on from where the route stopped, with the speed and motion it had.";
    [self.resumeRouteButton addTarget:self action:@selector(resumeStoppedRoute) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *status = LSStack(@[self.routeStatsWrap, self.routeSummary, self.routeFeedbackWrap, self.resumeRouteButton,
                                    self.buildRouteButton, self.routeRecoveryButton, self.routeToolsWrap], 12);
    [status setCustomSpacing:4 afterView:self.routeStatsWrap];
    UIView *statusCard = LSInsetPanel(status);
    self.routeStatusCard = statusCard;
    self.routeStatusStack = status;
    self.routeStatusButtons = @[self.resumeRouteButton, self.buildRouteButton, self.routeRecoveryButton];

    // How it plays: path geometry, then speed and motion.
    self.profileSegment = [[LSSegments alloc] initWithItems:@[LSPathName(LSPathTypeAt(0)), LSPathName(LSPathTypeAt(1)), LSPathName(LSPathTypeAt(2))]];
    self.profileSegment.apportionsSegmentWidthsByContent = YES;
    self.profileSegment.selectedSegmentIndex = 0;
    self.profileSegment.accessibilityLabel = @"Follow";
    [self.profileSegment.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [self.profileSegment addTarget:self action:@selector(profileChanged) forControlEvents:UIControlEventValueChanged];
    // For a straight line: bends it round corners, tap by tap on the map (#34).
    self.drawPathButton = LSMenuChip(@"Draw on the map", @"scribble");
    self.drawPathButton.showsMenuAsPrimaryAction = NO;
    self.drawPathButton.accessibilityHint = @"Tap points on the map to shape the line, such as through a building.";
    [self.drawPathButton addTarget:self action:@selector(drawPathTapped) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *drawWrap = LSStack(@[self.drawPathButton], 0);
    drawWrap.alignment = UIStackViewAlignmentLeading;
    drawWrap.hidden = YES;
    self.speedView = [[LSSpeedView alloc] init];
    self.speedView.chosen = ^(double kmh, BOOL tapped) { [weakSelf useSpeed:kmh tapped:tapped]; };
    self.speedView.previewed = ^(double kmh) { [weakSelf previewSpeed:kmh]; };
    self.speedView.typingChanged = ^{ [weakSelf makeRoomForKeyboard]; };
    self.speedView.settled = ^{ [weakSelf updateRouteStatus]; };
    UIButton *recorded = LSSpeedChip(@"Recorded", @"clock.arrow.circlepath", @"As timed");
    recorded.accessibilityHint = @"Plays the file at the pace it was recorded, including its pauses.";
    [recorded addTarget:self action:@selector(recordedPaceTapped) forControlEvents:UIControlEventTouchUpInside];
    self.recordedChip = recorded;
    UIStackView *recordedWrap = LSStack(@[recorded], 0);
    recordedWrap.alignment = UIStackViewAlignmentLeading;
    recordedWrap.hidden = YES;
    self.motionButton = LSMenuChip(@"Steady speed", @"speedometer");
    self.motionButton.accessibilityHint = @"Choose whether the location speeds up, brakes and slows for turns like a real trip.";
    self.waitButton = LSMenuChip(@"No wait at stops", @"hourglass");
    self.waitButton.accessibilityHint = @"How long to stay at each stop before moving on.";
    LSTraitStack *motionRow = LSRouteRow(@[self.motionButton, self.waitButton], 8, UIStackViewAlignmentCenter, UIContentSizeCategoryExtraExtraLarge);
    // Two equal halves of the card, so a long choice ("No wait at stops") wraps in its half
    // on a narrow card (the landscape side panel) instead of being cut off.
    motionRow.distribution = UIStackViewDistributionFillEqually;
    LSSetChipWraps(self.motionButton);
    LSSetChipWraps(self.waitButton);
    UIStackView *motionWrap = LSStack(@[motionRow], 0);
    UILabel *pathTitle = LSSectionLabel(@"Follow"), *speedTitle = LSSectionLabel(@"Speed");
    // Path and its drawing button in one stack, so the space under them stays the same either way.
    UIStackView *path = LSStack(@[self.profileSegment, drawWrap], 10);
    UIStackView *options = LSStack(@[pathTitle, path, speedTitle, self.speedView, recordedWrap, motionWrap, [self buildRoadsRow]], 12);
    [options setCustomSpacing:6 afterView:pathTitle];
    [options setCustomSpacing:18 afterView:path];
    [options setCustomSpacing:6 afterView:speedTitle];
    UIView *optionsCard = LSInsetPanel(options);

    // Also the cue to re-resolve the route overlay colours when the appearance changes.
    LSTraitStack *details = [[LSTraitStack alloc] initWithArrangedSubviews:@[statusCard, optionsCard]];
    details.translatesAutoresizingMaskIntoConstraints = NO;
    details.axis = UILayoutConstraintAxisVertical;
    details.spacing = 14;
    details.traitsChanged = ^{ [weakSelf restyleRouteOverlays]; };
    self.routeDetailsStack = details;
    self.routeDetailsPanel = LSRouteCollapsible(details);

    // Built each time they open, from the current values, instead of on every refresh.
    self.motionButton.menu = LSLiveMenu(@"Motion", 0, ^UIMenu *{ return [weakSelf motionMenu]; });
    self.waitButton.menu = LSLiveMenu(@"Wait at each stop", UIMenuOptionsSingleSelection, ^UIMenu *{ return [weakSelf waitMenu]; });
    self.finishButton.menu = LSLiveMenu(@"Arrive on time", 0, ^UIMenu *{ return [weakSelf finishMenu]; });
    self.shareButton.menu = LSLiveMenu(@"Share route", 0, ^UIMenu *{ return [weakSelf shareMenu]; });
    self.importButton.menu = [self importMenu];
    [self rebuildStopRows];
}

- (void)restoreRoute {
    LSSessionController *session = LSSessionController.shared;
    LSRoute *route = session.retainedRoute;
    if (!route || route.pointCount < 2) return;
    self.fetchedRoute = route;
    [self setRouteLine:route.polyline];
    NSArray<LSRouteWaypoint *> *waypoints = route.waypoints;
    LSRouteWaypoint *first = waypoints.firstObject, *last = waypoints.lastObject;
    self.startPin = [[LSStartAnnotation alloc] init];
    self.startPin.coordinate = first ? first.coordinate : route.coordinates[0];
    self.startPin.title = @"From";
    self.startPin.subtitle = first.name;
    self.endPin = [[LSDestinationAnnotation alloc] init];
    self.endPin.coordinate = last ? last.coordinate : route.coordinates[route.pointCount - 1];
    self.endPin.title = @"To";
    self.endPin.subtitle = last.name;
    [self.routeStops removeAllObjects];
    for (NSUInteger index = 1; index + 1 < waypoints.count; index++) {
        LSStopAnnotation *stop = [[LSStopAnnotation alloc] init];
        stop.coordinate = waypoints[index].coordinate;
        stop.subtitle = waypoints[index].name;
        LSLegChoiceOf(stop).wait = waypoints[index].wait;
        [self storeVisit:waypoints[index].visit ofPlace:stop];
        [self.routeStops addObject:stop];
    }
    [self storeVisit:first.visit ofPlace:self.startPin];
    [self storeVisit:last.visit ofPlace:self.endPin];
    [self renumberStops];
    LSPlaybackOptions *options = LSRouteSimulator.shared.options;
    self.draftSpeedKmh = options.speedKmh;
    self.draftRecordedPace = options.recordedPace && route.hasTiming;
    self.draftPaceMultiplier = options.paceMultiplier;
    // While it plays, that is what counts: Faster on the floating button, or a schedule made with
    // other settings.
    if (LSRouteSimulator.shared.isSimulating) [self adoptSettingsOfOptions:options roads:!route.fromTrack];
    [self setRoutePathType:route.transportType];
    [self adoptLegsOfRoute:route];
    self.tab = LSPickerTabRoute;
    self.tabs.selectedSegmentIndex = self.tab;
    self.endpointSegment.selectedSegmentIndex = LSEndpointTo;
    self.endpoint = LSEndpointTo;
    [self.mapView addAnnotations:@[self.startPin, self.endPin]];
    [self.mapView addAnnotations:self.routeStops];
    [self addRouteOverlays];
    [self focusMapOnRect:self.routePolyline.boundingMapRect animated:NO];
    NSString *held = session.resumeOffer ? kLSStoppedHint : @"Route retained. Replay it when you’re ready.";
    [self setRouteFeedback:LSRouteSimulator.shared.isSimulating ? @"The applied route keeps moving when you close the picker." : held
                      tone:LSRouteToneInfo];
    [self rebuildStopRows];
    [self updateRouteUI];
}

#pragma mark - Legs

// The places each leg leaves from: From, then every stop. Empty until From and To are set.
- (NSArray<MKPointAnnotation *> *)legDepartures {
    if (!self.startPin || !self.endPin) return @[];
    NSMutableArray<MKPointAnnotation *> *places = [NSMutableArray arrayWithObject:self.startPin];
    [places addObjectsFromArray:self.routeStops];
    return places;
}

- (MKDirectionsTransportType)routePathType {
    return LSPathTypeAt(self.profileSegment.selectedSegmentIndex);
}

- (void)setRoutePathType:(MKDirectionsTransportType)type {
    self.routePathIndex = type == LSTransportTypeDirect ? 2 : (type == MKDirectionsTransportTypeAutomobile ? 1 : 0);
    self.profileSegment.selectedSegmentIndex = self.routePathIndex;
}

// The place a leg leads to.
- (nullable MKPointAnnotation *)arrivalOfLeg:(NSUInteger)leg {
    NSArray<MKPointAnnotation *> *places = [self legDepartures];
    return leg + 1 < places.count ? places[leg + 1] : self.endPin;
}

- (LSLegChoice *)choiceForLeg:(NSUInteger)leg {
    NSArray<MKPointAnnotation *> *places = [self legDepartures];
    return leg < places.count ? LSLegChoiceOf(places[leg]) : nil;
}

- (MKDirectionsTransportType)pathTypeForLeg:(NSUInteger)leg {
    MKDirectionsTransportType own = [self choiceForLeg:leg].transport;
    return own ? own : [self routePathType];
}

// km/h the leg plays at: its own speed, or the route's.
- (double)speedForLeg:(NSUInteger)leg {
    double own = [self choiceForLeg:leg].speedKmh;
    return isfinite(own) ? own : self.draftSpeedKmh;
}

- (NSArray<NSNumber *> *)draftLegTypes {
    NSMutableArray<NSNumber *> *types = [NSMutableArray array];
    for (NSUInteger leg = 0; leg < [self legDepartures].count; leg++) [types addObject:@([self pathTypeForLeg:leg])];
    return types;
}

- (NSArray<NSNumber *> *)draftLegSpeeds {
    NSMutableArray<NSNumber *> *speeds = [NSMutableArray array];
    for (MKPointAnnotation *place in [self legDepartures]) [speeds addObject:@(LSLegChoiceOf(place).speedKmh)];
    return speeds;
}

// "From to Stop 1", "Stop 2 to To".
- (NSString *)titleForLeg:(NSUInteger)leg {
    NSUInteger count = self.routeStops.count + 2;
    return [NSString stringWithFormat:@"%@ to %@", [self legName:leg count:count], [self legName:leg + 1 count:count]];
}

- (NSString *)summaryForLeg:(NSUInteger)leg spoken:(BOOL)spoken {
    double kmh = [self speedForLeg:leg];
    NSString *path = [self drawnPointsForLeg:leg] ? kLSDrawnLine : LSPathName([self pathTypeForLeg:leg]);
    BOOL limits = [self followsLimitsOnPath:[self pathTypeForLeg:leg] speed:kmh];
    if (spoken) {
        BOOL routeSpeed = !isfinite([self choiceForLeg:leg].speedKmh);
        return [NSString stringWithFormat:@"%@, %@%@", path, limits ? [self limitsPhrase] : LSSpokenSpeed(kmh), routeSpeed ? @", the route speed" : @""];
    }
    return [NSString stringWithFormat:@"%@ · %@", path, limits ? @"speed limits" : LSSpeedText(kmh)];
}

// The planner's leg choices from a built route, e.g. the retained one when the picker opens.
- (void)adoptLegsOfRoute:(LSRoute *)route {
    NSArray<MKPointAnnotation *> *places = [self legDepartures];
    if (route.legs.count != places.count) return;
    for (NSUInteger leg = 0; leg < places.count; leg++) {
        LSRouteLeg *built = route.legs[leg];
        LSLegChoice *choice = LSLegChoiceOf(places[leg]);
        choice.transport = built.transportType != route.transportType ? built.transportType : 0;
        choice.speedKmh = built.speedKmh;
        LSRouteLegPath *path = [route pathForLegAtIndex:leg];
        MKPointAnnotation *arrival = [self arrivalOfLeg:leg];
        CLLocationCoordinate2D from = places[leg].coordinate, to = arrival.coordinate;
        if (leg > 0) path = LSLegFromPlace(path, from);
        if (built.transportType == LSTransportTypeDirect) {
            LSSetDrawing(choice, path ? LSPointsBetween(path.polyline, from, to) : nil, from, to, arrival);
        } else if (path) {
            // Its directions are already known; changing another leg reuses them.
            [self cacheLegPath:path from:from to:to];
        }
    }
}

- (void)cacheLegPath:(LSRouteLegPath *)path from:(CLLocationCoordinate2D)from to:(CLLocationCoordinate2D)to {
    if (!path) return;
    if (!self.routeLegCache) self.routeLegCache = [NSMutableDictionary dictionary];
    // Enough for every leg of a few drafts in both path types.
    if (self.routeLegCache.count >= 64) [self.routeLegCache removeAllObjects];
    self.routeLegCache[LSLegCacheKey(from, to, path.transportType)] = path;
}

// Only the leg's settings; the route is built again by the caller.
- (void)usePath:(MKDirectionsTransportType)type forLeg:(NSUInteger)leg {
    LSLegChoice *choice = [self choiceForLeg:leg];
    MKDirectionsTransportType routeType = [self routePathType], previous = choice.transport;
    // Getting into or out of the car, compared with the route.
    BOOL (^changesCar)(MKDirectionsTransportType) = ^BOOL(MKDirectionsTransportType path) {
        return (path == MKDirectionsTransportTypeAutomobile) != (routeType == MKDirectionsTransportTypeAutomobile);
    };
    // The speed that came with the path the leg had goes with it.
    if (previous && changesCar(previous) && fabs(choice.speedKmh - LSPresetForPath(previous)) < 0.01) choice.speedKmh = NAN;
    choice.transport = type == routeType ? 0 : type;
    // Getting out of the car means walking speed too; the speed can still be changed.
    if (changesCar(type) && !isfinite(choice.speedKmh)) choice.speedKmh = LSPresetForPath(type);
}

- (void)setLeg:(NSUInteger)leg pathType:(MKDirectionsTransportType)type {
    BOOL drew = [self keepDrawing];
    if (![self choiceForLeg:leg]) return;
    if ([self pathTypeForLeg:leg] == type) {
        if (drew) [self rebuildAfterDrawing];
        return;
    }
    [self willEditRoute:@"changed a leg’s path"];
    [self usePath:type forLeg:leg];
    LSHapticSelection();
    LSAnnounce([NSString stringWithFormat:@"%@: %@.", [self titleForLeg:leg], [self summaryForLeg:leg spoken:YES]]);
    // Only this leg is looked up again; the others come from the cache.
    BOOL refetch = self.startPin && self.endPin;
    [self invalidateRouteDraft];
    [self refreshLegRows];
    [self updateRouteUI];
    if (refetch) [self fetchRoute];
}

- (void)setLeg:(NSUInteger)leg speed:(double)kmh {
    LSLegChoice *choice = [self choiceForLeg:leg];
    if (!choice) return;
    if (isfinite(kmh) && (kmh < 1 || kmh > 500)) return;
    BOOL same = isfinite(kmh) ? isfinite(choice.speedKmh) && fabs(choice.speedKmh - kmh) < 0.01 : !isfinite(choice.speedKmh);
    if (same) return;
    [self willEditRoute:@"changed a leg’s speed"];
    choice.speedKmh = kmh;
    LSHapticSelection();
    [self applyLegSpeedsToDraft];
    NSString *message = [NSString stringWithFormat:@"%@: %@.", [self titleForLeg:leg], [self summaryForLeg:leg spoken:YES]];
    if ([self isPlayingDraft]) [self setRouteFeedback:[NSString stringWithFormat:@"%@ at %@ now.", [self titleForLeg:leg], LSSpeedText([self speedForLeg:leg])] tone:LSRouteToneInfo];
    LSAnnounce(message);
    [self refreshLegRows];
    [self updateRouteUI];
}

// A speed change needs no directions: the built route takes the new speeds, and when it is
// the one playing, playback carries on from where it is at the new speed.
// Limits and traffic count at the Drive speed: for the whole route where everything that follows its speed
// is on roads, otherwise for the legs that are. The leg to the door goes on walking.
- (NSString *)driveOnRoads {
    double drive = LSPresetSpeedKmh(LSTransportModeDriving);
    [self willEditRoute:kLSSpeedEdit scope:LSRouteEditSpeed];
    self.draftRecordedPace = NO;
    NSUInteger count = [self legDepartures].count;
    BOOL follows = count == 0, walks = NO;
    for (NSUInteger leg = 0; leg < count; leg++) {
        if (isfinite([self choiceForLeg:leg].speedKmh)) continue;
        follows = YES;
        walks = walks || [self pathTypeForLeg:leg] != MKDirectionsTransportTypeAutomobile;
    }
    if (follows && !walks) { self.draftSpeedKmh = drive; return @"The speed is Drive now."; }
    for (NSUInteger leg = 0; leg < count; leg++) if ([self pathTypeForLeg:leg] == MKDirectionsTransportTypeAutomobile) [self choiceForLeg:leg].speedKmh = drive;
    [self applyLegSpeedsToDraft];
    [self refreshLegRows];
    return @"Legs on roads go at Drive now.";
}
- (void)applyLegSpeedsToDraft {
    LSRoute *route = self.fetchedRoute;
    NSArray<NSNumber *> *speeds = [self draftLegSpeeds];
    if (!route || route.fromTrack || route.legs.count != speeds.count) return;
    // Also one that was stopped or has arrived, which would otherwise no longer be resumed or replayed.
    BOOL applied = route == LSSessionController.shared.retainedRoute;
    LSRoute *updated = [route routeWithLegSpeeds:speeds];
    if (!updated) return;
    // Should the applied route not take it, the draft now differs and can replace it.
    if (applied && ![LSSessionController.shared updatePlayingRoute:updated]) self.routeDraftChanged = YES;
    self.fetchedRoute = updated;
}

// After the playing route changed under the picker (a leg sped up from the controls), the
// draft follows it.
- (void)followPlayingRoute {
    LSRoute *playing = LSSessionController.shared.retainedRoute;
    if (!playing || playing == self.fetchedRoute || ![playing hasSamePathAs:self.fetchedRoute]) return;
    self.fetchedRoute = playing;
    [self adoptLegsOfRoute:playing];
    [self refreshLegRows];
}

- (UIMenu *)menuForLeg:(NSUInteger)leg {
    __weak typeof(self) weakSelf = self;
    MKDirectionsTransportType routeType = [self routePathType], type = [self pathTypeForLeg:leg];
    NSMutableArray<UIMenuElement *> *paths = [NSMutableArray array];
    for (NSInteger index = 0; index < kLSPathTypeCount; index++) {
        MKDirectionsTransportType option = LSPathTypeAt(index);
        UIAction *action = [UIAction actionWithTitle:LSPathName(option) image:[UIImage systemImageNamed:LSPathSymbol(option)]
                                          identifier:nil handler:^(__unused UIAction *item) { [weakSelf setLeg:leg pathType:option]; }];
        action.state = type == option ? UIMenuElementStateOn : UIMenuElementStateOff;
        action.subtitle = option == routeType ? @"Same as the route" : (type == option ? @"This leg only"
            : (option == LSTransportTypeDirect ? @"Off the streets" : @"Looks up this leg again"));
        [paths addObject:action];
    }
    LSLegChoice *choice = [self choiceForLeg:leg];
    double own = choice.speedKmh;
    NSMutableArray<UIMenuElement *> *speeds = [NSMutableArray array];
    UIAction *route = [UIAction actionWithTitle:[NSString stringWithFormat:@"Route speed (%@)", [self followsLimitsOnPath:type speed:self.draftSpeedKmh] ? @"speed limits" : LSSpeedText(self.draftSpeedKmh)]
                                          image:[UIImage systemImageNamed:@"speedometer"] identifier:nil
                                        handler:^(__unused UIAction *item) { [weakSelf setLeg:leg speed:NAN]; }];
    route.subtitle = @"The speed set for the whole route";
    route.state = isfinite(own) ? UIMenuElementStateOff : UIMenuElementStateOn;
    [speeds addObject:route];
    BOOL preset = NO;
    for (NSUInteger index = 0; index < kLSSpeedModeCount; index++) {
        double kmh = LSPresetSpeedKmh(kLSSpeedModes[index]);
        NSString *value = [self followsLimitsOnPath:type speed:kmh] ? @"speed limits" : LSSpeedText(kmh);
        UIAction *action = [UIAction actionWithTitle:[NSString stringWithFormat:@"%@ · %@", LSSpeedModeName(kLSSpeedModes[index]), value] image:nil identifier:nil
                                             handler:^(__unused UIAction *item) { [weakSelf setLeg:leg speed:kmh]; }];
        BOOL on = isfinite(own) && fabs(own - kmh) < 0.01;
        preset = preset || on;
        action.state = on ? UIMenuElementStateOn : UIMenuElementStateOff;
        [speeds addObject:action];
    }
    UIAction *custom = [UIAction actionWithTitle:isfinite(own) && !preset ? [NSString stringWithFormat:@"Custom (%@)…", LSSpeedText(own)] : @"Custom…"
                                           image:[UIImage systemImageNamed:@"slider.horizontal.3"] identifier:nil
                                         handler:^(__unused UIAction *item) { [weakSelf enterSpeedForLeg:leg]; }];
    custom.state = isfinite(own) && !preset ? UIMenuElementStateOn : UIMenuElementStateOff;
    [speeds addObject:custom];
    UIMenu *pathMenu = [UIMenu menuWithTitle:@"Follow" image:nil identifier:nil options:UIMenuOptionsDisplayInline | UIMenuOptionsSingleSelection children:paths];
    UIMenu *speedMenu = [UIMenu menuWithTitle:@"Speed on this leg" image:nil identifier:nil options:UIMenuOptionsDisplayInline | UIMenuOptionsSingleSelection children:speeds];
    UIMenu *drawMenu = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:[self drawActionsForLeg:leg]];
    return [UIMenu menuWithTitle:[self titleForLeg:leg] children:@[pathMenu, drawMenu, speedMenu]];
}

// Asks for a speed in the shown units and hands back km/h.
- (void)askForSpeed:(NSString *)title help:(NSString *)help label:(NSString *)label current:(double)current save:(void (^)(double kmh))save {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:help preferredStyle:UIAlertControllerStyleAlert];
    NSString *initial = LSSpeedFieldText(current);
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.keyboardType = UIKeyboardTypeDecimalPad;
        field.text = initial;
        field.placeholder = LSSpeedUnit();
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.accessibilityLabel = [NSString stringWithFormat:@"%@ in %@", label, LSSpokenSpeedUnit()];
    }];
    // The field shows a rounded speed. Left as it is, the speed stays exactly what it was.
    double shown = LSParseDecimal(initial, NSLocale.currentLocale).doubleValue;
    BOOL (^unchanged)(NSNumber *) = ^BOOL(NSNumber *number) { return fabs(number.doubleValue - shown) < 1e-9; };
    __weak UIAlertController *weakAlert = alert;
    UIAlertAction *confirm = [UIAlertAction actionWithTitle:@"Set speed" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSNumber *number = LSParseDecimal(weakAlert.textFields.firstObject.text, NSLocale.currentLocale);
        if (number) save(unchanged(number) ? current : LSKmhFromTypedSpeed(number.doubleValue));
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:confirm];
    alert.preferredAction = confirm;
    [self validateAlert:alert action:confirm valid:^BOOL(NSNumber *number) { return unchanged(number) || LSTypedSpeedIsValid(number.doubleValue); }
                   help:help error:[NSString stringWithFormat:@"Enter a number from %@.", LSSpeedRangeText()]];
    [self presentViewController:alert animated:LSMapAnimationsEnabled() completion:nil];
}

- (void)enterSpeedForLeg:(NSUInteger)leg {
    __weak typeof(self) weakSelf = self;
    [self askForSpeed:[self titleForLeg:leg] help:[NSString stringWithFormat:@"Enter a speed from %@ for this leg. The other legs keep theirs.", LSSpeedRangeText()]
                label:@"Speed on this leg" current:[self speedForLeg:leg] save:^(double kmh) { [weakSelf setLeg:leg speed:kmh]; }];
}

#pragma mark - Direct and drawn legs (#34)

// The points drawn for a leg that takes a direct path; nil for a straight line and any other path.
- (nullable NSData *)drawnPointsForLeg:(NSUInteger)leg {
    NSArray<MKPointAnnotation *> *places = [self legDepartures];
    if (leg >= places.count || [self pathTypeForLeg:leg] != LSTransportTypeDirect) return nil;
    return LSDrawingOf(LSLegChoiceOf(places[leg]), places[leg].coordinate, [self arrivalOfLeg:leg]);
}

- (nullable LSRouteLegPath *)directPathForLeg:(NSUInteger)leg {
    NSArray<MKPointAnnotation *> *places = [self legDepartures];
    if (leg >= places.count) return nil;
    CLLocationCoordinate2D from = places[leg].coordinate, to = [self arrivalOfLeg:leg].coordinate;
    NSMutableData *points = [NSMutableData dataWithBytes:&from length:sizeof from];
    NSData *drawn = [self drawnPointsForLeg:leg];
    if (drawn) [points appendData:drawn];
    [points appendBytes:&to length:sizeof to];
    MKPolyline *line = [MKPolyline polylineWithCoordinates:points.mutableBytes count:points.length / sizeof(CLLocationCoordinate2D)];
    return [LSRouteLegPath pathWithPolyline:line expectedTravelTime:0 transportType:LSTransportTypeDirect];
}

- (void)drawLeg:(NSUInteger)leg {
    [self finishDrawing];
    NSArray<MKPointAnnotation *> *places = [self legDepartures];
    if (leg >= places.count || self.fetchedRoute.fromTrack) return;
    [self beginDrawingFrom:places[leg] to:[self arrivalOfLeg:leg] points:[self drawnPointsForLeg:leg] title:[self titleForLeg:leg]];
}

- (void)straightenLeg:(NSUInteger)leg {
    [self keepDrawing];
    if (![self drawnPointsForLeg:leg]) return;
    [self willEditRoute:@"made the path straight"];
    [self choiceForLeg:leg].drawn = nil;
    LSHapticSelection();
    [self rebuildAfterDrawing];
}

- (NSArray<UIAction *> *)drawActionsForLeg:(NSUInteger)leg {
    __weak typeof(self) weakSelf = self;
    BOOL drawn = [self drawnPointsForLeg:leg] != nil;
    UIAction *draw = [UIAction actionWithTitle:drawn ? @"Edit the drawing…" : @"Draw on the map…" image:[UIImage systemImageNamed:@"hand.draw"] identifier:nil
                                       handler:^(__unused UIAction *item) { [weakSelf drawLeg:leg]; }];
    draw.subtitle = @"Tap the line yourself, indoors too";
    if (!drawn) return @[draw];
    UIAction *straight = [UIAction actionWithTitle:@"Make it straight" image:[UIImage systemImageNamed:@"line.diagonal"] identifier:nil
                                           handler:^(__unused UIAction *item) { [weakSelf straightenLeg:leg]; }];
    return @[draw, straight];
}

- (NSArray<NSNumber *> *)directLegs {
    NSMutableArray<NSNumber *> *legs = [NSMutableArray array];
    for (NSUInteger leg = 0; leg < [self legDepartures].count; leg++) if ([self pathTypeForLeg:leg] == LSTransportTypeDirect) [legs addObject:@(leg)];
    return legs;
}

// With one direct leg and nothing drawn yet the button draws at once; otherwise it is a menu.
- (void)updateDrawButton {
    NSArray<NSNumber *> *legs = self.fetchedRoute.fromTrack ? @[] : [self directLegs];
    self.drawPathButton.superview.hidden = legs.count == 0;
    BOOL drawn = NO;
    for (NSNumber *leg in legs) drawn = drawn || [self drawnPointsForLeg:leg.unsignedIntegerValue];
    // Once drawn it is no straight line any more.
    NSString *line = drawn && [self routePathType] == LSTransportTypeDirect ? kLSDrawnLine : kLSStraightLine;
    if (![[self.profileSegment titleForSegmentAtIndex:2] isEqualToString:line]) [self.profileSegment setTitle:line forSegmentAtIndex:2];
    if (!legs.count) return;
    LSSetChipTitle(self.drawPathButton, drawn ? @"Edit the drawing" : @"Draw on the map");
    BOOL menu = drawn || legs.count > 1;
    if (menu == self.drawPathButton.showsMenuAsPrimaryAction) return;
    __weak typeof(self) weakSelf = self;
    self.drawPathButton.showsMenuAsPrimaryAction = menu;
    self.drawPathButton.menu = menu ? LSLiveMenu(@"Draw on the map", 0, ^UIMenu *{ return [weakSelf drawMenu]; }) : nil;
}

- (UIMenu *)drawMenu {
    NSArray<NSNumber *> *legs = [self directLegs];
    if (legs.count == 1) return [UIMenu menuWithTitle:@"Draw on the map" children:[self drawActionsForLeg:legs.firstObject.unsignedIntegerValue]];
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
    for (NSNumber *leg in legs) {
        NSUInteger index = leg.unsignedIntegerValue;
        [items addObject:[UIMenu menuWithTitle:[self titleForLeg:index] image:nil identifier:nil options:UIMenuOptionsDisplayInline children:[self drawActionsForLeg:index]]];
    }
    return [UIMenu menuWithTitle:@"Draw on the map" children:items];
}

- (void)drawPathTapped {
    NSNumber *leg = [self directLegs].firstObject;
    if (leg) [self drawLeg:leg.unsignedIntegerValue];
}

- (BOOL)storeDrawnPoints:(NSData *)points from:(MKPointAnnotation *)from to:(MKPointAnnotation *)to {
    NSUInteger leg = [[self legDepartures] indexOfObjectIdenticalTo:from];
    if (leg == NSNotFound) return NO;
    NSData *before = [self drawnPointsForLeg:leg];
    // Nothing drawn, or nothing changed: the leg keeps the path it had.
    if (points.length ? [points isEqualToData:before] : before == nil) return NO;
    [self willEditRoute:@"drew the path"];
    self.routeLineStale = YES;
    LSLegChoice *choice = [self choiceForLeg:leg];
    LSSetDrawing(choice, points, from.coordinate, to.coordinate, to);
    if ([self pathTypeForLeg:leg] != LSTransportTypeDirect) [self usePath:LSTransportTypeDirect forLeg:leg];
    return YES;
}

- (void)rebuildAfterDrawing {
    [self invalidateRouteDraft];
    [self refreshLegRows];
    [self updateRouteUI];
    [self fetchRoute];
}

- (void)setRouteLineDimmed:(BOOL)dimmed {
    if (dimmed) [self cancelRouteDrawIn];
    for (MKOverlayRenderer *renderer in [self routeRenderers]) {
        renderer.alpha = [self routeLineAlpha];
        [renderer setNeedsDisplay];
    }
    [self updateRouteTrail];
}

// Hidden until its draw-in, faint while a leg is drawn over it.
- (CGFloat)routeLineAlpha { return self.routeDrawInPending ? 0 : (self.isDrawingPath ? 0.3 : 1); }

// The leg row under a place: a small path marker on the rail and the path and speed as a menu.
- (UIView *)legRowForLeg:(NSUInteger)leg rails:(NSMutableArray<LSRouteRailView *> *)rails buttons:(NSMutableArray<UIButton *> *)buttons {
    __weak typeof(self) weakSelf = self;
    LSRouteRailView *rail = [[LSRouteRailView alloc] initWithSymbol:LSLegSymbol([self pathTypeForLeg:leg]) color:LSRouteColor()];
    rail.compact = YES;
    rail.lineAbove = YES;
    rail.lineBelow = YES;
    UIButton *button = LSLegButton();
    button.tag = (NSInteger)leg;
    button.menu = LSLiveMenu([self titleForLeg:leg], 0, ^UIMenu *{ return [weakSelf menuForLeg:leg]; });
    [rails addObject:rail];
    [buttons addObject:button];
    return LSPlannerRow(rail, button, nil, YES);
}

// Texts and markers of the leg rows, for a new route speed, path or leg choice.
- (void)refreshLegRows {
    NSArray<UIButton *> *buttons = self.routeLegButtons;
    NSArray<LSRouteRailView *> *rails = self.routeLegRails;
    NSUInteger passed = [self passedStopCount];
    for (NSUInteger leg = 0; leg < buttons.count && leg < rails.count; leg++) {
        LSLegChoice *choice = [self choiceForLeg:leg];
        BOOL own = choice.transport || isfinite(choice.speedKmh);
        LSSetLegText(buttons[leg], [self summaryForLeg:leg spoken:NO], own);
        buttons[leg].accessibilityLabel = [NSString stringWithFormat:@"Leg %lu, %@", (unsigned long)leg + 1, [self titleForLeg:leg]];
        buttons[leg].accessibilityValue = [self summaryForLeg:leg spoken:YES];
        // A leg the playing route has finished turns grey, like its stop.
        [rails[leg] setSymbol:LSLegSymbol([self pathTypeForLeg:leg]) color:leg < passed ? UIColor.systemGrayColor : LSRouteColor()];
    }
}

#pragma mark - Endpoints and stops

- (NSArray<LSRouteWaypoint *> *)draftWaypoints {
    if (!self.startPin || !self.endPin) return @[];
    NSMutableArray *waypoints = [NSMutableArray arrayWithObject:[LSRouteWaypoint waypointWithName:self.startPin.subtitle coordinate:self.startPin.coordinate
                                                                                                     wait:NAN visit:LSLegChoiceOf(self.startPin).visit]];
    for (LSStopAnnotation *stop in self.routeStops) {
        [waypoints addObject:[LSRouteWaypoint waypointWithName:stop.subtitle coordinate:stop.coordinate wait:LSLegChoiceOf(stop).wait visit:LSLegChoiceOf(stop).visit]];
    }
    [waypoints addObject:[LSRouteWaypoint waypointWithName:self.endPin.subtitle coordinate:self.endPin.coordinate wait:NAN visit:LSLegChoiceOf(self.endPin).visit]];
    return waypoints;
}

- (nullable LSPlaceVisit *)visitOfPlace:(MKPointAnnotation *)place { return place ? LSLegChoiceOf(place).visit : nil; }
- (void)storeVisit:(nullable LSPlaceVisit *)visit ofPlace:(MKPointAnnotation *)place {
    if (!place) return;
    LSLegChoice *choice = LSLegChoiceOf(place);
    choice.visit = visit;
    choice.visitAt = place.coordinate;
}
- (double)waitOfPlace:(MKPointAnnotation *)place { return place ? LSLegChoiceOf(place).wait : NAN; }
- (id)settingsOfPlace:(MKPointAnnotation *)place { return [LSLegChoiceOf(place) copy]; }
- (void)setSettings:(id)settings ofPlace:(MKPointAnnotation *)place {
    if (place && [settings isKindOfClass:LSLegChoice.class]) objc_setAssociatedObject(place, &ls_legChoiceKey, settings, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// A pin set down again nearby is still the same garage; elsewhere it is another place. A dragged
// pin is there already, so this goes by where it was when the visit was set.
- (void)place:(MKPointAnnotation *)place movesTo:(CLLocationCoordinate2D)coordinate {
    LSLegChoice *choice = LSLegChoiceOf(place);
    if (!choice.visit) return;
    double meters = LSMetersApart(choice.visitAt, coordinate);
    if (meters > 150) choice.visit = nil;
    else if (meters > 1) choice.visit = [choice.visit visitWithShapeOf:nil];
    choice.visitAt = coordinate;
}

- (void)rebuildAfterVisitChange {
    [self invalidateRouteDraft];
    [self rebuildStopRows];
    [self updateRouteUI];
    if (self.startPin && self.endPin) [self fetchRoute];
}

- (void)renumberStops {
    for (NSUInteger index = 0; index < self.routeStops.count; index++) {
        self.routeStops[index].title = [NSString stringWithFormat:@"Stop %lu", (unsigned long)index + 1];
        MKMarkerAnnotationView *view = (id)[self.mapView viewForAnnotation:self.routeStops[index]];
        if ([view isKindOfClass:MKMarkerAnnotationView.class]) [self styleRouteAnnotationView:view];
    }
}

// Leg rows show once a route has stops (and both ends), so there is more than one leg.
- (BOOL)showsLegRows {
    return [self legDepartures].count >= 2 && !self.fetchedRoute.fromTrack;
}

- (void)rebuildStopRows {
    [self updateEndpointHint];
    for (UIView *view in self.stopsStack.arrangedSubviews) { [self.stopsStack removeArrangedSubview:view]; [view removeFromSuperview]; }
    for (UIView *view in self.routeFirstLegStack.arrangedSubviews) { [self.routeFirstLegStack removeArrangedSubview:view]; [view removeFromSuperview]; }
    NSUInteger passed = [self passedStopCount];
    BOOL legs = [self showsLegRows];
    NSMutableArray<LSRouteRailView *> *legRails = [NSMutableArray array];
    NSMutableArray<UIButton *> *legButtons = [NSMutableArray array];
    if (legs) [self.routeFirstLegStack addArrangedSubview:[self legRowForLeg:0 rails:legRails buttons:legButtons]];
    self.routeFirstLegStack.hidden = !legs;
    // The hairline goes under the leg row, which belongs to the place above it.
    [self.routeFromRow viewWithTag:kLSPlannerSeparatorTag].hidden = legs;
    for (NSUInteger index = 0; index < self.routeStops.count; index++) {
        LSStopAnnotation *stop = self.routeStops[index];
        NSString *place = LSPlaceText(stop);
        // A wait of its own shows beside the stop's number.
        double own = LSLegChoiceOf(stop).wait;
        int visit = [self visitOfPlace:stop].kind;
        NSMutableArray<NSString *> *traits = [NSMutableArray array];
        NSString *kind = [self visitCaptionOfPlace:stop];
        if (kind) [traits addObject:kind];
        if (visit == LSVisitGate && !isfinite(own)) own = kLSGateWait;
        if (isfinite(own)) [traits addObject:own > 0 ? [NSString stringWithFormat:visit == LSVisitDriveThru ? @"waits 2 × %@" : @"waits %@", LSWaitText(own)] : @"no wait"];
        UIButton *button = LSEndpointButton([[@[[NSString stringWithFormat:@"Stop %lu", (unsigned long)index + 1]] arrayByAddingObjectsFromArray:traits] componentsJoinedByString:@" · "]);
        LSSetEndpointText(button, place, NO);
        button.accessibilityLabel = [NSString stringWithFormat:@"Stop %lu: %@", (unsigned long)index + 1, place];
        button.accessibilityValue = traits.count ? [traits componentsJoinedByString:@", "] : nil;
        button.accessibilityHint = @"Opens options to change, move or remove this stop, to say what kind of place it is, or to wait here.";
        button.showsMenuAsPrimaryAction = YES;
        button.menu = [self menuForStopAtIndex:index];
        button.accessibilityCustomActions = [self accessibilityActionsForStopAtIndex:index];
        button.tag = (NSInteger)index;
        LSRouteRailView *rail = [[LSRouteRailView alloc] initWithSymbol:[self railSymbolForStop:index passed:passed] color:index < passed ? UIColor.systemGrayColor : LSWarningColor()];
        rail.lineAbove = YES;
        rail.lineBelow = YES;
        UIButton *remove = LSRowIconButton(@"xmark.circle.fill", [NSString stringWithFormat:@"Remove stop %lu", (unsigned long)index + 1]);
        remove.tag = (NSInteger)index;
        [remove addTarget:self action:@selector(removeStopTapped:) forControlEvents:UIControlEventTouchUpInside];
        UIView *row = LSPlannerRow(rail, button, remove, YES);
        [row viewWithTag:kLSPlannerSeparatorTag].hidden = legs;
        [self.stopsStack addArrangedSubview:row];
        if (legs) [self.stopsStack addArrangedSubview:[self legRowForLeg:index + 1 rails:legRails buttons:legButtons]];
    }
    self.routeLegRails = legRails;
    self.routeLegButtons = legButtons;
    [self refreshLegRows];
    self.stopsStack.hidden = self.routeStops.count == 0;
    NSUInteger count = self.routeStops.count;
    self.addStopButton.enabled = count < kLSMaximumStops;
    UIButtonConfiguration *add = self.addStopButton.configuration;
    add.subtitle = count == 0 ? @"Optional, up to 10" : (count < kLSMaximumStops ? [NSString stringWithFormat:@"%lu of %lu stops", (unsigned long)count, (unsigned long)kLSMaximumStops]
                                                                               : @"10 of 10 stops. Remove one to add another.");
    self.addStopButton.configuration = add;
    self.addStopButton.accessibilityLabel = count < kLSMaximumStops ? @"Add stop" : @"Add stop, limit reached";
    self.addStopButton.accessibilityValue = add.subtitle;
    [self.routeAddRail setSymbol:@"plus.circle.fill" color:count < kLSMaximumStops ? LSAccentColor() : UIColor.systemGrayColor];
}

- (NSString *)railSymbolForStop:(NSUInteger)index passed:(NSUInteger)passed {
    return index < passed ? @"checkmark.circle.fill" : [NSString stringWithFormat:@"%lu.circle.fill", (unsigned long)index + 1];
}

// Passed stops turn into grey checkmarks in the list, matching their markers; finished legs grey too.
- (void)refreshStopRails {
    NSUInteger passed = [self passedStopCount];
    NSUInteger index = 0;
    for (UIView *row in self.stopsStack.arrangedSubviews) {
        for (UIView *view in row.subviews) {
            if (![view isKindOfClass:LSRouteRailView.class] || ((LSRouteRailView *)view).compact) continue;
            [(LSRouteRailView *)view setSymbol:[self railSymbolForStop:index passed:passed] color:index < passed ? UIColor.systemGrayColor : LSWarningColor()];
            index++;
        }
    }
    [self refreshLegRows];
}

- (NSArray<UIAccessibilityCustomAction *> *)accessibilityActionsForStopAtIndex:(NSUInteger)index {
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIAccessibilityCustomAction *> *actions = [NSMutableArray array];
    if (index > 0) {
        [actions addObject:[[UIAccessibilityCustomAction alloc] initWithName:@"Move earlier" actionHandler:^BOOL(__unused UIAccessibilityCustomAction *action) {
            return [weakSelf moveStopAtIndex:index offset:-1];
        }]];
    }
    if (index + 1 < self.routeStops.count) {
        [actions addObject:[[UIAccessibilityCustomAction alloc] initWithName:@"Move later" actionHandler:^BOOL(__unused UIAccessibilityCustomAction *action) {
            return [weakSelf moveStopAtIndex:index offset:1];
        }]];
    }
    [actions addObject:[[UIAccessibilityCustomAction alloc] initWithName:@"Remove stop" actionHandler:^BOOL(__unused UIAccessibilityCustomAction *action) {
        typeof(self) self = weakSelf;
        if (!self || index >= self.routeStops.count) return NO;
        [self removeStopAtIndex:index];
        return YES;
    }]];
    return actions;
}

- (UIMenu *)menuForStopAtIndex:(NSUInteger)index {
    __weak typeof(self) weakSelf = self;
    UIAction *change = [UIAction actionWithTitle:@"Change place…" image:[UIImage systemImageNamed:@"magnifyingglass"] identifier:nil handler:^(__unused UIAction *action) {
        typeof(self) self = weakSelf;
        if (!self || index >= self.routeStops.count) return;
        LSStopAnnotation *stop = self.routeStops[index];
        [self openPlaceChooser:[NSString stringWithFormat:@"Choose stop %lu", (unsigned long)index + 1] coordinate:stop.coordinate completion:^(CLLocationCoordinate2D coordinate, NSString *name) {
            typeof(self) self = weakSelf;
            if (!self || index >= self.routeStops.count) return;
            [self moveStop:self.routeStops[index] to:coordinate name:name];
        }];
    }];
    UIAction *up = [UIAction actionWithTitle:@"Move earlier" image:[UIImage systemImageNamed:@"arrow.up"] identifier:nil handler:^(__unused UIAction *action) { [weakSelf moveStopAtIndex:index offset:-1]; }];
    UIAction *down = [UIAction actionWithTitle:@"Move later" image:[UIImage systemImageNamed:@"arrow.down"] identifier:nil handler:^(__unused UIAction *action) { [weakSelf moveStopAtIndex:index offset:1]; }];
    if (index == 0) up.attributes = UIMenuElementAttributesDisabled;
    if (index + 1 >= self.routeStops.count) down.attributes = UIMenuElementAttributesDisabled;
    UIAction *remove = [UIAction actionWithTitle:@"Remove stop" image:[UIImage systemImageNamed:@"trash"] identifier:nil handler:^(__unused UIAction *action) { [weakSelf removeStopAtIndex:index]; }];
    remove.attributes = UIMenuElementAttributesDestructive;
    UIMenu *order = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[up, down]];
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray arrayWithObjects:change, order, nil];
    LSStopAnnotation *place = self.routeStops[index];
    UIDeferredMenuElement *waits = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        completion([weakSelf waitMenuForStop:place].children ?: @[]);
    }];
    [items addObject:[self visitMenuForPlace:place]];
    [items addObject:[UIMenu menuWithTitle:@"Wait here" image:[UIImage systemImageNamed:@"hourglass"] identifier:nil options:UIMenuOptionsSingleSelection children:@[waits]]];
    if (self.endPin) {
        // The leg that leaves this stop: its path and speed, read when the submenu opens.
        UIDeferredMenuElement *leg = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
            completion([weakSelf menuForLeg:index + 1].children ?: @[]);
        }];
        NSString *next = index + 1 < self.routeStops.count ? [NSString stringWithFormat:@"Stop %lu", (unsigned long)index + 2] : @"To";
        UIMenu *legMenu = [UIMenu menuWithTitle:[NSString stringWithFormat:@"Next leg, to %@", next] image:[UIImage systemImageNamed:@"arrow.triangle.turn.up.right.diamond"]
                                     identifier:nil options:0 children:@[leg]];
        [items addObject:legMenu];
    }
    [items addObject:remove];
    return [UIMenu menuWithTitle:[NSString stringWithFormat:@"Stop %lu", (unsigned long)index + 1] children:items];
}

- (void)stopsChanged {
    [self renumberStops];
    [self rebuildStopRows];
    [self invalidateRouteDraft];
    [self updateRouteUI];
    if (self.startPin && self.endPin) [self fetchRoute];
}

// Where a new stop goes: into the leg it is on or near, so the route passes it on the way. Last while
// From or To is still open, as there is no way yet.
- (NSUInteger)placeForStopAt:(CLLocationCoordinate2D)coordinate {
    NSArray<MKPointAnnotation *> *from = [self legDepartures];
    if (from.count < 2) return self.routeStops.count;
    NSMutableData *placeData = [NSMutableData dataWithLength:(from.count + 1) * sizeof(LSRouteCoordinate)];
    LSRouteCoordinate *places = placeData.mutableBytes, stop = {coordinate.latitude, coordinate.longitude};
    for (NSUInteger index = 0; index <= from.count; index++) {
        CLLocationCoordinate2D at = index < from.count ? from[index].coordinate : self.endPin.coordinate;
        places[index] = (LSRouteCoordinate){at.latitude, at.longitude};
    }
    // The streets of the built route say more than the way the crow flies.
    LSRoute *route = self.fetchedRoute;
    BOOL built = route.legs.count == from.count && !route.fromTrack;
    NSMutableData *offData = [NSMutableData dataWithLength:from.count * sizeof(double)];
    double *off = offData.mutableBytes;
    for (NSUInteger leg = 0; built && leg < from.count; leg++) off[leg] = LSMetersToLine([route pathForLegAtIndex:leg].polyline, stop, NULL);
    double near = MIN(500, MAX(60, route.distance * 0.03)); // About a finger's width with the whole route in sight.
    return LSRouteLegForStop(places, from.count + 1, built ? off : NULL, near, stop);
}

// A stop set into a leg: both halves go on the way the leg did, and a drawn line is shared out.
- (void)divideLeg:(NSUInteger)leg at:(LSStopAnnotation *)stop {
    NSArray<MKPointAnnotation *> *places = [self legDepartures];
    if (leg >= places.count) return;
    MKPointAnnotation *from = places[leg], *to = [self arrivalOfLeg:leg];
    LSLegChoice *first = LSLegChoiceOf(from), *second = LSLegChoiceOf(stop);
    second.transport = first.transport;
    second.speedKmh = first.speedKmh;
    NSData *drawn = [self drawnPointsForLeg:leg];
    if (!drawn) return;
    size_t part = 0;
    LSMetersToLine([self directPathForLeg:leg].polyline, (LSRouteCoordinate){stop.coordinate.latitude, stop.coordinate.longitude}, &part);
    NSUInteger size = sizeof(CLLocationCoordinate2D), before = MIN(part * size, drawn.length);
    LSSetDrawing(first, [drawn subdataWithRange:NSMakeRange(0, before)], from.coordinate, stop.coordinate, stop);
    LSSetDrawing(second, [drawn subdataWithRange:NSMakeRange(before, drawn.length - before)], stop.coordinate, to.coordinate, to);
}

- (void)insertStop:(LSStopAnnotation *)stop atIndex:(NSUInteger)index {
    [self willEditRoute:[NSString stringWithFormat:@"added stop %lu", (unsigned long)index + 1]];
    self.selectionRevision++;
    [self divideLeg:index at:stop];
    [self.routeStops insertObject:stop atIndex:index];
    [self.mapView addAnnotation:stop];
    [self stopsChanged];
}

- (void)addStopAt:(CLLocationCoordinate2D)coordinate name:(NSString *)name {
    if (!CLLocationCoordinate2DIsValid(coordinate)) return;
    if (self.routeStops.count >= kLSMaximumStops) {
        [self showMessage:@"A route can have up to 10 stops." symbol:@"exclamationmark.circle.fill"];
        LSHapticWarning();
        return;
    }
    LSStopAnnotation *stop = [[LSStopAnnotation alloc] init];
    stop.coordinate = coordinate;
    stop.subtitle = name.length ? name : @"Map point";
    [self keepDrawing]; // It may change the leg the stop belongs to.
    NSUInteger last = self.routeStops.count, index = MIN([self placeForStopAt:coordinate], last);
    [self insertStop:stop atIndex:index];
    if (index == last) { LSAnnounce([NSString stringWithFormat:@"Stop %lu added", (unsigned long)index + 1]); return; }
    // The stops after it moved up a number, so say where it went.
    __weak typeof(self) weakSelf = self;
    [self offer:@"Put last" message:[NSString stringWithFormat:@"Added on the way, as stop %lu.", (unsigned long)index + 1] symbol:@"point.topleft.down.to.point.bottomright.curvepath" action:^{
        [weakSelf putStopLast:stop];
    }];
}

// Instead of on the way. As if it had been added there, so one Undo takes it out again.
- (void)putStopLast:(LSStopAnnotation *)stop {
    [self takeBackRouteEditQuietly:YES];
    if ([self.routeStops containsObject:stop] || self.routeStops.count >= kLSMaximumStops) return;
    [self setSettings:[[LSLegChoice alloc] init] ofPlace:stop];
    [self insertStop:stop atIndex:self.routeStops.count];
    LSHapticSelection();
    [self showMessage:[NSString stringWithFormat:@"Now stop %lu, the last one.", (unsigned long)self.routeStops.count] symbol:@"arrow.down.to.line"];
}

- (void)moveStop:(LSStopAnnotation *)stop to:(CLLocationCoordinate2D)coordinate name:(NSString *)name {
    if (!CLLocationCoordinate2DIsValid(coordinate) || ![self.routeStops containsObject:stop]) return;
    [self willEditRoute:[NSString stringWithFormat:@"moved stop %lu", (unsigned long)[self.routeStops indexOfObjectIdenticalTo:stop] + 1]];
    [self place:stop movesTo:coordinate];
    stop.coordinate = coordinate;
    stop.subtitle = name.length ? name : @"Map point";
    [self stopsChanged];
    [self lookUpVisitOfPlace:stop];
}

- (BOOL)moveStopAtIndex:(NSUInteger)index offset:(NSInteger)offset {
    NSInteger target = (NSInteger)index + offset;
    if (index >= self.routeStops.count || target < 0 || target >= (NSInteger)self.routeStops.count) return NO;
    [self willEditRoute:[NSString stringWithFormat:@"moved stop %lu %@", (unsigned long)index + 1, offset < 0 ? @"earlier" : @"later"]];
    LSStopAnnotation *stop = self.routeStops[index];
    [self.routeStops removeObjectAtIndex:index];
    [self.routeStops insertObject:stop atIndex:(NSUInteger)target];
    LSHapticSelection();
    [self stopsChanged];
    LSAnnounce([NSString stringWithFormat:@"Moved to stop %ld", (long)target + 1]);
    [self focusStopAtIndex:(NSUInteger)target];
    return YES;
}

// Rows are rebuilt after a change; keep VoiceOver on the stop that moved.
- (void)focusStopAtIndex:(NSUInteger)index {
    if (!UIAccessibilityIsVoiceOverRunning() || index >= self.routeStops.count) return;
    // Leg rows sit between the stop rows; only a stop's button has custom actions.
    for (UIView *row in self.stopsStack.arrangedSubviews) {
        for (UIView *view in row.subviews) {
            if ([view isKindOfClass:UIButton.class] && view.tag == (NSInteger)index && view.accessibilityCustomActions.count) {
                UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, view);
                return;
            }
        }
    }
}

// With no stops left there are no leg rows, so the one leg's own path and speed become the
// route's, where they can be seen and changed.
- (void)foldSingleLeg {
    LSLegChoice *choice = [self legDepartures].count == 1 ? [self choiceForLeg:0] : nil;
    if (!choice) return;
    if (choice.transport) [self setRoutePathType:choice.transport];
    if (isfinite(choice.speedKmh)) self.draftSpeedKmh = choice.speedKmh;
    choice.transport = 0;
    choice.speedKmh = NAN;
}

- (void)removeStopAtIndex:(NSUInteger)index {
    if (index >= self.routeStops.count) return;
    BOOL changesSpeed = self.routeStops.count == 1 && isfinite([self choiceForLeg:0].speedKmh);
    [self willEditRoute:[NSString stringWithFormat:@"removed stop %lu", (unsigned long)index + 1] scope:changesSpeed ? LSRouteEditSpeed : LSRouteEditPlaces];
    LSStopAnnotation *stop = self.routeStops[index];
    NSString *place = LSPlaceText(stop);
    // Two drawn halves become one drawing again.
    MKPointAnnotation *before = [self legDepartures].count > index ? [self legDepartures][index] : nil, *after = [self arrivalOfLeg:index + 1];
    NSData *first = [self drawnPointsForLeg:index], *second = [self drawnPointsForLeg:index + 1];
    NSMutableData *joined = nil;
    if (before && after && (first || second) && [self pathTypeForLeg:index] == LSTransportTypeDirect && [self pathTypeForLeg:index + 1] == LSTransportTypeDirect) {
        // Without the stop itself: the line need not go there any more.
        joined = [NSMutableData dataWithData:first ?: [NSData data]];
        [joined appendData:second ?: [NSData data]];
    }
    [self.mapView removeAnnotation:stop];
    [self.routeStops removeObjectAtIndex:index];
    if (joined) LSSetDrawing(LSLegChoiceOf(before), joined, before.coordinate, after.coordinate, after);
    [self foldSingleLeg];
    LSHapticSelection();
    [self stopsChanged];
    [self offerUndo:[NSString stringWithFormat:@"Removed stop %lu, %@", (unsigned long)index + 1, place] symbol:@"trash.fill"];
}

- (void)removeStopTapped:(UIButton *)sender {
    if (sender.tag >= 0) [self removeStopAtIndex:(NSUInteger)sender.tag];
}

- (void)addStopTapped {
    __weak typeof(self) weakSelf = self;
    CLLocationCoordinate2D near = self.routeStops.lastObject ? self.routeStops.lastObject.coordinate : (self.startPin ? self.startPin.coordinate : kCLLocationCoordinate2DInvalid);
    [self openPlaceChooser:@"Add a stop" coordinate:near completion:^(CLLocationCoordinate2D coordinate, NSString *name) {
        [weakSelf addStopAt:coordinate name:name];
    }];
}

- (void)chooseEndpoint:(UIButton *)sender {
    LSEndpoint endpoint = sender == self.fromButton ? LSEndpointFrom : LSEndpointTo;
    self.endpoint = endpoint;
    self.endpointSegment.selectedSegmentIndex = endpoint;
    MKPointAnnotation *pin = endpoint == LSEndpointFrom ? self.startPin : self.endPin;
    __weak typeof(self) weakSelf = self;
    [self openPlaceChooser:endpoint == LSEndpointFrom ? @"Choose From" : @"Choose To" coordinate:pin ? pin.coordinate : kCLLocationCoordinate2DInvalid completion:^(CLLocationCoordinate2D coordinate, NSString *name) {
        typeof(self) self = weakSelf;
        if (!self) return;
        [self assignEndpoint:endpoint coordinate:coordinate name:name];
        [self aimAtMissingEndpoint];
        if (!self.fetchedRoute && !self.directions) [self focusMapOnCoordinate:coordinate meters:2000 animated:LSMapAnimationsEnabled()];
    }];
    [self endpointChanged];
}

// With one end chosen the next tap on the map sets the other, as the panel says; staying where it was
// it replaced the end just chosen.
- (void)aimAtMissingEndpoint {
    if (!self.startPin == !self.endPin) return;
    self.endpointSegment.selectedSegmentIndex = self.startPin ? LSEndpointTo : LSEndpointFrom;
    [self endpointChanged];
}

- (void)endpointSegmentTapped {
    LSHapticSelection();
    [self endpointChanged];
}

- (void)endpointChanged {
    self.endpoint = self.endpointSegment.selectedSegmentIndex;
    [self updateEndpointHint];
    [self updateEndpointHighlight];
}

// Also after stops come or go, as it names the next one.
- (void)updateEndpointHint {
    if (self.tab != LSPickerTabRoute) return;
    // Shown in the hint pill over the map, so it stays to one short line.
    NSString *pins = self.startPin || self.endPin || self.routeStops.count ? @" Drag a pin to move it." : @"";
    switch (self.endpoint) {
        case LSEndpointFrom: self.mapHintLabel.text = [@"Next tap sets From." stringByAppendingString:pins]; break;
        case LSEndpointStop:
            if (self.routeStops.count >= kLSMaximumStops) self.mapHintLabel.text = @"10 stops is the most. Remove one to add another.";
            else if (self.startPin && self.endPin) self.mapHintLabel.text = @"Next tap adds a stop on the way.";
            else self.mapHintLabel.text = [NSString stringWithFormat:@"Next tap adds stop %lu.", (unsigned long)self.routeStops.count + 1];
            break;
        case LSEndpointTo: self.mapHintLabel.text = [@"Next tap sets To." stringByAppendingString:pins]; break;
    }
}

- (void)updateEndpointHighlight {
    LSEndpoint target = self.endpoint;
    self.routeFromRail.active = target == LSEndpointFrom;
    self.routeAddRail.active = target == LSEndpointStop;
    self.routeToRail.active = target == LSEndpointTo;
    self.fromButton.accessibilityValue = target == LSEndpointFrom ? @"Map taps set this" : nil;
    self.toButton.accessibilityValue = target == LSEndpointTo ? @"Map taps set this" : nil;
}

// The shell moves the map-tap target right after an update (From set, To next), so read it
// once more when the current event has finished.
- (void)queueEndpointHighlight {
    [self updateEndpointHighlight];
    if (self.routeHighlightQueued) return;
    self.routeHighlightQueued = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (!self) return;
        self.routeHighlightQueued = NO;
        [self updateEndpointHighlight];
    });
}

- (void)assignEndpoint:(LSEndpoint)endpoint coordinate:(CLLocationCoordinate2D)coordinate name:(NSString *)name {
    if (endpoint != LSEndpointStop && CLLocationCoordinate2DIsValid(coordinate)) {
        BOOL from = endpoint == LSEndpointFrom, moved = from ? self.startPin != nil : self.endPin != nil;
        [self willEditRoute:[NSString stringWithFormat:@"%@ %@", moved ? @"moved" : @"set", from ? @"From" : @"To"]];
    }
    [self assignEndpoint:endpoint coordinate:coordinate name:name build:YES];
}

- (void)assignEndpoint:(LSEndpoint)endpoint coordinate:(CLLocationCoordinate2D)coordinate name:(NSString *)name build:(BOOL)build {
    if (!CLLocationCoordinate2DIsValid(coordinate)) return;
    if (endpoint == LSEndpointStop) { [self addStopAt:coordinate name:name]; return; }
    [self invalidateRouteDraft];
    self.selectionRevision++;
    if (endpoint == LSEndpointFrom) {
        if (!self.startPin) self.startPin = [[LSStartAnnotation alloc] init];
        else [self place:self.startPin movesTo:coordinate];
        self.startPin.coordinate = coordinate;
        self.startPin.title = @"From";
        self.startPin.subtitle = name;
        if (![self.mapView.annotations containsObject:self.startPin]) [self.mapView addAnnotation:self.startPin];
    } else {
        if (!self.endPin) self.endPin = [[LSDestinationAnnotation alloc] init];
        else [self place:self.endPin movesTo:coordinate];
        self.endPin.coordinate = coordinate;
        self.endPin.title = @"To";
        self.endPin.subtitle = name;
        if (![self.mapView.annotations containsObject:self.endPin]) [self.mapView addAnnotation:self.endPin];
    }
    [self updateRouteUI];
    if (!build) return;
    if (self.startPin && self.endPin) [self fetchRoute];
    [self lookUpVisitOfPlace:endpoint == LSEndpointFrom ? self.startPin : self.endPin];
}

// Reverses the whole trip: To becomes From and the stops run backwards.
- (void)swapEndpoints {
    if (!self.startPin || !self.endPin) return;
    [self willEditRoute:@"reversed the route"];
    CLLocationCoordinate2D from = self.startPin.coordinate, to = self.endPin.coordinate;
    NSString *fromName = self.startPin.subtitle ?: @"Map point", *toName = self.endPin.subtitle ?: @"Map point";
    LSHapticSelection();
    // Each leg keeps its path and speed when the trip runs backwards: the walk from B to C
    // becomes the walk from C to B, which now leaves from C.
    NSMutableArray<LSLegChoice *> *choices = [NSMutableArray array];
    for (NSUInteger leg = 0; leg < [self legDepartures].count; leg++) {
        LSLegChoice *copy = [[LSLegChoice alloc] init], *own = [self choiceForLeg:leg];
        copy.transport = own.transport;
        copy.speedKmh = own.speedKmh;
        // A drawn path is walked back the way it was drawn. A stop's wait stays with the stop.
        copy.drawn = LSReversedPoints(LSDrawingOf(own, [self legDepartures][leg].coordinate, [self arrivalOfLeg:leg]));
        [choices addObject:copy];
    }
    NSArray *reversed = self.routeStops.reverseObjectEnumerator.allObjects;
    [self.routeStops setArray:reversed];
    NSArray<MKPointAnnotation *> *departures = [self legDepartures];
    for (NSUInteger leg = 0; leg < departures.count && leg < choices.count; leg++) {
        LSLegChoice *from = choices[choices.count - 1 - leg], *to = LSLegChoiceOf(departures[leg]);
        to.transport = from.transport;
        to.speedKmh = from.speedKmh;
        // From and To trade places below; the stops stay where they are.
        CLLocationCoordinate2D start = leg == 0 ? self.endPin.coordinate : departures[leg].coordinate;
        CLLocationCoordinate2D end = leg + 1 == departures.count ? self.startPin.coordinate : departures[leg + 1].coordinate;
        LSSetDrawing(to, from.drawn, start, end, [self arrivalOfLeg:leg]);
    }
    [self renumberStops];
    [self rebuildStopRows];
    LSPlaceVisit *fromVisit = [self visitOfPlace:self.startPin], *toVisit = [self visitOfPlace:self.endPin];
    [self assignEndpoint:LSEndpointFrom coordinate:to name:toName build:NO];
    [self assignEndpoint:LSEndpointTo coordinate:from name:fromName build:NO];
    // Who drove up in a garage drives down first on the way back.
    [self storeVisit:toVisit ofPlace:self.startPin];
    [self storeVisit:fromVisit ofPlace:self.endPin];
    [self updateRouteUI];
    [self fetchRoute];
    [self animateSwap];
    LSAnnounce([NSString stringWithFormat:@"Reversed. From %@, to %@.", toName, fromName]);
}

// The two places trade rows with a spring; with Reduce Motion they cross-fade in place.
- (void)animateSwap {
    UIButton *from = self.fromButton, *to = self.toButton, *swap = self.swapButton;
    if (!from.window) return;
    if (!LSMapAnimationsEnabled()) {
        from.alpha = 0.3; to.alpha = 0.3;
        LSAnimate(^{ from.alpha = 1; to.alpha = 1; }, nil);
        return;
    }
    CGFloat delta = [to convertPoint:CGPointZero toView:nil].y - [from convertPoint:CGPointZero toView:nil].y;
    from.transform = CGAffineTransformMakeTranslation(0, delta);
    to.transform = CGAffineTransformMakeTranslation(0, -delta);
    swap.transform = CGAffineTransformIdentity;
    LSAnimateBouncy(^{
        from.transform = CGAffineTransformIdentity;
        to.transform = CGAffineTransformIdentity;
        swap.transform = CGAffineTransformMakeRotation((CGFloat)M_PI - 0.001);
    }, ^{
        // The symbol is symmetric, so snapping back from a half turn is invisible.
        swap.transform = CGAffineTransformIdentity;
    });
}

- (void)clearRouteDraft {
    self.draftLimitFactor = 0;
    [self invalidateRouteDraft];
    for (MKPointAnnotation *pin in self.routeStops) [self.mapView removeAnnotation:pin];
    [self.routeStops removeAllObjects];
    if (self.startPin) [self.mapView removeAnnotation:self.startPin];
    if (self.endPin) [self.mapView removeAnnotation:self.endPin];
    self.startPin = nil;
    self.endPin = nil;
    [self rebuildStopRows];
}

#pragma mark - Feedback

// text nil shows the contextual hint for the current draft.
- (void)setRouteFeedback:(nullable NSString *)text tone:(LSRouteTone)tone {
    self.routeFeedbackTone = tone;
    self.routeFeedbackIsHint = text == nil;
    if (tone != LSRouteToneError) self.routeSuggestsOtherPath = NO;
    if (text) self.routeFeedback.text = text;
    [self applyFeedbackTone];
}

- (void)applyFeedbackTone {
    NSString *symbol = nil;
    UIColor *color = UIColor.secondaryLabelColor;
    switch ((LSRouteTone)self.routeFeedbackTone) {
        case LSRouteToneInfo: symbol = @"info.circle"; break;
        case LSRouteToneSuccess: symbol = @"checkmark.circle.fill"; color = LSSuccessColor(); break;
        case LSRouteToneError: symbol = @"exclamationmark.triangle.fill"; color = LSErrorColor(); break;
        case LSRouteToneBusy: break;
    }
    self.routeFeedbackIcon.hidden = symbol == nil || self.routeSpinner.isAnimating;
    if (symbol) self.routeFeedbackIcon.image = [UIImage systemImageNamed:symbol];
    self.routeFeedbackIcon.tintColor = color;
    self.routeFeedback.textColor = self.routeFeedbackTone == LSRouteToneError ? LSErrorColor() : UIColor.secondaryLabelColor;
}

- (NSString *)routeHint {
    BOOL applied = LSSessionController.shared.snapshot.mode != LSSessionModeOff;
    NSString *keeps = applied ? @" The applied session continues until you replace it." : @"";
    if (!self.startPin && !self.endPin && !self.fetchedRoute) return [@"Choose From and To, or tap the map. Import takes a map link or a route file." stringByAppendingString:keeps];
    if (self.startPin && !self.endPin) return [@"Now choose To: search for it or tap the map." stringByAppendingString:keeps];
    if (!self.startPin && self.endPin) return [@"Now choose From: search for it or tap the map." stringByAppendingString:keeps];
    if (applied) return @"Editing a new route. The applied session continues until you replace it.";
    if (self.fetchedRoute) return @"Route ready. Tap Start route when you’re ready.";
    return self.startPin ? @"Tap Build route to find the streets between your points." : @"Choose From and To. The route builds automatically.";
}

#pragma mark - Directions

- (void)cancelDirections {
    if (self.directions) [self setRouteFeedback:@"Route lookup canceled. Tap Build route to try again." tone:LSRouteToneInfo];
    self.routeRevision++;
    [self.directions cancel];
    self.directions = nil;
    [self.linkSearch cancel];
    self.linkSearch = nil;
    [self.routeSpinner stopAnimating];
    if (self.routeImportActive) [self abandonRouteImport:self.routeImportToken];
    [self updateRouteStatus];
    [self updateFooter];
}

- (void)invalidateRouteDraft {
    // What is being drawn stays with its leg while something else changes.
    [self keepDrawing];
    [self cancelDirections];
    [self cancelRouteDrawIn];
    [self removeRouteOverlays];
    [self setRouteLine:nil];
    self.fetchedRoute = nil;
    self.routeLineStale = NO;
    self.draftRecordedPace = NO;
    self.routeDraftChanged = YES;
    [self setRouteFeedback:nil tone:LSRouteToneInfo];
    [self refreshStopProgress]; // No stop of the new plan has been passed.
}

- (void)profileChanged {
    // The leg being drawn may be one that follows the route; it follows it to the new path too.
    LSLegChoice *drawing = self.isDrawingPath && self.drawFrom ? LSLegChoiceOf(self.drawFrom) : nil;
    BOOL followed = drawing && !drawing.transport;
    double speed = drawing ? drawing.speedKmh : NAN;
    [self keepDrawing];
    if (followed) { drawing.transport = 0; drawing.speedKmh = speed; }
    [self willEditRoute:@"changed the path"];
    self.routePathIndex = self.profileSegment.selectedSegmentIndex;
    BOOL shouldRefetch = self.startPin && self.endPin;
    LSHapticSelection();
    // A leg set to the path the whole route now takes simply follows the route again.
    MKDirectionsTransportType routeType = [self routePathType];
    for (MKPointAnnotation *place in [self legDepartures]) {
        LSLegChoice *choice = LSLegChoiceOf(place);
        if (choice.transport == routeType) choice.transport = 0;
    }
    [self invalidateRouteDraft];
    [self updateRouteUI];
    if (shouldRefetch) [self fetchRoute];
}

- (void)tryOtherPath {
    // A leg that failed on a path of its own switches alone; otherwise the whole route does.
    NSInteger failed = self.routeFailedLeg;
    if (failed >= 0 && [self choiceForLeg:(NSUInteger)failed].transport) {
        MKDirectionsTransportType type = [self pathTypeForLeg:(NSUInteger)failed];
        [self setLeg:(NSUInteger)failed pathType:type == MKDirectionsTransportTypeAutomobile ? MKDirectionsTransportTypeWalking : MKDirectionsTransportTypeAutomobile];
        return;
    }
    // As a tap on the segments would.
    self.profileSegment.selectedSegmentIndex = [self routePathType] == MKDirectionsTransportTypeAutomobile ? 0 : 1;
    [self profileChanged];
}

// The path the recovery button offers: the other one for the leg (or route) that failed.
- (MKDirectionsTransportType)failedPathType {
    NSInteger failed = self.routeFailedLeg;
    if (failed >= 0 && (NSUInteger)failed < [self legDepartures].count) return [self pathTypeForLeg:(NSUInteger)failed];
    return [self routePathType];
}

- (void)fetchRoute {
    if (!self.startPin || !self.endPin || self.closed) return;
    [self cancelDirections];
    NSArray<LSRouteWaypoint *> *waypoints = [self draftWaypoints];
    for (NSUInteger index = 1; index < waypoints.count; index++) {
        CLLocation *a = [[CLLocation alloc] initWithLatitude:waypoints[index - 1].coordinate.latitude longitude:waypoints[index - 1].coordinate.longitude];
        CLLocation *b = [[CLLocation alloc] initWithLatitude:waypoints[index].coordinate.latitude longitude:waypoints[index].coordinate.longitude];
        // MapKit answers identical endpoints with a generic failure. A direct leg can be a few steps,
        // or a drawn round trip back to where it began.
        BOOL direct = [self pathTypeForLeg:index - 1] == LSTransportTypeDirect;
        if ([a distanceFromLocation:b] >= (direct ? 1 : 10) || [self drawnPointsForLeg:index - 1]) continue;
        [self setRouteFeedback:waypoints.count == 2
            ? @"From and To are the same place. Move one of them to build a route."
            : [NSString stringWithFormat:@"%@ and %@ are the same place. Move or remove one of them.", [self legName:index - 1 count:waypoints.count], [self legName:index count:waypoints.count]]
                          tone:LSRouteToneError];
        LSAnnounce(self.routeFeedback.text);
        [self updateRouteUI];
        return;
    }
    [self setRouteFeedback:@"Looking up the streets. The current session keeps running." tone:LSRouteToneBusy];
    self.routeFailedLeg = -1;
    // Each leg is looked up with its own path type; legs already looked up are reused.
    [self fetchLegs:waypoints legs:[NSMutableArray array] types:[self draftLegTypes] revision:self.routeRevision];
    // Every leg may have come from the cache, and the route is already built.
    if (self.directions || !self.fetchedRoute) [self updateRouteUI];
}

- (NSString *)legName:(NSUInteger)index count:(NSUInteger)count {
    if (index == 0) return @"From";
    if (index + 1 == count) return @"To";
    return [NSString stringWithFormat:@"Stop %lu", (unsigned long)index];
}

// One MapKit request per leg, in order, so each stop is actually visited. A leg whose ends and
// path type were looked up before is taken from the cache, so changing one leg's path or
// moving one stop only asks for the legs that changed.
- (void)fetchLegs:(NSArray<LSRouteWaypoint *> *)waypoints legs:(NSMutableArray<LSRouteLegPath *> *)legs
            types:(NSArray<NSNumber *> *)types revision:(NSUInteger)revision {
    NSUInteger index = legs.count;
    while (index + 1 < waypoints.count) {
        MKDirectionsTransportType type = types[index].unsignedIntegerValue;
        LSRouteLegPath *known = type == LSTransportTypeDirect ? [self directPathForLeg:index]
            : self.routeLegCache[LSLegCacheKey(waypoints[index].coordinate, waypoints[index + 1].coordinate, type)];
        if (!known) break;
        [legs addObject:known];
        index++;
    }
    if (index + 1 >= waypoints.count) { [self finishLegs:legs waypoints:waypoints]; return; }
    MKDirectionsTransportType transport = types[index].unsignedIntegerValue;
    if (waypoints.count > 2) {
        self.routeFeedback.text = [NSString stringWithFormat:@"Looking up part %lu of %lu of the route…", (unsigned long)index + 1, (unsigned long)waypoints.count - 1];
    }
    MKDirectionsRequest *request = [[MKDirectionsRequest alloc] init];
    request.source = [[MKMapItem alloc] initWithPlacemark:[[MKPlacemark alloc] initWithCoordinate:waypoints[index].coordinate]];
    request.destination = [[MKMapItem alloc] initWithPlacemark:[[MKPlacemark alloc] initWithCoordinate:waypoints[index + 1].coordinate]];
    request.transportType = transport;
    request.requestsAlternateRoutes = NO;
    self.directions = [self directionsForRequest:request];
    __weak typeof(self) weakSelf = self;
    [self.directions calculateDirectionsWithCompletionHandler:^(MKDirectionsResponse *response, NSError *error) {
        typeof(self) self = weakSelf;
        if (!self || self.closed || revision != self.routeRevision || self.tab != LSPickerTabRoute) return;
        self.directions = nil;
        MKRoute *leg = response.routes.firstObject;
        // Kept under the path type it was asked for, which is how the cache looks it up.
        LSRouteLegPath *path = leg && isfinite(leg.distance) && leg.distance > 0
            ? [LSRouteLegPath pathWithPolyline:leg.polyline expectedTravelTime:leg.expectedTravelTime transportType:transport] : nil;
        // On foot the way goes on to the pin itself, through a door or across a yard (#34).
        if (transport == MKDirectionsTransportTypeWalking) path = [path pathReachingFrom:waypoints[index].coordinate to:waypoints[index + 1].coordinate];
        if (error || !path) {
            [self.routeSpinner stopAnimating];
            BOOL notFound = error.code == MKErrorDirectionsNotFound || !error;
            NSString *between = waypoints.count == 2 ? @"these points" : [NSString stringWithFormat:@"%@ and %@", [self legName:index count:waypoints.count], [self legName:index + 1 count:waypoints.count]];
            NSString *none = transport == MKDirectionsTransportTypeAutomobile ? @"No way by road between %@. Follow streets on foot or a straight line, or move a point."
                                                                             : @"No way on foot between %@. Follow roads or a straight line, or move a point.";
            [self setRouteFeedback:notFound
                ? [NSString stringWithFormat:none, between]
                : (error.code == MKErrorLoadingThrottled ? @"Apple Maps is limiting requests. Wait a minute and tap Try again."
                                                         : @"Directions are unavailable right now. Check your connection and tap Try again.")
                              tone:LSRouteToneError];
            self.routeSuggestsOtherPath = notFound;
            self.routeFailedLeg = (NSInteger)index;
            LSAnnounce(self.routeFeedback.text);
            LSHapticWarning();
            [self updateRouteUI];
            return;
        }
        [self cacheLegPath:path from:waypoints[index].coordinate to:waypoints[index + 1].coordinate];
        [legs addObject:path];
        [self fetchLegs:waypoints legs:legs types:types revision:revision];
    }];
}

- (void)finishLegs:(NSArray<LSRouteLegPath *> *)legs waypoints:(NSArray<LSRouteWaypoint *> *)waypoints {
    [self.routeSpinner stopAnimating];
    // Speeds are read now: one may have changed while the directions were looked up.
    NSArray<NSNumber *> *speeds = [self draftLegSpeeds];
    // So are the waits at the stops; the places are the ones looked up, as moving one starts over.
    NSArray<LSRouteWaypoint *> *current = [self draftWaypoints];
    if (current.count == waypoints.count) waypoints = current;
    LSRoute *route = [LSRoute routeWithLegPaths:legs waypoints:waypoints transportType:[self routePathType]
                                      legSpeeds:speeds.count == legs.count ? speeds : nil];
    if (!route) {
        [self setRouteFeedback:@"This route could not be built. Move a point and try again." tone:LSRouteToneError];
        [self updateRouteUI];
        return;
    }
    [self showDraftRoute:route];
    [self setRouteFeedback:LSSessionController.shared.snapshot.mode == LSSessionModeOff
        ? @"Route ready. Tap Start route when you’re ready."
        : @"Route ready. Replace the applied session to follow it."
                      tone:LSRouteToneSuccess];
    [self routeWasBuilt];
    [self updateRouteUI];
    NSTimeInterval duration = [LSRouteSimulator estimatedDurationForRoute:route options:[self draftOptions]];
    // With VoiceOver, focus moves to the new route (its distance is read there), and the
    // queued announcement adds the rest.
    UIView *summary = !self.routeTripCard.hidden ? self.routeTripRow : (!self.routeStatsWrap.hidden ? self.routeStats.firstObject : nil);
    if (UIAccessibilityIsVoiceOverRunning() && summary.window) {
        UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, summary);
        LSAnnounce([NSString stringWithFormat:@"Route ready, about %@.", LSTimeLeftText(duration, YES)]);
    } else {
        LSAnnounce([NSString stringWithFormat:@"Route ready. %@, about %@.", LSSpokenDistance(route.distance), LSTimeLeftText(duration, YES)]);
    }
}

- (void)routeWasBuilt { LSHapticImpact(UIImpactFeedbackStyleLight); }

- (void)showDraftRoute:(LSRoute *)route {
    [self cancelRouteDrawIn];
    // The pin set last is still selected and stands twice as tall, partly under the header.
    for (id<MKAnnotation> pin in self.mapView.selectedAnnotations) [self.mapView deselectAnnotation:pin animated:LSMapAnimationsEnabled()];
    [self removeRouteOverlays];
    self.fetchedRoute = route;
    [self setRouteLine:route.polyline];
    BOOL drawIn = LSMapAnimationsEnabled() && self.mapView.window && !self.mapView.hidden && self.tab == LSPickerTabRoute;
    // Set before the overlays are added, so their renderers start hidden for the draw-in.
    self.routeDrawInPending = drawIn;
    [self addRouteOverlays];
    [self focusMapOnRect:self.routePolyline.boundingMapRect animated:LSMapAnimationsEnabled()];
    if (drawIn) [self waitToDrawRoute:self.routeDrawRevision attempt:0 lastRect:MKMapRectNull];
    [self refreshRoads];
}

- (MKDirections *)directionsForRequest:(MKDirectionsRequest *)request {
    return [[MKDirections alloc] initWithRequest:request];
}

#pragma mark - Route overlays

- (void)addRouteOverlays {
    MKMapView *map = self.mapView;
    if (!self.routePolyline || !map) return;
    if (![map.overlays containsObject:self.routePolyline]) [map addOverlay:self.routePolyline];
    [self syncRouteCasing];
}

- (void)removeRouteOverlays {
    if (self.routePolyline) [self.mapView removeOverlay:self.routePolyline];
    if (self.routeCasing) [self.mapView removeOverlay:self.routeCasing];
    if (self.routeTrail) [self.mapView removeOverlay:self.routeTrail];
    if (self.routeArrows) [self.mapView removeOverlay:self.routeArrows];
}

// The line, with its outline, the grey of its travelled part and its arrows.
- (void)setRouteLine:(nullable MKPolyline *)line {
    self.routePolyline = line;
    self.routeCasing = line ? [MKPolyline polylineWithPoints:line.points count:line.pointCount] : nil;
    self.routeTrail = line ? [MKPolyline polylineWithPoints:line.points count:line.pointCount] : nil;
    self.routeArrows = line ? [[LSRouteArrows alloc] initWithLine:line] : nil;
}

// The shell shows and hides the route line per tab and after a map retry; its outline and arrows
// follow it.
- (void)syncRouteCasing {
    MKMapView *map = self.mapView;
    MKPolyline *casing = self.routeCasing;
    if (!casing || !map) return;
    NSArray *overlays = map.overlays;
    BOOL lineShown = self.routePolyline && [overlays containsObject:self.routePolyline];
    BOOL casingShown = [overlays containsObject:casing];
    if (lineShown && !casingShown) [map insertOverlay:casing belowOverlay:self.routePolyline];
    else if (!lineShown && casingShown) [map removeOverlay:casing];
    BOOL trailShown = self.routeTrail && [overlays containsObject:self.routeTrail];
    if (lineShown && !trailShown && self.routeTrail) [map insertOverlay:self.routeTrail belowOverlay:self.routePolyline];
    else if (!lineShown && trailShown) [map removeOverlay:self.routeTrail];
    BOOL arrowsShown = self.routeArrows && [overlays containsObject:self.routeArrows];
    if (lineShown && !arrowsShown && self.routeArrows) [map insertOverlay:self.routeArrows aboveOverlay:self.routePolyline];
    else if (!lineShown && arrowsShown) [map removeOverlay:self.routeArrows];
}

// Screen points per map point, also with the map turned.
- (double)mapZoom {
    MKMapView *map = self.mapView;
    CGPoint middle = CGPointMake(CGRectGetMidX(map.bounds), CGRectGetMidY(map.bounds));
    if (map.bounds.size.width < 1) return 0;
    CLLocationCoordinate2D a = [map convertPoint:middle toCoordinateFromView:map];
    CLLocationCoordinate2D b = [map convertPoint:CGPointMake(middle.x + 60, middle.y) toCoordinateFromView:map];
    if (!CLLocationCoordinate2DIsValid(a) || !CLLocationCoordinate2DIsValid(b)) return 0;
    MKMapPoint from = MKMapPointForCoordinate(a), to = MKMapPointForCoordinate(b);
    double apart = hypot(to.x - from.x, to.y - from.y);
    return apart > 0 && isfinite(apart) ? 60 / apart : 0;
}

- (void)mapZoomChanged {
    LSRouteArrowRenderer *arrows = self.routeArrowRenderer;
    double zoom = [self mapZoom];
    if (!arrows || !(zoom > 0) || fabs(zoom / MAX(arrows.zoom, 1e-12) - 1) < 0.04) return;
    arrows.zoom = zoom;
    [arrows setNeedsDisplay];
}

- (void)restyleRouteOverlays {
    [self refreshDrawing];
    UITraitCollection *traits = self.mapView.traitCollection;
    if ([self.routeLineRenderer isKindOfClass:LSRouteLineRenderer.class]) {
        LSRouteLineRenderer *line = (LSRouteLineRenderer *)self.routeLineRenderer;
        line.lineWidth = LSRouteLineWidth();
        [line applyTraveled:line.traveled traits:traits];
        [line setNeedsDisplay];
    }
    if ([self.routeCasingRenderer isKindOfClass:LSRouteCasingRenderer.class]) {
        LSRouteCasingRenderer *casing = (LSRouteCasingRenderer *)self.routeCasingRenderer;
        casing.lineWidth = LSRouteLineWidth() + 4;
        [casing applyTraits:traits];
        [casing setNeedsDisplay];
    }
    if ([self.routeTrailRenderer isKindOfClass:LSRouteCasingRenderer.class]) {
        LSRouteCasingRenderer *trail = (LSRouteCasingRenderer *)self.routeTrailRenderer;
        trail.lineWidth = LSRouteLineWidth();
        [trail applyTraits:traits];
        [trail setNeedsDisplay];
    }
    [self.routeArrowRenderer applyTraits:traits];
    [self.routeArrowRenderer setNeedsDisplay];
}

// What the route is drawn with, to dim, hide or show it as one. The grey has an alpha of its own.
- (NSArray<MKOverlayRenderer *> *)routeRenderers {
    NSMutableArray<MKOverlayRenderer *> *renderers = [NSMutableArray array];
    for (id renderer in @[self.routeLineRenderer ?: (id)NSNull.null, self.routeCasingRenderer ?: (id)NSNull.null, self.routeArrowRenderer ?: (id)NSNull.null]) {
        if ([renderer isKindOfClass:MKOverlayRenderer.class]) [renderers addObject:renderer];
    }
    return renderers;
}

// How far along the drawn route the applied playback is, in the polyline's own length measure.
- (double)traveledLocation {
    LSRouteSimulator *engine = LSRouteSimulator.shared;
    LSRoute *route = self.fetchedRoute;
    if (!route || self.routeDraftChanged || engine.route != route || route.polyline != self.routePolyline || route.pointCount < 2) return 0;
    double total = route.distance;
    BOOL complete = engine.totalDistance > 0 && engine.distanceCovered >= engine.totalDistance;
    if (complete) return 1;
    if (!engine.isSimulating || !(total > 0)) return 0;
    double covered = MIN(total, MAX(0, engine.distanceCovered));
    const double *cumulative = route.cumulativeDistances;
    NSUInteger low = 0, high = route.pointCount - 1;
    while (high - low > 1) {
        NSUInteger middle = (low + high) / 2;
        if (cumulative[middle] <= covered) low = middle; else high = middle;
    }
    double span = cumulative[high] - cumulative[low];
    double t = span > 0 ? MIN(1, MAX(0, (covered - cumulative[low]) / span)) : 0;
    MKPolyline *polyline = self.routePolyline;
    CGFloat a = [polyline locationAtPointIndex:low], b = [polyline locationAtPointIndex:high];
    double location = a + (b - a) * t;
    return isfinite(location) ? MIN(1, MAX(0, location)) : 0;
}

- (void)updateRouteTraveled:(BOOL)force {
    if (![self.routeLineRenderer isKindOfClass:LSRouteLineRenderer.class]) return;
    LSRouteLineRenderer *renderer = (LSRouteLineRenderer *)self.routeLineRenderer;
    double location = [self traveledLocation];
    if (fabs(location - self.routeTraveledShown) < 1e-5) return;
    // Redrawing the overlay is the costly part, so it trails the marker about once a second;
    // starting, finishing and resets apply at once.
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    BOOL jump = (location <= 0) != (self.routeTraveledShown <= 0) || location >= 1 || location < self.routeTraveledShown;
    if (!force && !jump && now - self.routeTraveledAt < 1.0) return;
    self.routeTraveledShown = location;
    self.routeTraveledAt = now;
    [renderer applyTraveled:location traits:self.mapView.traitCollection];
    [renderer setNeedsDisplay];
    [self updateRouteTrail];
}

// Only while there is a travelled part: its edge would show along the whole line.
- (CGFloat)routeTrailAlpha { return self.routeTraveledShown > 0 && self.routeTraveledShown < 1 ? [self routeLineAlpha] : 0; }
- (void)updateRouteTrail {
    MKPolylineRenderer *trail = self.routeTrailRenderer;
    if (!trail || fabs(trail.alpha - [self routeTrailAlpha]) < 0.001) return;
    trail.alpha = [self routeTrailAlpha];
    [trail setNeedsDisplay];
}

#pragma mark - Draw-in

- (void)cancelRouteDrawIn {
    self.routeDrawRevision++;
    self.routeDrawInPending = NO;
    [self.routeTraceView removeFromSuperview];
    self.routeTraceView = nil;
    [self revealRouteOverlays];
    [self stopWatchingMapGestures];
    // Markers held back for the draw-in come back at once, as they were.
    NSArray<MKAnnotationView *> *markers = self.routeHiddenMarkers;
    NSArray<NSNumber *> *alphas = self.routeHiddenMarkerAlphas;
    self.routeHiddenMarkers = nil;
    self.routeHiddenMarkerAlphas = nil;
    [markers enumerateObjectsUsingBlock:^(MKAnnotationView *view, NSUInteger index, __unused BOOL *stop) {
        view.alpha = index < alphas.count ? (CGFloat)alphas[index].doubleValue : 1;
        view.transform = CGAffineTransformIdentity;
    }];
}

// The trace is drawn in screen points and cannot follow a moving map, so a pan, pinch or
// rotation ends the draw-in at once. The relay rides on each recognizer, so it can never
// outlive one that still points at it.
- (void)watchMapGesturesForDrawIn {
    [self stopWatchingMapGestures];
    MKMapView *map = self.mapView;
    if (!map) return;
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:map];
    for (UIView *child in map.subviews) {
        [views addObject:child];
        [views addObjectsFromArray:child.subviews];
    }
    LSRouteGestureRelay *relay = [[LSRouteGestureRelay alloc] init];
    __weak typeof(self) weakSelf = self;
    relay.moved = ^{ [weakSelf mapMovedDuringDrawIn]; };
    NSMutableArray<UIGestureRecognizer *> *watched = [NSMutableArray array];
    for (UIView *view in views) {
        for (UIGestureRecognizer *gesture in view.gestureRecognizers) {
            BOOL moves = [gesture isKindOfClass:UIPanGestureRecognizer.class] || [gesture isKindOfClass:UIPinchGestureRecognizer.class] ||
                         [gesture isKindOfClass:UIRotationGestureRecognizer.class] ||
                         ([gesture isKindOfClass:UITapGestureRecognizer.class] && (((UITapGestureRecognizer *)gesture).numberOfTapsRequired >= 2 ||
                                                                                       ((UITapGestureRecognizer *)gesture).numberOfTouchesRequired >= 2));
            if (!moves || [watched containsObject:gesture]) continue;
            [gesture addTarget:relay action:@selector(fire:)];
            objc_setAssociatedObject(gesture, &ls_routeRelayKey, relay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [watched addObject:gesture];
        }
    }
    self.routeDrawGestures = watched;
}

- (void)stopWatchingMapGestures {
    for (UIGestureRecognizer *gesture in self.routeDrawGestures) {
        id relay = objc_getAssociatedObject(gesture, &ls_routeRelayKey);
        if (relay) [gesture removeTarget:relay action:@selector(fire:)];
        objc_setAssociatedObject(gesture, &ls_routeRelayKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    self.routeDrawGestures = nil;
}

- (void)mapMovedDuringDrawIn {
    UIView *trace = self.routeTraceView;
    if (!trace) return;
    self.routeTraceView = nil;
    // A quick fade rather than a cut, short enough that the drift under the finger stays small.
    [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ trace.alpha = 0; }
                     completion:^(__unused BOOL finished) { [trace removeFromSuperview]; }];
    [self finishRouteDrawIn:self.routeDrawRevision];
}

// From, the stops in order, then To: the order they land in after the draw-in.
- (NSArray<MKAnnotationView *> *)routeMarkerViews {
    NSMutableArray<id<MKAnnotation>> *pins = [NSMutableArray array];
    if (self.startPin) [pins addObject:self.startPin];
    [pins addObjectsFromArray:self.routeStops];
    if (self.endPin) [pins addObject:self.endPin];
    NSMutableArray<MKAnnotationView *> *views = [NSMutableArray array];
    for (id<MKAnnotation> pin in pins) {
        MKAnnotationView *view = [self.mapView viewForAnnotation:pin];
        if (view.window && !view.hidden) [views addObject:view];
    }
    return views;
}

- (void)revealRouteOverlays {
    for (MKOverlayRenderer *renderer in [self routeRenderers]) {
        if (renderer.alpha >= 1) continue;
        renderer.alpha = 1;
        [renderer setNeedsDisplay];
    }
    [self updateRouteTrail];
}

// Waits for the camera move to the new route to settle (the visible rect stops changing),
// then traces the route on screen. Gives up and simply shows it after about 1.5 s.
- (void)waitToDrawRoute:(NSUInteger)revision attempt:(NSUInteger)attempt lastRect:(MKMapRect)last {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (!self || revision != self.routeDrawRevision) return;
        MKMapRect rect = self.mapView.visibleMapRect;
        if (attempt > 0 && MKMapRectEqualToRect(rect, last)) { [self drawRouteIn:revision]; return; }
        if (attempt >= 10) { [self finishRouteDrawIn:revision]; return; }
        [self waitToDrawRoute:revision attempt:attempt + 1 lastRect:rect];
    });
}

// The route draws itself from From to To with a bright head, on Core Animation layers between
// the map and its markers; the real overlay appears underneath as the trace fades, and the
// markers then land one after another.
- (void)drawRouteIn:(NSUInteger)revision {
    MKMapView *map = self.mapView;
    MKPolyline *polyline = self.routePolyline;
    CGFloat length = 0;
    UIBezierPath *path = polyline && map.window && !map.hidden && self.tab == LSPickerTabRoute ? LSTracePath(map, polyline, &length) : nil;
    if (!path) { [self finishRouteDrawIn:revision]; return; }
    UITraitCollection *traits = map.traitCollection;
    UIView *trace = [[UIView alloc] initWithFrame:map.bounds];
    trace.userInteractionEnabled = NO;
    trace.accessibilityElementsHidden = YES;
    trace.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    CAShapeLayer *casing = LSTraceLayer(path, [LSRouteCasingColor() resolvedColorWithTraitCollection:traits], LSRouteLineWidth() + 4);
    CAShapeLayer *line = LSTraceLayer(path, [LSRouteColor() resolvedColorWithTraitCollection:traits], LSRouteLineWidth());
    UIColor *routeColor = [LSRouteColor() resolvedColorWithTraitCollection:traits];
    CALayer *head = [CALayer layer];
    head.bounds = CGRectMake(0, 0, 14, 14);
    head.cornerRadius = 7;
    head.backgroundColor = UIColor.whiteColor.CGColor;
    head.borderColor = routeColor.CGColor;
    head.borderWidth = 3;
    head.shadowColor = routeColor.CGColor;
    head.shadowOpacity = 0.6;
    head.shadowRadius = 6;
    head.shadowOffset = CGSizeZero;
    head.shadowPath = [UIBezierPath bezierPathWithOvalInRect:head.bounds].CGPath;
    head.position = path.currentPoint;
    [trace.layer addSublayer:casing];
    [trace.layer addSublayer:line];
    [trace.layer addSublayer:head];
    // Below the view that holds the markers, so the trace never paints over a pin; when that
    // view cannot be found the trace goes on top, with the markers hidden until it is done.
    // Only directly under the map (or one level down) and untransformed, where map points and
    // the host's points line up.
    NSArray<MKAnnotationView *> *markers = [self routeMarkerViews];
    UIView *markerHost = markers.firstObject.superview;
    UIView *hostParent = markerHost.superview;
    BOOL placeable = markerHost && markerHost != map && hostParent && (hostParent == map || hostParent.superview == map) &&
                     CGAffineTransformIsIdentity(markerHost.transform) && CGAffineTransformIsIdentity(hostParent.transform);
    if (placeable) {
        trace.frame = [map convertRect:map.bounds toView:hostParent];
        [hostParent insertSubview:trace belowSubview:markerHost];
    } else {
        [map addSubview:trace];
    }
    self.routeTraceView = trace;
    [self watchMapGesturesForDrawIn];
    // The markers land after the line. Not with VoiceOver, where hiding a pin would lose its
    // focus, and not ones MapKit has already faded out to avoid a collision.
    NSMutableArray<MKAnnotationView *> *hidden = [NSMutableArray array];
    NSMutableArray<NSNumber *> *alphas = [NSMutableArray array];
    if (!UIAccessibilityIsVoiceOverRunning()) {
        for (MKAnnotationView *view in markers) {
            if (view.alpha < 0.01) continue;
            [hidden addObject:view];
            [alphas addObject:@(view.alpha)];
            view.alpha = 0;
            view.transform = CGAffineTransformMakeScale(0.5, 0.5);
        }
    }
    self.routeHiddenMarkers = hidden;
    self.routeHiddenMarkerAlphas = alphas;
    NSTimeInterval duration = MIN(0.9, MAX(0.5, length / 1000.0));
    CAMediaTimingFunction *timing = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    __weak typeof(self) weakSelf = self;
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{ [weakSelf finishRouteDrawIn:revision]; }];
    CABasicAnimation *draw = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
    draw.fromValue = @0;
    draw.toValue = @1;
    draw.duration = duration;
    draw.timingFunction = timing;
    [casing addAnimation:draw forKey:@"draw"];
    [line addAnimation:draw forKey:@"draw"];
    CAKeyframeAnimation *move = [CAKeyframeAnimation animationWithKeyPath:@"position"];
    move.path = path.CGPath;
    move.calculationMode = kCAAnimationPaced;
    move.duration = duration;
    move.timingFunction = timing;
    [head addAnimation:move forKey:@"move"];
    [CATransaction commit];
    // Backstop in case the animation never reports back; finishing twice is harmless.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((duration + 1.0) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf finishRouteDrawIn:revision];
    });
}

- (void)finishRouteDrawIn:(NSUInteger)revision {
    if (revision != self.routeDrawRevision) return;
    self.routeDrawInPending = NO;
    [self revealRouteOverlays];
    [self stopWatchingMapGestures];
    UIView *trace = self.routeTraceView;
    self.routeTraceView = nil;
    if (trace) {
        [UIView animateWithDuration:0.25 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ trace.alpha = 0; }
                         completion:^(__unused BOOL finished) { [trace removeFromSuperview]; }];
    }
    // The markers spring in 60 ms apart, From first and To last.
    NSArray<MKAnnotationView *> *markers = self.routeHiddenMarkers;
    NSArray<NSNumber *> *alphas = self.routeHiddenMarkerAlphas;
    self.routeHiddenMarkers = nil;
    self.routeHiddenMarkerAlphas = nil;
    if (!markers.count) return;
    LSHapticPinDrop();
    __weak typeof(self) weakSelf = self;
    [markers enumerateObjectsUsingBlock:^(MKAnnotationView *view, NSUInteger index, __unused BOOL *stop) {
        CGFloat alpha = index < alphas.count ? (CGFloat)alphas[index].doubleValue : 1;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(index * 0.06 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            // A newer draw-in may have hidden this marker again in the meantime.
            if ([weakSelf.routeHiddenMarkers containsObject:view]) return;
            LSAnimateBouncy(^{
                view.alpha = alpha;
                view.transform = CGAffineTransformIdentity;
            }, nil);
        });
    }];
}

#pragma mark - Options

- (LSPlaybackOptions *)draftOptions {
    LSPlaybackOptions *options = [LSPlaybackOptions optionsWithSpeedKmh:self.draftSpeedKmh];
    PersistenceManager *store = PersistenceManager.shared;
    options.smooth = store.smoothMotion;
    options.accelerationProfile = (LSAccelerationProfile)store.accelerationProfile;
    options.stopDwell = store.stopDwell;
    options.variation = store.speedVariation;
    options.followsLimits = store.roadLimits;
    options.limitFactor = [self limitFactor];
    options.stopsAtLights = store.roadLights;
    options.losesSignal = store.roadTunnels;
    options.followsTraffic = store.roadTraffic;
    // A playing run keeps its pattern; the next one plays the one its trip time was worked out with.
    options.variationSeed = [self isPlayingDraft] ? LSRouteSimulator.shared.options.variationSeed : self.draftVariationSeed;
    options.recordedPace = self.draftRecordedPace && self.fetchedRoute.hasTiming;
    options.paceMultiplier = isfinite(self.draftPaceMultiplier) && self.draftPaceMultiplier >= 0.1 ? self.draftPaceMultiplier : 1;
    return options.isValid ? options : [LSPlaybackOptions optionsWithSpeedKmh:5];
}

- (LSRoute *)currentVersionOfRoute:(LSRoute *)route {
    LSRoute *draft = self.fetchedRoute;
    return draft && [draft hasSamePathAs:route] && draft.legs.count == route.legs.count ? draft : route;
}

// The planner shows a route with the way it plays, and changes to one setting send them all.
- (void)adoptSettingsOfOptions:(LSPlaybackOptions *)options roads:(BOOL)roads {
    PersistenceManager *store = PersistenceManager.shared;
    store.smoothMotion = options.smooth;
    store.accelerationProfile = options.accelerationProfile;
    store.stopDwell = options.stopDwell;
    // Off too, once a variation was ever chosen; before that, Jog and Run may still bring theirs.
    if (options.variation > 0 || store.speedVariationWasChosen) store.speedVariation = options.variation;
    if (!roads) return;
    store.roadLimits = options.followsLimits;
    self.draftLimitFactor = options.limitFactor;
    store.roadLights = options.stopsAtLights;
    store.roadTunnels = options.losesSignal;
    store.roadTraffic = options.followsTraffic;
}

- (BOOL)isPlayingDraft {
    return !self.routeDraftChanged && self.fetchedRoute && self.fetchedRoute == LSSessionController.shared.retainedRoute && LSRouteSimulator.shared.isSimulating;
}

- (void)optionsChanged:(NSString *)message {
    if ([self isPlayingDraft]) {
        [LSSessionController.shared updatePlaybackOptions:[self draftOptions]];
        if (message) [self setRouteFeedback:message tone:LSRouteToneInfo];
    }
    [self updateRouteUI];
}

- (UIMenu *)motionMenu {
    PersistenceManager *store = PersistenceManager.shared;
    __weak typeof(self) weakSelf = self;
    UIAction *steady = [UIAction actionWithTitle:@"Steady speed" image:[UIImage systemImageNamed:@"equal"] identifier:nil handler:^(__unused UIAction *action) {
        PersistenceManager.shared.smoothMotion = NO;
        [weakSelf optionsChanged:@"Motion updated: steady speed."];
    }];
    steady.subtitle = @"Moves at the set speed the whole way";
    steady.state = store.smoothMotion ? UIMenuElementStateOff : UIMenuElementStateOn;
    NSMutableArray *styles = [NSMutableArray arrayWithObject:steady];
    NSArray *names = @[@"Smooth · Gentle", @"Smooth · Normal", @"Smooth · Sporty"];
    NSArray *details = @[@"Eases off early, like a careful driver", @"Speeds up, brakes and slows for turns", @"Quicker starts and later braking"];
    for (NSInteger profile = 0; profile < 3; profile++) {
        UIAction *action = [UIAction actionWithTitle:names[profile] image:nil identifier:nil handler:^(__unused UIAction *item) {
            PersistenceManager.shared.smoothMotion = YES;
            PersistenceManager.shared.accelerationProfile = profile;
            [weakSelf optionsChanged:@"Motion updated."];
        }];
        action.subtitle = details[profile];
        action.state = store.smoothMotion && store.accelerationProfile == profile ? UIMenuElementStateOn : UIMenuElementStateOff;
        [styles addObject:action];
    }
    UIMenu *motion = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline | UIMenuOptionsSingleSelection children:styles];
    NSMutableArray<UIMenuElement *> *levels = [NSMutableArray array];
    for (NSInteger level = 0; level <= 5; level++) {
        UIAction *action = [UIAction actionWithTitle:kLSVariationNames[level] image:nil identifier:nil handler:^(__unused UIAction *item) {
            PersistenceManager.shared.speedVariation = level;
            [weakSelf optionsChanged:level ? @"The speed now varies along the way." : @"The speed no longer varies."];
        }];
        action.subtitle = level ? [NSString stringWithFormat:@"Up to %ld%% slower or faster", lround(LSMotionVariationForLevel((int)level) * 100)] : @"Keeps to the set speed";
        action.state = store.speedVariation == level ? UIMenuElementStateOn : UIMenuElementStateOff;
        [levels addObject:action];
    }
    UIMenu *variation = [UIMenu menuWithTitle:@"Speed variation" image:[UIImage systemImageNamed:@"waveform.path"] identifier:nil options:UIMenuOptionsSingleSelection children:levels];
    variation.subtitle = kLSVariationNames[MAX(0, MIN(5, store.speedVariation))];
    return [UIMenu menuWithTitle:@"Motion" children:@[motion, variation]];
}

- (UIMenu *)waitMenu {
    double current = PersistenceManager.shared.stopDwell;
    __weak typeof(self) weakSelf = self;
    NSMutableArray *items = [NSMutableArray array];
    BOOL matched = NO;
    for (NSNumber *value in @[@0, @15, @30, @60, @120, @300]) {
        double seconds = value.doubleValue;
        UIAction *action = [UIAction actionWithTitle:seconds > 0 ? LSWaitText(seconds) : @"Don't wait" image:nil identifier:nil handler:^(__unused UIAction *item) {
            [weakSelf setStopWait:seconds];
        }];
        if (fabs(current - seconds) < 0.5) { action.state = UIMenuElementStateOn; matched = YES; }
        [items addObject:action];
    }
    UIAction *custom = [UIAction actionWithTitle:matched ? @"Custom…" : [NSString stringWithFormat:@"Custom (%@)…", LSWaitText(current)] image:[UIImage systemImageNamed:@"slider.horizontal.3"] identifier:nil handler:^(__unused UIAction *item) {
        [weakSelf enterCustomWait];
    }];
    if (!matched) custom.state = UIMenuElementStateOn;
    [items addObject:custom];
    return [UIMenu menuWithTitle:@"Wait at each stop" image:nil identifier:nil options:UIMenuOptionsSingleSelection children:items];
}

- (void)setStopWait:(double)seconds {
    if (!isfinite(seconds) || seconds < 0 || seconds > 3600) return;
    if (fabs(PersistenceManager.shared.stopDwell - seconds) > 0.01) [self willEditRoute:@"changed the wait at stops" scope:LSRouteEditWaits];
    PersistenceManager.shared.stopDwell = seconds;
    BOOL own = NO;
    for (LSStopAnnotation *stop in self.routeStops) own = own || isfinite(LSLegChoiceOf(stop).wait);
    [self optionsChanged:own ? @"Wait at stops updated. Stops with a wait of their own keep it." : @"Wait at stops updated."];
}

// How long one stop waits, such as a gate that takes a minute to open (#34).
- (UIMenu *)waitMenuForStop:(LSStopAnnotation *)stop {
    double own = LSLegChoiceOf(stop).wait, common = PersistenceManager.shared.stopDwell;
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
    int visit = [self visitOfPlace:stop].kind;
    BOOL usual = visit == LSVisitGate || visit == LSVisitDriveThru;
    UIAction *same = [UIAction actionWithTitle:usual ? @"As long as usual" : @"Like the other stops" image:nil identifier:nil handler:^(__unused UIAction *item) { [weakSelf setWait:NAN forStop:stop]; }];
    same.subtitle = visit == LSVisitDriveThru ? @"1 to 2 min at the speaker, and at the window" : LSWaitText(visit == LSVisitGate ? kLSGateWait : common);
    same.state = isfinite(own) ? UIMenuElementStateOff : UIMenuElementStateOn;
    [items addObject:same];
    BOOL matched = !isfinite(own);
    for (NSNumber *value in @[@0, @15, @30, @(kLSGateWait), @120, @300]) {
        double seconds = value.doubleValue;
        UIAction *action = [UIAction actionWithTitle:seconds > 0 ? LSWaitText(seconds) : @"Don't wait" image:nil identifier:nil
                                             handler:^(__unused UIAction *item) { [weakSelf setWait:seconds forStop:stop]; }];
        if (seconds == kLSGateWait && !usual) { action.subtitle = @"A gate or barrier"; action.image = [UIImage systemImageNamed:@"hand.raised"]; }
        if (isfinite(own) && fabs(own - seconds) < 0.5) { action.state = UIMenuElementStateOn; matched = YES; }
        [items addObject:action];
    }
    UIAction *custom = [UIAction actionWithTitle:matched ? @"Custom…" : [NSString stringWithFormat:@"Custom (%@)…", LSWaitText(own)]
                                           image:[UIImage systemImageNamed:@"slider.horizontal.3"] identifier:nil handler:^(__unused UIAction *item) {
        typeof(self) self = weakSelf;
        NSUInteger index = [self.routeStops indexOfObjectIdenticalTo:stop];
        if (!self || index == NSNotFound) return;
        [self askForWait:[NSString stringWithFormat:@"Wait at stop %lu", (unsigned long)index + 1] current:isfinite(own) ? own : (usual ? (visit == LSVisitGate ? kLSGateWait : 90) : common)
                    save:^(double seconds) { [weakSelf setWait:seconds forStop:stop]; }];
    }];
    if (!matched) custom.state = UIMenuElementStateOn;
    [items addObject:custom];
    return [UIMenu menuWithTitle:@"Wait here" image:nil identifier:nil options:UIMenuOptionsSingleSelection children:items];
}

- (void)setWait:(double)seconds forStop:(LSStopAnnotation *)stop {
    NSUInteger index = [self.routeStops indexOfObjectIdenticalTo:stop];
    if (index == NSNotFound || (isfinite(seconds) && (seconds < 0 || seconds > 3600))) return;
    LSLegChoice *choice = LSLegChoiceOf(stop);
    if (isfinite(seconds) ? isfinite(choice.wait) && fabs(choice.wait - seconds) < 0.01 : !isfinite(choice.wait)) return;
    [self willEditRoute:[NSString stringWithFormat:@"changed the wait at stop %lu", (unsigned long)index + 1]];
    choice.wait = seconds;
    LSHapticSelection();
    [self applyWaitsToDraft];
    int visit = [self visitOfPlace:stop].kind;
    NSString *text = !isfinite(seconds) ? (visit == LSVisitGate || visit == LSVisitDriveThru ? @"waits as long as usual" : @"waits like the other stops") : (seconds > 0 ? [NSString stringWithFormat:@"waits %@", LSWaitText(seconds)] : @"no longer waits");
    NSString *message = [NSString stringWithFormat:@"Stop %lu %@.", (unsigned long)index + 1, text];
    if ([self isPlayingDraft]) [self setRouteFeedback:message tone:LSRouteToneInfo];
    [self rebuildStopRows];
    [self updateRouteUI];
    LSAnnounce(message);
    [self focusStopAtIndex:index];
}

// Like a leg's speed, a wait needs no directions: the built route takes it, also while it plays.
- (void)applyWaitsToDraft {
    LSRoute *route = self.fetchedRoute;
    if (!route || route.fromTrack || route.waypoints.count != self.routeStops.count + 2) return;
    NSMutableArray<NSNumber *> *waits = [NSMutableArray arrayWithObject:@(NAN)];
    for (LSStopAnnotation *stop in self.routeStops) [waits addObject:@(LSLegChoiceOf(stop).wait)];
    [waits addObject:@(NAN)];
    BOOL applied = route == LSSessionController.shared.retainedRoute;
    LSRoute *updated = [route routeWithWaits:waits];
    if (!updated) return;
    if (applied && ![LSSessionController.shared updatePlayingRoute:updated]) self.routeDraftChanged = YES;
    self.fetchedRoute = updated;
}

// "waits 30 s per stop", or the total once stops differ; nil without waits.
- (double)waitOfRoute:(LSRoute *)route {
    double total = 0;
    for (NSUInteger index = 0; index < route.stopDistances.count; index++) {
        if (route.stopDwells[index].doubleValue >= 0) continue; // Part of a drive-thru.
        double own = [route ownWaitAtStopIndex:index];
        total += isfinite(own) ? own : PersistenceManager.shared.stopDwell;
    }
    return total;
}
- (nullable NSString *)waitSummaryOfRoute:(LSRoute *)route {
    double common = PersistenceManager.shared.stopDwell, total = [self waitOfRoute:route];
    BOOL differs = NO;
    for (NSUInteger index = 0; index < route.stopDistances.count; index++) {
        if (route.stopDwells[index].doubleValue >= 0) continue;
        double own = [route ownWaitAtStopIndex:index];
        differs = differs || (isfinite(own) && fabs(own - common) > 0.01);
    }
    if (total <= 0) return nil;
    return differs ? [NSString stringWithFormat:@"waits %@ in all", LSWaitText(total)] : [NSString stringWithFormat:@"waits %@ per stop", LSWaitText(common)];
}

// The confirm button follows the typed value, and the message says what is allowed.
- (void)validateAlert:(UIAlertController *)alert action:(UIAlertAction *)save valid:(BOOL (^)(NSNumber *number))valid help:(NSString *)help error:(NSString *)error {
    __weak UIAlertController *weakAlert = alert;
    __weak UIAlertAction *weakSave = save;
    void (^check)(void) = ^{
        NSNumber *number = LSParseDecimal(weakAlert.textFields.firstObject.text, NSLocale.currentLocale);
        BOOL ok = number && valid(number);
        weakSave.enabled = ok;
        weakAlert.message = ok ? help : error;
    };
    [alert.textFields.firstObject addAction:[UIAction actionWithHandler:^(__unused UIAction *action) { check(); }] forControlEvents:UIControlEventEditingChanged];
    check();
}

- (void)enterCustomWait {
    __weak typeof(self) weakSelf = self;
    [self askForWait:@"Wait at each stop" current:PersistenceManager.shared.stopDwell save:^(double seconds) { [weakSelf setStopWait:seconds]; }];
}

- (void)askForWait:(NSString *)title current:(double)seconds save:(void (^)(double seconds))save {
    NSString *help = @"Enter minutes, from 0 to 60. Decimals are fine, like 1.5.";
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:help preferredStyle:UIAlertControllerStyleAlert];
    double current = seconds / 60.0;
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.keyboardType = UIKeyboardTypeDecimalPad;
        // Two decimals of a minute come back as the same whole second.
        field.text = LSFormatDecimal(current, 2);
        field.placeholder = @"minutes";
        field.accessibilityLabel = @"Wait in minutes";
    }];
    __weak UIAlertController *weakAlert = alert;
    UIAlertAction *confirm = [UIAlertAction actionWithTitle:@"Set wait" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSNumber *number = LSParseDecimal(weakAlert.textFields.firstObject.text, NSLocale.currentLocale);
        if (number && number.doubleValue >= 0 && number.doubleValue <= 60) save(round(number.doubleValue * 60));
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:confirm];
    alert.preferredAction = confirm;
    [self validateAlert:alert action:confirm valid:^BOOL(NSNumber *number) { return number.doubleValue >= 0 && number.doubleValue <= 60; }
                   help:help error:@"Enter a number of minutes from 0 to 60."];
    [self presentViewController:alert animated:LSMapAnimationsEnabled() completion:nil];
}

#pragma mark - Finish in

- (UIMenu *)finishMenu {
    LSRoute *route = self.fetchedRoute;
    __weak typeof(self) weakSelf = self;
    NSMutableArray *items = [NSMutableArray array];
    UIAction *match = nil;
    // Apple Maps knows no time for a direct leg.
    if (route.expectedTravelTime > 60 && !route.fromTrack && ![self directLegs].count) {
        // Apple's time ends at the garage; what is driven inside comes on top.
        NSTimeInterval inside = [LSRouteSimulator visitDurationForRoute:route options:[self draftOptions]];
        NSTimeInterval waits = [self waitOfRoute:route];
        NSTimeInterval eta = route.expectedTravelTime + (isfinite(inside) ? inside : 0) + waits;
        match = [UIAction actionWithTitle:[NSString stringWithFormat:@"Match Apple Maps (%@)", LSDuration(eta)] image:[UIImage systemImageNamed:@"applelogo"] identifier:nil handler:^(__unused UIAction *action) {
            [weakSelf finishIn:eta];
        }];
        match.subtitle = inside >= 30 ? (waits > 0 ? @"Apple's arrival estimate, plus the garage or drive-thru and the waits" : @"Apple's arrival estimate, plus the garage or drive-thru")
                                      : (waits > 0 ? @"Apple's arrival estimate, plus the waits at stops" : @"Apple's arrival estimate for this route");
        [items addObject:match];
    }
    if (route.hasTiming) {
        NSTimeInterval recorded = route.recordedDuration;
        UIAction *original = [UIAction actionWithTitle:[NSString stringWithFormat:@"As recorded (%@)", LSDuration(recorded)] image:[UIImage systemImageNamed:@"clock.arrow.circlepath"] identifier:nil handler:^(__unused UIAction *action) {
            typeof(self) self = weakSelf;
            [self willEditRoute:kLSSpeedEdit scope:LSRouteEditSpeed];
            self.draftRecordedPace = YES;
            self.draftPaceMultiplier = 1;
            [self optionsChanged:@"Playing at the recorded pace."];
        }];
        [items addObject:original];
    }
    UIAction *custom = [UIAction actionWithTitle:@"Finish in…" image:[UIImage systemImageNamed:@"timer"] identifier:nil handler:^(__unused UIAction *action) { [weakSelf enterFinishTime]; }];
    custom.subtitle = @"Type the minutes another app shows, such as Google Maps or Waze";
    [items addObject:custom];
    // Finish in sets the route speed; a leg with a speed of its own keeps it.
    NSUInteger own = [self legsWithOwnSpeed:route];
    if (own && own == route.legs.count && !route.fromTrack) {
        for (UIAction *item in @[custom, match ?: custom]) {
            item.attributes = UIMenuElementAttributesDisabled;
            item.subtitle = @"Every leg has its own speed. Set a leg to Route speed to use this.";
        }
    } else if (own) {
        custom.subtitle = @"Changes the route speed. Legs with their own speed keep it.";
    }
    return [UIMenu menuWithTitle:@"Arrive on time" children:items];
}

- (NSUInteger)legsWithOwnSpeed:(LSRoute *)route {
    if (route.fromTrack) return 0;
    NSUInteger count = 0;
    for (LSRouteLeg *leg in route.legs) if (leg.hasOwnSpeed) count++;
    return count;
}

- (void)enterFinishTime {
    NSString *help = @"Enter the trip time in minutes, up to 30 days (43,200 minutes). Waits at stops are included.";
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Finish in" message:help preferredStyle:UIAlertControllerStyleAlert];
    LSPlaybackOptions *options = [self draftOptions];
    double current = self.fetchedRoute ? [LSRouteSimulator estimatedDurationForRoute:self.fetchedRoute options:options] / 60.0 : 15;
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.keyboardType = UIKeyboardTypeDecimalPad;
        field.text = isfinite(current) ? LSFormatDecimal(MAX(1, round(current)), 0) : @"";
        field.placeholder = @"minutes";
        field.accessibilityLabel = @"Trip time in minutes";
    }];
    __weak UIAlertController *weakAlert = alert;
    __weak typeof(self) weakSelf = self;
    UIAlertAction *save = [UIAlertAction actionWithTitle:@"Set speed" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSNumber *number = LSParseDecimal(weakAlert.textFields.firstObject.text, NSLocale.currentLocale);
        if (number && number.doubleValue > 0 && number.doubleValue <= kLSLongestTripMinutes) [weakSelf finishIn:number.doubleValue * 60];
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:save];
    alert.preferredAction = save;
    [self validateAlert:alert action:save valid:^BOOL(NSNumber *number) { return number.doubleValue > 0 && number.doubleValue <= kLSLongestTripMinutes; }
                   help:help error:@"Enter a trip time longer than 0 minutes and no more than 30 days (43,200 minutes)."];
    [self presentViewController:alert animated:LSMapAnimationsEnabled() completion:nil];
}

- (void)finishIn:(NSTimeInterval)seconds {
    LSRoute *route = self.fetchedRoute;
    if (!route || !isfinite(seconds) || seconds <= 0) return;
    LSPlaybackOptions *options = [self draftOptions];
    if (options.recordedPace) {
        // Recorded timing (pauses included) scales with the multiplier.
        options.paceMultiplier = 1;
        double base = [LSRouteSimulator estimatedDurationForRoute:route options:options];
        double multiplier = base / seconds;
        if (!isfinite(multiplier) || multiplier < 0.1 || multiplier > 20) {
            [self showMessage:@"That time is out of range for the recorded pace (0.1× to 20×)." symbol:@"exclamationmark.triangle.fill"];
            LSHapticWarning();
            return;
        }
        [self willEditRoute:kLSSpeedEdit scope:LSRouteEditSpeed];
        self.draftPaceMultiplier = multiplier;
        NSString *message = [NSString stringWithFormat:@"Recorded pace ×%@ to finish in %@.", LSFormatDecimal(multiplier, 2), LSDuration(seconds)];
        [self setRouteFeedback:message tone:LSRouteToneSuccess];
        [self optionsChanged:message];
        LSAnnounce(message);
        return;
    }
    NSUInteger own = [self legsWithOwnSpeed:route];
    if (own && own == route.legs.count) {
        [self showMessage:@"Every leg has its own speed. Set a leg to Route speed so Finish in can change it." symbol:@"exclamationmark.triangle.fill"];
        LSHapticWarning();
        return;
    }
    double kmh = [LSRouteSimulator speedKmhForRoute:route options:options finishingIn:seconds];
    if (!isfinite(kmh)) {
        NSString *range = LSSpeedRangeText();
        [self showMessage:own ? [NSString stringWithFormat:@"No route speed from %@ finishes in that time, with the legs that keep their own speed. Change those legs, the waits or the time.", range]
                              : [NSString stringWithFormat:@"No speed from %@ finishes in that time. Shorten the waits or pick another time.", range]
                   symbol:@"exclamationmark.triangle.fill"];
        LSHapticWarning();
        return;
    }
    [self willEditRoute:kLSSpeedEdit scope:LSRouteEditSpeed];
    self.draftSpeedKmh = kmh; // Shown rounded; rounded for real, ten hours came out twenty minutes off.
    self.draftRecordedPace = NO;
    LSHapticSelection();
    NSString *message = [NSString stringWithFormat:own ? @"Route speed set to %@ %@ to finish in %@. Legs with their own speed keep it."
                                                       : @"Speed set to %@ %@ to finish in %@.", LSSpeedFieldText(self.draftSpeedKmh), LSSpeedUnit(), LSDuration(seconds)];
    [self setRouteFeedback:message tone:LSRouteToneSuccess];
    [self optionsChanged:message];
    LSAnnounce(message);
}

#pragma mark - Share and export

// A map link carries one mode for the whole trip, so it takes the first leg's.
- (NSString *)linkMode {
    return [self linkModeForLeg:0];
}

- (NSString *)linkModeForLeg:(NSUInteger)leg {
    BOOL known = leg < [self legDepartures].count;
    double kmh = known ? [self speedForLeg:leg] : self.draftSpeedKmh;
    if (LSTransportModeForKmh(kmh) == LSTransportModeCycling) return @"cycling";
    MKDirectionsTransportType type = known ? [self pathTypeForLeg:leg] : (self.fetchedRoute ? self.fetchedRoute.transportType : [self routePathType]);
    // No map app draws a direct path; the speed says how to get there instead.
    if (type == LSTransportTypeDirect) return LSMotionKindForKmh(kmh) == LSMotionKindDriving ? @"driving" : @"walking";
    return type == MKDirectionsTransportTypeWalking ? @"walking" : @"driving";
}

// "Walks the whole way, like the first leg" when the legs are travelled differently, else nil.
- (nullable NSString *)linkModeNote {
    NSString *first = [self linkMode];
    BOOL mixed = NO;
    for (NSUInteger leg = 1; leg < [self legDepartures].count; leg++) mixed = mixed || ![[self linkModeForLeg:leg] isEqualToString:first];
    if (!mixed) return nil;
    NSString *verb = [first isEqualToString:@"walking"] ? @"Walks" : ([first isEqualToString:@"cycling"] ? @"Cycles" : @"Drives");
    return [NSString stringWithFormat:@"%@ the whole way, like the first leg", verb];
}

- (NSArray<LSMapLinkPlace *> *)linkPlaces {
    NSArray<LSRouteWaypoint *> *waypoints = self.fetchedRoute.waypoints.count >= 2 ? self.fetchedRoute.waypoints : [self draftWaypoints];
    NSMutableArray *places = [NSMutableArray array];
    for (LSRouteWaypoint *waypoint in waypoints) {
        BOOL nameless = LSIsPlaceholderName(waypoint.name) || [@[@"Track start", @"Track end", @"Start", @"End"] containsObject:waypoint.name];
        NSString *name = nameless ? nil : waypoint.name;
        [places addObject:[LSMapLinkPlace placeWithLatitude:waypoint.coordinate.latitude longitude:waypoint.coordinate.longitude name:name]];
    }
    return places;
}

- (UIMenu *)shareMenu {
    __weak typeof(self) weakSelf = self;
    NSArray<LSMapLinkPlace *> *places = [self linkPlaces];
    // @available needs a compiler-rt helper the Linux toolchain doesn't ship.
    BOOL modernApple = [NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:(NSOperatingSystemVersion){18, 4, 0}];
    BOOL legacyApple = !modernApple && places.count <= 2;
    NSMutableArray *links = [NSMutableArray array];
    NSString *modeNote = [self linkModeNote];
    NSArray *apps = @[@(LSMapAppApple), @(LSMapAppGoogle), @(LSMapAppWaze)];
    NSArray *titles = @[@"Apple Maps link", @"Google Maps link", @"Waze link"];
    NSArray *symbols = @[@"map", @"globe", @"car"];
    for (NSUInteger index = 0; index < apps.count; index++) {
        LSMapApp app = (LSMapApp)[apps[index] integerValue];
        NSUInteger limit = [LSMapLinks maximumPlacesForApp:app legacyApple:legacyApple];
        UIAction *action = [UIAction actionWithTitle:titles[index] image:[UIImage systemImageNamed:symbols[index]] identifier:nil handler:^(__unused UIAction *item) {
            typeof(self) self = weakSelf;
            NSURL *url = [LSMapLinks URLForApp:app places:[self linkPlaces] mode:[self linkMode] legacyApple:legacyApple];
            if (url) [self presentShareItems:@[url] from:self.shareButton];
        }];
        if (app == LSMapAppWaze) {
            action.subtitle = @"Destination only; Waze starts where you are";
        } else {
            // Apple and Google links have one mode; Waze always drives.
            NSMutableArray<NSString *> *notes = [NSMutableArray array];
            if (places.count > limit) [notes addObject:[NSString stringWithFormat:@"Keeps the first %lu stops", (unsigned long)(limit - 2)]];
            if (modeNote) [notes addObject:modeNote];
            if (notes.count) action.subtitle = [notes componentsJoinedByString:@". "];
        }
        [links addObject:action];
    }
    UIMenu *linkMenu = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:links];
    NSMutableArray *files = [NSMutableArray array];
    for (NSString *format in @[@"GPX", @"TCX", @"FIT"]) {
        UIAction *action = [UIAction actionWithTitle:[NSString stringWithFormat:@"Export %@ file", format] image:[UIImage systemImageNamed:@"doc.badge.arrow.up"] identifier:nil handler:^(__unused UIAction *item) {
            [weakSelf exportRouteAs:format];
        }];
        [files addObject:action];
    }
    ((UIAction *)files[0]).subtitle = @"Works with most map and fitness apps";
    ((UIAction *)files[2]).subtitle = @"Garmin and Strava activity, timed at the chosen speed";
    UIMenu *fileMenu = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:files];
    if (!self.fetchedRoute) for (UIAction *action in files) action.attributes = UIMenuElementAttributesDisabled;
    return [UIMenu menuWithTitle:@"Share route" children:@[linkMenu, fileMenu]];
}

// Sampling a long trip and writing the file runs off the main thread.
- (void)exportRouteAs:(NSString *)format {
    [self finishDrawing];
    LSRoute *route = self.fetchedRoute;
    if (!route) return;
    LSPlaybackOptions *options = [self draftOptions];
    double altitude = PersistenceManager.shared.altitude;
    NSUInteger revision = ++self.routeExportRevision;
    [self.routeSpinner startAnimating];
    [self setRouteFeedback:[NSString stringWithFormat:@"Preparing the %@ file…", format] tone:LSRouteToneBusy];
    [self updateRouteStatus];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSURL *file = LSExportRoute(route, options, format, altitude);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self || self.closed || revision != self.routeExportRevision) return;
            [self.routeSpinner stopAnimating];
            if (!file) {
                [self setRouteFeedback:@"The route could not be exported." tone:LSRouteToneError];
                [self showMessage:@"The route could not be exported." symbol:@"exclamationmark.triangle.fill"];
                LSHapticWarning();
                [self updateRouteStatus];
                return;
            }
            [self setRouteFeedback:[NSString stringWithFormat:@"%@ file ready to share.", format] tone:LSRouteToneSuccess];
            [self updateRouteStatus];
            [self presentShareItems:@[file] from:self.shareButton];
        });
    });
}

#pragma mark - Import

- (UIMenu *)importMenu {
    __weak typeof(self) weakSelf = self;
    UIAction *paste = [UIAction actionWithTitle:@"Paste map link" image:[UIImage systemImageNamed:@"doc.on.clipboard"] identifier:nil handler:^(__unused UIAction *action) {
        typeof(self) self = weakSelf;
        NSString *text = UIPasteboard.generalPasteboard.hasStrings ? UIPasteboard.generalPasteboard.string : nil;
        if (text.length && [LSMapLinks firstMapLinkInText:text]) [self importMapLinkText:text];
        else [self enterMapLink];
    }];
    paste.subtitle = @"Apple Maps, Google Maps or Waze, including short links";
    UIAction *type = [UIAction actionWithTitle:@"Type or paste a link…" image:[UIImage systemImageNamed:@"link"] identifier:nil handler:^(__unused UIAction *action) {
        [weakSelf enterMapLink];
    }];
    UIAction *file = [UIAction actionWithTitle:@"Open GPX, TCX or FIT file…" image:[UIImage systemImageNamed:@"folder"] identifier:nil handler:^(__unused UIAction *action) {
        [weakSelf openTrackFile];
    }];
    file.subtitle = @"Replay a recorded trip, at its own pace if it has times";
    return [UIMenu menuWithTitle:@"Import a route" children:@[paste, type, file]];
}

- (void)enterMapLink {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Map link" message:@"Paste a link shared from Apple Maps, Google Maps or Waze." preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.keyboardType = UIKeyboardTypeURL;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.placeholder = @"https://maps.app.goo.gl/…";
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak UIAlertController *weakAlert = alert;
    __weak typeof(self) weakSelf = self;
    UIAlertAction *open = [UIAlertAction actionWithTitle:@"Import" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSelf importMapLinkText:weakAlert.textFields.firstObject.text ?: @""];
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:open];
    alert.preferredAction = open;
    [self presentViewController:alert animated:LSMapAnimationsEnabled() completion:nil];
}

- (void)setImportStatus:(NSString *)text error:(BOOL)error busy:(BOOL)busy {
    self.routeImportActive = busy;
    if (busy) [self.routeSpinner startAnimating]; else [self.routeSpinner stopAnimating];
    [self setRouteFeedback:text tone:error ? LSRouteToneError : (busy ? LSRouteToneBusy : LSRouteToneInfo)];
    [self updateRouteStatus];
    if (self.tab != LSPickerTabRoute || error) [self showMessage:text symbol:error ? @"exclamationmark.triangle.fill" : @"link"];
    if (!busy) LSAnnounce(text);
}

// Whether a returning import result still applies. One that something newer replaced (a map
// tap, a tab switch, another import) clears its busy status instead of leaving it behind.
- (BOOL)routeImportCurrent:(NSUInteger)token revision:(NSUInteger)revision {
    if (self.closed) return NO;
    if (revision != self.selectionRevision) { [self abandonRouteImport:token]; return NO; }
    return self.routeImportActive && token == self.routeImportToken;
}

- (void)abandonRouteImport:(NSUInteger)token {
    if (self.closed || !self.routeImportActive || token != self.routeImportToken) return;
    self.routeImportActive = NO;
    [self.routeSpinner stopAnimating];
    [self setRouteFeedback:@"Import canceled. Try it again when you’re ready." tone:LSRouteToneInfo];
    [self updateRouteStatus];
}

- (void)importMapLinkText:(NSString *)text {
    NSURL *url = [LSMapLinks firstMapLinkInText:text];
    if (!url) {
        [self setImportStatus:@"No Apple Maps, Google Maps or Waze link found." error:YES busy:NO];
        LSHapticWarning();
        return;
    }
    NSUInteger revision = ++self.selectionRevision;
    NSUInteger token = ++self.routeImportToken;
    if (![LSMapLinks needsResolving:url]) { [self importMapLink:[LSMapLinks parseURL:url] revision:revision]; return; }
    [self setImportStatus:@"Opening the link…" error:NO busy:YES];
    __weak typeof(self) weakSelf = self;
    [LSMapLinks resolveURL:url completion:^(NSURL *resolved, NSString *html) {
        typeof(self) self = weakSelf;
        if (![self routeImportCurrent:token revision:revision]) return;
        LSMapLink *link = resolved ? [LSMapLinks parseURL:resolved] : nil;
        if (!link && html) {
            // Apple place links with only a place id name their coordinate in the page.
            LSMapLinkPlace *place = [LSMapLinks placeFromHTML:html];
            if (place) {
                self.routeImportActive = NO;
                [self.routeSpinner stopAnimating];
                [self useLinkPlace:[LSRouteWaypoint waypointWithName:place.name coordinate:CLLocationCoordinate2DMake(place.latitude, place.longitude)]];
                return;
            }
        }
        if (!link) {
            [self setImportStatus:resolved ? @"That link doesn't name a place LSpoof can read." : @"The link could not be opened. Check your connection and try again." error:YES busy:NO];
            LSHapticWarning();
            return;
        }
        [self importMapLink:link revision:revision];
    }];
}

- (void)importMapLink:(LSMapLink *)link revision:(NSUInteger)revision {
    if (!link.places.count) {
        [self setImportStatus:@"That link doesn't name a place LSpoof can read." error:YES busy:NO];
        LSHapticWarning();
        return;
    }
    [self setImportStatus:@"Finding the places in the link…" error:NO busy:YES];
    NSUInteger token = self.routeImportToken;
    __weak typeof(self) weakSelf = self;
    [self locateLinkPlaces:link.places index:0 found:[NSMutableArray array] revision:revision completion:^(NSArray<LSRouteWaypoint *> *waypoints, NSString *failure) {
        typeof(self) self = weakSelf;
        if (![self routeImportCurrent:token revision:revision]) return;
        if (failure || !waypoints.count) { [self setImportStatus:failure ?: @"The places in the link could not be found." error:YES busy:NO]; LSHapticWarning(); return; }
        self.routeImportActive = NO;
        [self.routeSpinner stopAnimating];
        if (!link.isDirections) [self useLinkPlace:waypoints.firstObject];
        else [self useLinkWaypoints:waypoints link:link];
    }];
}

// A link to one place: an endpoint on the Route tab, otherwise a location to preview.
- (void)useLinkPlace:(LSRouteWaypoint *)place {
    if (!place) return;
    if (self.tab == LSPickerTabRoute) {
        [self assignEndpoint:self.endpoint coordinate:place.coordinate name:place.name];
        [self aimAtMissingEndpoint];
        [self setImportStatus:[NSString stringWithFormat:@"Imported “%@”.", place.name] error:NO busy:NO];
    } else {
        self.tab = LSPickerTabLocation;
        [self updateWorkspace];
        [self setSelection:place.coordinate name:place.name];
        [self focusMapOnCoordinate:place.coordinate meters:2000 animated:LSMapAnimationsEnabled()];
        [self showMessage:[NSString stringWithFormat:@"Imported “%@”. Apply it when you’re ready.", place.name] symbol:@"link"];
    }
    LSHapticSuccess();
}

// Looks up text places one at a time, near where the link's map was looking.
- (void)locateLinkPlaces:(NSArray<LSMapLinkPlace *> *)places index:(NSUInteger)index found:(NSMutableArray<LSRouteWaypoint *> *)found
                revision:(NSUInteger)revision completion:(void (^)(NSArray<LSRouteWaypoint *> *, NSString *))completion {
    if (index >= places.count) { completion(found, nil); return; }
    LSMapLinkPlace *place = places[index];
    if (place.hasCoordinate) {
        [found addObject:[LSRouteWaypoint waypointWithName:place.name coordinate:CLLocationCoordinate2DMake(place.latitude, place.longitude)]];
        [self locateLinkPlaces:places index:index + 1 found:found revision:revision completion:completion];
        return;
    }
    MKLocalSearchRequest *request = [[MKLocalSearchRequest alloc] init];
    request.naturalLanguageQuery = place.query;
    if (place.hasHint) request.region = LSRegionAround(CLLocationCoordinate2DMake(place.hintLatitude, place.hintLongitude), 30000);
    else if (found.count) request.region = LSRegionAround(found.lastObject.coordinate, 200000);
    else request.region = self.mapView.region;
    self.linkSearch = [[MKLocalSearch alloc] initWithRequest:request];
    __weak typeof(self) weakSelf = self;
    [self.linkSearch startWithCompletionHandler:^(MKLocalSearchResponse *response, NSError *error) {
        typeof(self) self = weakSelf;
        if (!self || self.closed) return;
        // Superseded: report back so the import can clear its busy status.
        if (revision != self.selectionRevision) { completion(nil, nil); return; }
        self.linkSearch = nil;
        MKMapItem *item = response.mapItems.firstObject;
        CLLocationCoordinate2D coordinate = item.placemark.coordinate;
        if (!item || !CLLocationCoordinate2DIsValid(coordinate)) {
            if (place.hasHint) {
                // The map view the link was made from is the best remaining guess.
                coordinate = CLLocationCoordinate2DMake(place.hintLatitude, place.hintLongitude);
            } else {
                completion(nil, error && error.code != MKErrorPlacemarkNotFound
                    ? @"Place lookup is unavailable right now. Check your connection and try again."
                    : [NSString stringWithFormat:@"Couldn't find “%@” from the link.", place.query]);
                return;
            }
        }
        [found addObject:[LSRouteWaypoint waypointWithName:item.name ?: place.name coordinate:coordinate]];
        [self locateLinkPlaces:places index:index + 1 found:found revision:revision completion:completion];
    }];
}

- (void)useLinkWaypoints:(NSArray<LSRouteWaypoint *> *)waypoints link:(LSMapLink *)link {
    NSMutableArray<LSRouteWaypoint *> *points = [waypoints mutableCopy];
    BOOL needsFrom = NO;
    if (link.startsAtCurrentLocation) {
        // "From your location": the applied location if there is one, else the real one.
        CLLocation *applied = LSSessionController.shared.snapshot.location;
        if (applied) [points insertObject:[LSRouteWaypoint waypointWithName:@"Applied location" coordinate:applied.coordinate] atIndex:0];
        else if (self.realPin) [points insertObject:[LSRouteWaypoint waypointWithName:@"My real location" coordinate:self.realPin.coordinate] atIndex:0];
        else needsFrom = YES;
    }
    NSUInteger dropped = 0;
    while (points.count > kLSMaximumStops + (needsFrom ? 1 : 2)) { [points removeObjectAtIndex:points.count - 2]; dropped++; }
    self.tab = LSPickerTabRoute;
    [self updateWorkspace];
    [self willEditRoute:@"imported a route from a link" scope:LSRouteEditSpeed];
    [self clearRouteDraft];
    NSString *mode = link.mode;
    BOOL drives = [mode isEqualToString:@"driving"] || [mode isEqualToString:@"transit"];
    [self setRoutePathType:drives ? MKDirectionsTransportTypeAutomobile : MKDirectionsTransportTypeWalking];
    if (drives) self.draftSpeedKmh = LSPresetSpeedKmh(LSTransportModeDriving);
    else if ([mode isEqualToString:@"cycling"]) self.draftSpeedKmh = LSPresetSpeedKmh(LSTransportModeCycling);
    else if ([mode isEqualToString:@"walking"]) self.draftSpeedKmh = LSPresetSpeedKmh(LSTransportModeWalking);
    NSUInteger first = needsFrom ? 0 : 1;
    if (!needsFrom) [self assignEndpoint:LSEndpointFrom coordinate:points.firstObject.coordinate name:points.firstObject.name build:NO];
    for (NSUInteger index = first; index + 1 < points.count; index++) {
        LSStopAnnotation *stop = [[LSStopAnnotation alloc] init];
        stop.coordinate = points[index].coordinate;
        stop.subtitle = points[index].name;
        [self.routeStops addObject:stop];
        [self.mapView addAnnotation:stop];
    }
    [self renumberStops];
    [self rebuildStopRows];
    [self assignEndpoint:LSEndpointTo coordinate:points.lastObject.coordinate name:points.lastObject.name build:!needsFrom];
    if (needsFrom) {
        self.endpoint = LSEndpointFrom;
        self.endpointSegment.selectedSegmentIndex = LSEndpointFrom;
        [self endpointChanged];
        [self setImportStatus:@"The link starts at your location. Choose From, or tap the map to set it." error:NO busy:NO];
        [self focusMapOnCoordinate:points.lastObject.coordinate meters:4000 animated:LSMapAnimationsEnabled()];
    } else if (dropped) {
        [self showMessage:dropped == 1 ? @"Imported. 1 extra stop was left out (10 is the most)." : [NSString stringWithFormat:@"Imported. %lu extra stops were left out (10 is the most).", (unsigned long)dropped] symbol:@"link"];
    } else {
        [self showMessage:@"Route imported from the link." symbol:@"link"];
    }
    LSHapticSuccess();
}

- (void)openTrackFile {
    NSMutableArray<UTType *> *types = [NSMutableArray array];
    for (NSString *extension in @[@"gpx", @"tcx", @"fit"]) {
        UTType *type = [UTType typeWithFilenameExtension:extension];
        if (type) [types addObject:type];
    }
    [types addObjectsFromArray:@[UTTypeXML, UTTypeData]];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:LSMapAnimationsEnabled() completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    if (urls.firstObject) [self importTrackAtURL:urls.firstObject];
}

// Files can be up to 64 MB, so reading and parsing run off the main thread.
- (void)importTrackAtURL:(NSURL *)url {
    NSUInteger revision = ++self.selectionRevision;
    NSUInteger token = ++self.routeImportToken;
    [self setImportStatus:@"Reading the file…" error:NO busy:YES];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LSTrack *track = nil;
        NSString *error = nil;
        LSRoute *route = LSRouteFromTrackFile(url, &track, &error);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (![self routeImportCurrent:token revision:revision]) return;
            if (!route || !track) {
                [self setImportStatus:error ?: @"The file could not be read." error:YES busy:NO];
                LSHapticWarning();
                return;
            }
            self.routeImportActive = NO;
            [self useImportedRoute:route track:track];
        });
    });
}

- (void)useImportedRoute:(LSRoute *)route track:(LSTrack *)track {
    MKDirectionsTransportType transport = route.transportType;
    self.tab = LSPickerTabRoute;
    [self updateWorkspace];
    [self willEditRoute:@"imported a route from a file" scope:LSRouteEditSpeed];
    [self clearRouteDraft];
    self.startPin = [[LSStartAnnotation alloc] init];
    self.startPin.coordinate = route.coordinates[0];
    self.startPin.title = @"From";
    self.startPin.subtitle = @"Track start";
    self.endPin = [[LSDestinationAnnotation alloc] init];
    self.endPin.coordinate = route.coordinates[route.pointCount - 1];
    self.endPin.title = @"To";
    self.endPin.subtitle = @"Track end";
    [self.mapView addAnnotations:@[self.startPin, self.endPin]];
    [self setRoutePathType:transport];
    [self showDraftRoute:route];
    self.draftRecordedPace = route.hasTiming;
    self.draftPaceMultiplier = 1;
    if (!route.hasTiming) {
        LSTransportMode mode = [track.activity isEqualToString:@"driving"] ? LSTransportModeDriving
            : ([track.activity isEqualToString:@"cycling"] ? LSTransportModeCycling : ([track.activity isEqualToString:@"running"] ? LSTransportModeRunning : LSTransportModeCustom));
        if (mode != LSTransportModeCustom) self.draftSpeedKmh = LSPresetSpeedKmh(mode);
    }
    [self setImportStatus:route.hasTiming
        ? [NSString stringWithFormat:@"Imported “%@” (%@). It plays at its recorded pace; pick a speed to change that.", route.name, track.format]
        : [NSString stringWithFormat:@"Imported “%@” (%@). The file has no times, so it plays at the speed you pick.", route.name, track.format]
                   error:NO busy:NO];
    self.routeFeedbackTone = LSRouteToneSuccess;
    [self routeWasBuilt];
    [self updateRouteUI];
    LSHapticSuccess();
}

#pragma mark - Panel state

// Places set by a tap or a drag get the name of their street, here and in the built route. YES when
// one did just now; what is not known yet is asked for.
- (BOOL)takePlaceNames {
    if (self.fetchedRoute.fromTrack) return NO;
    NSMutableArray<MKPointAnnotation *> *places = [NSMutableArray array];
    if (self.startPin) [places addObject:self.startPin];
    [places addObjectsFromArray:self.routeStops];
    if (self.endPin) [places addObject:self.endPin];
    BOOL named = NO;
    __weak typeof(self) weakSelf = self;
    for (MKPointAnnotation *place in places) {
        if (!LSIsPlaceholderName(place.subtitle)) continue;
        NSString *name = LSKnownRoutePlaceName(place.coordinate);
        if (!name.length) {
            [LSPlaceNames.shared lookUp:place.coordinate completion:^(BOOL found) {
                typeof(self) self = weakSelf;
                if (!self || self.closed || !found || ![self takePlaceNames]) return;
                [self rebuildStopRows];
                [self updateRouteUI];
                [self refreshSession];
            }];
            continue;
        }
        place.subtitle = name;
        named = YES;
        MKAnnotationView *view = [self.mapView viewForAnnotation:place];
        if ([view isKindOfClass:MKMarkerAnnotationView.class]) [self styleRouteAnnotationView:(MKMarkerAnnotationView *)view];
    }
    if (named) [self applyPlaceNamesToDraft:places];
    return named;
}

// Like a wait, a name needs no directions, and the route that plays takes it as it goes.
- (void)applyPlaceNamesToDraft:(NSArray<MKPointAnnotation *> *)places {
    LSRoute *route = self.fetchedRoute;
    if (!route || route.waypoints.count != places.count) return;
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSUInteger index = 0; index < places.count; index++) {
        CLLocationCoordinate2D here = places[index].coordinate, there = route.waypoints[index].coordinate;
        if (fabs(here.latitude - there.latitude) > 1e-6 || fabs(here.longitude - there.longitude) > 1e-6) return;
        [names addObject:places[index].subtitle ?: @""];
    }
    LSRoute *updated = [route routeWithPlaceNames:names];
    if (!updated) return;
    if (route == LSSessionController.shared.retainedRoute && ![LSSessionController.shared updatePlayingRoute:updated]) return;
    if (self.savedRouteSource == route) self.savedRouteSource = updated;
    self.fetchedRoute = updated;
}

- (void)updateRouteUI {
    if ([self takePlaceNames]) [self rebuildStopRows];
    for (UIButton *button in @[self.fromButton, self.toButton]) {
        MKPointAnnotation *pin = button == self.fromButton ? self.startPin : self.endPin;
        NSString *name = button == self.fromButton ? @"From" : @"To";
        NSString *place = pin ? LSPlaceText(pin) : (button == self.fromButton ? @"Choose a starting point" : @"Choose a destination");
        LSSetEndpointText(button, place, pin == nil);
        // Only a garage has a way out as well as a way in.
        BOOL counts = button == self.toButton || [self visitOfPlace:pin].kind == LSVisitGarage;
        NSString *kind = pin && counts && !self.fetchedRoute.fromTrack ? [self visitCaptionOfPlace:pin] : nil;
        LSSetEndpointCaption(button, kind ? [NSString stringWithFormat:@"%@ · %@", name, kind] : name);
        button.accessibilityLabel = pin ? [NSString stringWithFormat:@"%@: %@%@%@", name, place, kind ? @", " : @"", kind ?: @""] : [NSString stringWithFormat:@"%@: not set", name];
        button.accessibilityHint = @"Choose a place or enter coordinates for this endpoint.";
    }
    LSRoute *route = self.fetchedRoute;
    BOOL fromTrack = route.fromTrack;
    self.swapButton.enabled = self.startPin && self.endPin && !fromTrack;
    __weak typeof(self) weakSelf = self;
    UIAccessibilityCustomAction *reverse = [[UIAccessibilityCustomAction alloc] initWithName:@"Reverse the route" actionHandler:^BOOL(__unused UIAccessibilityCustomAction *action) {
        [weakSelf swapEndpoints];
        return YES;
    }];
    self.fromButton.accessibilityCustomActions = self.swapButton.enabled ? @[reverse] : nil;
    self.toButton.accessibilityCustomActions = self.swapButton.enabled ? @[reverse] : nil;
    [self queueEndpointHighlight];
    [self updateVisitButtons];

    self.profileSegment.enabled = !fromTrack;
    [self updateDrawButton];
    self.recordedChip.superview.hidden = !route.hasTiming;
    if (!route.hasTiming) self.draftRecordedPace = NO;
    [self updateSpeedView];
    BOOL scaled = self.draftRecordedPace && fabs(self.draftPaceMultiplier - 1) > 0.01;
    LSSetChipSubtitle(self.recordedChip, scaled ? [NSString stringWithFormat:@"×%@", LSFormatDecimal(self.draftPaceMultiplier, 2)] : @"As timed");
    LSSetChipSelected(self.recordedChip, self.draftRecordedPace);
    self.recordedChip.accessibilityLabel = @"Recorded pace";
    self.recordedChip.accessibilityValue = scaled ? [NSString stringWithFormat:@"%@ times the recorded speed", LSFormatDecimal(self.draftPaceMultiplier, 2)] : @"As recorded";

    // Leg rows appear once From, a stop and To are set, and follow the route speed.
    NSUInteger legRows = [self showsLegRows] ? [self legDepartures].count : 0;
    if (self.routeLegButtons.count != legRows) [self rebuildStopRows];
    else [self refreshLegRows];

    PersistenceManager *store = PersistenceManager.shared;
    NSArray *profiles = @[@"Gentle", @"Normal", @"Sporty"];
    NSString *motion = store.smoothMotion ? [NSString stringWithFormat:@"Smooth · %@", profiles[MAX(0, MIN(2, store.accelerationProfile))]] : @"Steady speed";
    if (store.speedVariation > 0) {
        motion = store.smoothMotion ? [NSString stringWithFormat:@"%@ · varies %ld", motion, (long)store.speedVariation]
                                    : [NSString stringWithFormat:@"Varied speed · %ld", (long)store.speedVariation];
    }
    LSSetChipTitle(self.motionButton, motion);
    NSUInteger stops = route ? route.plannedStopCount : self.routeStops.count;
    self.waitButton.hidden = stops == 0 || self.draftRecordedPace;
    LSSetChipTitle(self.waitButton, store.stopDwell > 0 ? [NSString stringWithFormat:@"Wait %@ at stops", LSWaitText(store.stopDwell)] : @"No wait at stops");
    [self updateRoadsRow];
    [self updateTripSummary];
    [self updateRouteStatus];
    [self syncRouteCasing];
    [self updatePlayback];
    [self updateFooter];
}

// What a leg of the built route follows; one that was drawn is no straight line.
- (NSString *)pathNameOfRoute:(LSRoute *)route leg:(NSUInteger)leg {
    MKDirectionsTransportType type = leg < route.legs.count ? route.legs[leg].transportType : route.transportType;
    return type == LSTransportTypeDirect && [self drawnPointsForLeg:leg] ? kLSDrawnLine : LSPathName(type);
}

// The status card: one of empty, busy, error or ready, plus the tools that fit the state.
// Whether this route goes at the speeds and with the waits the planner shows. One scheduled before they were
// changed stays a route of its own, and the next change here does not reach it.
- (BOOL)draftPlaysLike:(LSRoute *)route {
    NSMutableDictionary *(^plain)(LSPlaybackOptions *) = ^(LSPlaybackOptions *options) {
        LSPlaybackOptions *copy = [options copy];
        copy.variationSeed = 0; // Another pattern of the same variation.
        return [copy.dictionaryRepresentation mutableCopy];
    };
    if (![plain([self draftOptions]) isEqualToDictionary:plain(LSRouteSimulator.shared.options)]) return NO;
    BOOL (^same)(double, double) = ^(double a, double b) { return (BOOL)(isfinite(a) ? isfinite(b) && fabs(a - b) < 0.01 : !isfinite(b)); };
    NSArray<NSNumber *> *speeds = [self draftLegSpeeds];
    if (speeds.count != route.legs.count || route.waypoints.count != self.routeStops.count + 2) return NO;
    for (NSUInteger leg = 0; leg < speeds.count; leg++) if (!same(speeds[leg].doubleValue, route.legs[leg].speedKmh)) return NO;
    for (NSUInteger stop = 0; stop < self.routeStops.count; stop++) if (!same(LSLegChoiceOf(self.routeStops[stop]).wait, route.waypoints[stop + 1].wait)) return NO;
    return YES;
}

// The session went off, arrived or was started by the schedule: what the card said belongs to before.
- (void)routeFollowsMode:(LSSessionMode)mode from:(LSSessionMode)previous {
    LSSessionController *session = LSSessionController.shared;
    LSRoute *retained = session.retainedRoute, *draft = self.fetchedRoute;
    if (mode == LSSessionModeMoving && previous != LSSessionModePaused && retained && draft && draft != retained && !self.directions && [retained hasSamePathAs:draft] && [self draftPlaysLike:retained]) {
        if (self.savedRouteSource == draft) self.savedRouteSource = retained;
        self.fetchedRoute = retained;
        self.routeDraftChanged = NO;
    }
    if (mode == LSSessionModeMoving || mode == LSSessionModePaused) return;
    if (self.routeFeedbackTone != LSRouteToneError && self.routeFeedbackTone != LSRouteToneBusy && !self.directions) {
        BOOL own = self.fetchedRoute && self.fetchedRoute == retained && !self.routeDraftChanged;
        BOOL played = previous == LSSessionModeMoving || previous == LSSessionModePaused;
        if (own && session.resumeOffer) [self setRouteFeedback:kLSStoppedHint tone:LSRouteToneInfo];
        else if (own && played && mode == LSSessionModeStatic) [self setRouteFeedback:@"Route retained. Replay it when you’re ready." tone:LSRouteToneInfo];
        else if (mode == LSSessionModeOff) [self setRouteFeedback:nil tone:LSRouteToneInfo];
    }
    [self updateRouteStatus];
}

- (void)updateRouteStatus {
    LSRoute *route = self.fetchedRoute;
    BOOL busy = self.directions != nil;
    BOOL both = self.startPin && self.endPin;
    BOOL error = self.routeFeedbackTone == LSRouteToneError;
    if (self.routeFeedbackIsHint) self.routeFeedback.text = [self routeHint];
    [self applyFeedbackTone];

    // Build route doubles as the lookup's progress and as the retry after an error.
    UIButtonConfiguration *build = self.buildRouteButton.configuration;
    build.showsActivityIndicator = busy;
    build.title = busy ? @"Building route…" : (error ? @"Try again" : @"Build route");
    build.image = busy ? nil : [UIImage systemImageNamed:error ? @"arrow.clockwise" : @"point.topleft.down.to.point.bottomright.curvepath"];
    self.buildRouteButton.configuration = build;
    self.buildRouteButton.accessibilityLabel = build.title;
    self.buildRouteButton.hidden = !both || route != nil;
    self.buildRouteButton.enabled = both && !busy;
    BOOL driving = [self failedPathType] == MKDirectionsTransportTypeAutomobile;
    UIButtonConfiguration *other = self.routeRecoveryButton.configuration;
    other.title = driving ? @"Follow streets on foot" : @"Follow roads";
    other.image = [UIImage systemImageNamed:driving ? @"figure.walk" : @"car.fill"];
    self.routeRecoveryButton.configuration = other;
    self.routeRecoveryButton.accessibilityLabel = other.title;
    self.routeRecoveryButton.hidden = !(error && self.routeSuggestsOtherPath && both && !busy && !route && !route.fromTrack);

    self.routeStatsWrap.hidden = route == nil;
    self.routeSummary.hidden = route == nil;
    if (route) {
        LSPlaybackOptions *options = [self draftOptions];
        NSTimeInterval duration = [LSRouteSimulator estimatedDurationForRoute:route options:options];
        LSRouteStatView *distance = self.routeStats[0], *time = self.routeStats[1], *stops = self.routeStats[2];
        [distance setValue:LSDistance(route.distance) caption:@"distance" spoken:LSSpokenDistance(route.distance)];
        [time setValue:LSTimeLeftText(duration, NO) caption:@"trip time" spoken:[NSString stringWithFormat:@"about %@", LSTimeLeftText(duration, YES)]];
        NSUInteger count = route.plannedStopCount;
        [stops setValue:[NSString stringWithFormat:@"%lu", (unsigned long)count] caption:count == 1 ? @"stop" : @"stops" spoken:nil];
        stops.superview.hidden = count == 0;
        PersistenceManager *store = PersistenceManager.shared;
        NSString *path = route.fromTrack ? @"Recorded track" : [self pathNameOfRoute:route leg:0];
        BOOL limits = !options.recordedPace && !route.fromTrack && route.road.limits.length && [self followsLimitsOnPath:route.transportType speed:self.draftSpeedKmh];
        NSString *pace = limits ? [NSString stringWithFormat:@"at %@", [self limitsPhrase]] : options.recordedPace
            ? (fabs(options.paceMultiplier - 1) > 0.01 ? [NSString stringWithFormat:@"recorded pace ×%@", LSFormatDecimal(options.paceMultiplier, 2)] : @"recorded pace")
            : [NSString stringWithFormat:@"at %@", LSSpeedText(self.draftSpeedKmh)];
        if (!route.fromTrack && route.hasLegSettings) {
            // "Roads and streets on foot · at 50 and 5 km/h": each kind once, in the order driven.
            NSMutableArray<NSString *> *paths = [NSMutableArray array], *speeds = [NSMutableArray array];
            BOOL anyLimits = NO;
            for (NSUInteger index = 0; index < route.legs.count; index++) {
                LSRouteLeg *leg = route.legs[index];
                NSString *kind = [self pathNameOfRoute:route leg:index].lowercaseString;
                if (![paths containsObject:kind]) [paths addObject:kind];
                double kmh = leg.hasOwnSpeed ? leg.speedKmh : self.draftSpeedKmh;
                if (route.road.limits.length && [self followsLimitsOnPath:leg.transportType speed:kmh]) { anyLimits = YES; continue; }
                NSString *speed = LSSpeedNumber(kmh);
                if (![speeds containsObject:speed]) [speeds addObject:speed];
            }
            NSString *joined = [NSListFormatter localizedStringByJoiningStrings:paths];
            if (joined.length) path = [[joined substringToIndex:1].uppercaseString stringByAppendingString:[joined substringFromIndex:1]];
            NSString *numbers = speeds.count ? [NSString stringWithFormat:@"%@ %@", [NSListFormatter localizedStringByJoiningStrings:speeds], LSSpeedUnit()] : nil;
            if (anyLimits) pace = numbers ? [NSString stringWithFormat:@"at %@ and %@", [self limitsPhrase], numbers] : [NSString stringWithFormat:@"at %@", [self limitsPhrase]];
            else pace = [NSString stringWithFormat:@"at %@", numbers];
        }
        NSString *motion = options.recordedPace ? nil : (store.smoothMotion ? @"smooth motion" : (options.variation ? @"varied speed" : @"steady speed"));
        if (motion && store.smoothMotion && options.variation) motion = @"smooth motion, varied speed";
        NSMutableArray *parts = [NSMutableArray arrayWithObjects:path, pace, nil];
        if (motion) [parts addObject:motion];
        NSString *waits = options.recordedPace ? nil : [self waitSummaryOfRoute:route];
        if (waits) [parts addObject:waits];
        [parts addObjectsFromArray:[self visitSummaryOfRoute:route]];
        [parts addObjectsFromArray:[self roadSummaryOfRoute:route options:options]];
        self.routeSummary.text = LSJoinFacts(parts);
    } else {
        self.routeSummary.text = @"";
    }
    self.finishButton.hidden = route == nil;
    self.shareButton.hidden = !both;
    self.saveRouteButton.hidden = route == nil;
    LSRouteArchive *saved = route && self.savedRouteSource == route && self.savedRouteSourceID ? [LSRouteStore.shared routeWithID:self.savedRouteSourceID] : nil;
    UIButtonConfiguration *saveConfig = self.saveRouteButton.configuration;
    UIImage *bookmark = [UIImage systemImageNamed:saved ? @"bookmark.fill" : @"bookmark"];
    if (saveConfig.image != bookmark) { saveConfig.image = bookmark; self.saveRouteButton.configuration = saveConfig; }
    self.saveRouteButton.accessibilityLabel = saved ? @"Saved route" : @"Save route";
    self.saveRouteButton.accessibilityValue = saved.name;
    self.saveRouteButton.largeContentTitle = saved ? [NSString stringWithFormat:@"Saved as “%@”", saved.name] : @"Save route";
    self.routeToolsWrap.hidden = self.finishButton.hidden && self.shareButton.hidden;
    [self updateResumeButton];
    [self trimRouteStatus];
    [self sheetContentChanged];
}

- (void)startDraftRoute {
    [self.speedView endEditing:YES]; // A number that is still being typed counts.
    [self finishDrawing];
    LSRoute *route = self.fetchedRoute;
    if (!route || self.directions) return;
    LSPlaybackOptions *options = [self draftOptions];
    __weak typeof(self) weakSelf = self;
    dispatch_block_t start = ^{
        typeof(self) self = weakSelf;
        if (!self || self.closed) return;
        if ([LSSessionController.shared startRoute:[self currentVersionOfRoute:route] options:options]) {
            self.routeDraftChanged = NO;
            // The next run varies its speed in other places.
            self.draftVariationSeed = LSNewVariationSeed();
            [self setRouteFeedback:PersistenceManager.shared.continueInBackground
                ? @"Route started. It keeps moving in the background while iOS lets the app run."
                : @"Route started. Close the picker to return to your app. Leaving the app pauses movement until you come back."
                              tone:LSRouteToneSuccess];
            LSHapticApplied();
            [self showMessage:@"Route started." symbol:@"location.north.line.fill"];
            [self refreshSession];
            [self updateRouteUI];
            [self springAppliedMarker];
            // A pin that was tapped or just set stays enlarged, over the line that is played now.
            for (id<MKAnnotation> pin in self.mapView.selectedAnnotations) [self.mapView deselectAnnotation:pin animated:LSMapAnimationsEnabled()];
            [self setSheetHeight:LSSheetLow animated:YES];
        } else {
            [self setRouteFeedback:@"This route could not be started. Rebuild it and try again." tone:LSRouteToneError];
            [self updateRouteStatus];
            LSHapticWarning();
        }
        LSAnnounce(self.routeFeedback.text);
    };
    if (LSSessionController.shared.snapshot.mode == LSSessionModeOff ||
        (LSSessionController.shared.snapshot.mode == LSSessionModeStatic && route == LSSessionController.shared.retainedRoute && !self.routeDraftChanged)) start();
    else [self confirmAction:@"Replace applied session?" message:@"The app will start at From and follow this route. The currently applied location or route will be replaced." button:@"Replace and start" action:start];
}

- (void)updateSpeedView {
    BOOL drives = [self draftDrives];
    NSString *phrase = nil;
    if (self.draftRecordedPace) {
        BOOL scaled = fabs(self.draftPaceMultiplier - 1) > 0.01;
        phrase = scaled ? [NSString stringWithFormat:@"Recorded ×%@", LSFormatDecimal(self.draftPaceMultiplier, 2)] : @"As recorded";
    } else if (drives && [self followsLimitsOnPath:MKDirectionsTransportTypeAutomobile speed:self.draftSpeedKmh]) {
        phrase = [self limitsPhrase];
        if ([phrase hasPrefix:@"the "]) phrase = @"Speed limits";
    }
    BOOL limits = drives && [self followsLimitsOnPath:MKDirectionsTransportTypeAutomobile speed:LSPresetSpeedKmh(LSTransportModeDriving)];
    [self.speedView showSpeed:self.draftSpeedKmh phrase:phrase muted:self.draftRecordedPace driveFollowsLimits:limits];
}

- (void)recordedPaceTapped {
    LSHapticSelection();
    if (!self.draftRecordedPace) [self willEditRoute:kLSSpeedEdit scope:LSRouteEditSpeed];
    self.draftRecordedPace = YES;
    [self optionsChanged:@"Playing at the recorded pace."];
}

// From the slider, its field or a tap on a preset.
- (void)useSpeed:(double)kmh tapped:(BOOL)tapped {
    if (self.closed || !isfinite(kmh) || kmh < 1 || kmh > 500) return;
    LSTransportMode mode = LSTransportModeForKmh(kmh);
    BOOL overLimit = mode == LSTransportModeDriving && fabs([self limitFactor] - 1) > 0.001;
    BOOL same = !self.draftRecordedPace && fabs(self.draftSpeedKmh - kmh) < 0.01;
    if (same && !(tapped && overLimit)) return;
    [self willEditRoute:kLSSpeedEdit scope:LSRouteEditSpeed];
    // Nobody runs at one exact speed. Until a variation is chosen, Jog and Run bring a small one.
    BOOL varies = (mode == LSTransportModeJogging || mode == LSTransportModeRunning) && !PersistenceManager.shared.speedVariationWasChosen;
    if (varies) PersistenceManager.shared.speedVariation = 2;
    // Back to the limit itself after going over or under it.
    if (mode == LSTransportModeDriving) { PersistenceManager.shared.roadLimitFactor = 1; self.draftLimitFactor = 0; }
    [self setPlaybackSpeed:kmh];
    if (varies) [self showMessage:@"The pace varies a little, like a person’s. Change that below, under motion." symbol:@"waveform.path"];
}

// The trip time follows the thumb. The speed itself changes once, when it is let go.
- (void)previewSpeed:(double)kmh {
    LSRoute *route = self.fetchedRoute;
    NSTimeInterval now = CACurrentMediaTime();
    if (!route || now < self.speedPreviewAt) return;
    LSPlaybackOptions *options = [self draftOptions];
    options.mode = LSTransportModeForKmh(kmh);
    if (options.mode == LSTransportModeCustom) options.customSpeedKmh = kmh;
    options.recordedPace = NO;
    NSTimeInterval duration = [LSRouteSimulator estimatedDurationForRoute:route options:options];
    [self.routeStats[1] setValue:LSTimeLeftText(duration, NO) caption:@"trip time" spoken:[NSString stringWithFormat:@"about %@", LSTimeLeftText(duration, YES)]];
    self.speedPreviewAt = now + (CACurrentMediaTime() - now) * 5;
}

- (void)setPlaybackSpeed:(double)speed {
    if (!isfinite(speed) || speed < 1 || speed > 500) return;
    self.draftSpeedKmh = speed;
    self.draftRecordedPace = NO;
    [self optionsChanged:@"Speed updated."];
}

#pragma mark - Playback

- (void)nudge:(NSInteger)direction {
    // On a leg with its own speed the step changes that leg, which swaps the playing route.
    BOOL playingDraft = [self isPlayingDraft];
    if (![LSSessionController.shared nudgeSpeed:direction]) {
        LSHapticWarning();
        LSAnnounce(direction > 0 ? @"Already at the fastest speed." : @"Already at the slowest speed.");
        return;
    }
    LSHapticSelection();
    if (playingDraft) {
        [self followPlayingRoute];
        LSPlaybackOptions *options = LSRouteSimulator.shared.options;
        self.draftRecordedPace = options.recordedPace;
        self.draftPaceMultiplier = options.paceMultiplier;
        if (!options.recordedPace) self.draftSpeedKmh = options.speedKmh;
        if (fabs(options.limitFactor - [self limitFactor]) > 0.001) self.draftLimitFactor = options.limitFactor;
    }
    [self updateRouteUI];
    LSBump(self.liveSpeedLabel);
    LSAnnounce(self.liveSpeedLabel.text);
}
- (void)slowerTapped { [self nudge:-1]; }
- (void)fasterTapped { [self nudge:1]; }

- (void)instrumentPlayPause {
    LSSessionController *session = LSSessionController.shared;
    if (session.snapshot.mode == LSSessionModePaused) [session resume];
    else [session pause];
    LSHapticImpact(UIImpactFeedbackStyleMedium);
    [self refreshSession];
}

// Called from the session refresh (up to 4 Hz): keep it to label updates and cheap checks.
- (void)updatePlayback {
    LSRouteSimulator *engine = LSRouteSimulator.shared;
    BOOL active = engine.isSimulating;
    BOOL complete = LSSessionController.shared.retainedRoute && engine.totalDistance > 0 && engine.distanceCovered >= engine.totalDistance;
    BOOL show = active || complete;
    BOOL animated = self.view.window != nil;
    LSSetHidden(self.progressPanel, !show, animated);
    // The planner folds away while the route it drafted plays, until Edit route opens it.
    BOOL playingDraft = show && self.fetchedRoute && !self.routeDraftChanged && engine.route == self.fetchedRoute;
    if (!playingDraft) self.routeEditorOpen = NO;
    BOOL folded = playingDraft && !self.routeEditorOpen;
    if (folded != self.routeFolded) {
        self.routeFolded = folded;
        [self routeFoldChanged];
    }
    LSSetHidden(self.routeEndpointsCard, folded, animated);
    LSSetHidden(self.routeTripCard, !folded, animated);
    LSSetHidden(self.routeEditHeader, !(playingDraft && self.routeEditorOpen), animated);
    [self trackMilestonesActive:active complete:complete];
    [self syncRouteCasing];
    [self updateRouteTraveled:NO];
    if (show) [self renderInstrumentActive:active complete:complete];
    [self updateResumeButton];
    [self updatePlayRow];
    [self sheetContentChanged];
}

- (void)openRouteEditor {
    self.routeEditorOpen = YES;
    LSHapticSelection();
    [self updatePlayback];
    [self setSheetHeight:LSSheetFull animated:YES];
    UIButton *from = self.fromButton;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (from.window) UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, from);
    });
}

// The trip row's one action follows the playback state; renamed only when that changes.
- (void)setTripRowPauseAction:(nullable NSString *)name {
    UIView *trip = self.routeTripRow;
    NSArray<UIAccessibilityCustomAction *> *actions = trip.accessibilityCustomActions;
    if (!name) { if (actions.count) trip.accessibilityCustomActions = nil; return; }
    if ([actions.firstObject.name isEqualToString:name]) return;
    __weak typeof(self) weakSelf = self;
    trip.accessibilityCustomActions = @[[[UIAccessibilityCustomAction alloc] initWithName:name actionHandler:^BOOL(__unused UIAccessibilityCustomAction *action) {
        [weakSelf instrumentPlayPause];
        return YES;
    }]];
}

- (void)closeRouteEditor {
    self.routeEditorOpen = NO;
    LSHapticSelection();
    [self updatePlayback];
    UIView *trip = self.routeTripRow;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (trip.window) UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, trip);
    });
}

// "◉ Home → ⦿ Office · 3 stops · next: Stop 2". Rebuilt when the plan changes and on
// milestones, not on the playback tick.
- (void)updateTripSummary {
    NSString *from = self.startPin ? LSPlaceText(self.startPin) : @"From";
    NSString *to = self.endPin ? LSPlaceText(self.endPin) : @"To";
    NSUInteger stops = self.routeStops.count;
    NSString *count = [NSString stringWithFormat:@"%lu %@", (unsigned long)stops, stops == 1 ? @"stop" : @"stops"];
    LSRouteSimulator *engine = LSRouteSimulator.shared;
    BOOL playing = self.fetchedRoute && !self.routeDraftChanged && engine.route == self.fetchedRoute && engine.isSimulating;
    NSUInteger passed = [self passedStopCount];
    NSString *next = playing && stops && passed < stops ? [NSString stringWithFormat:@"Stop %lu", (unsigned long)passed + 1] : nil;
    NSMutableString *tail = [NSMutableString string];
    if (stops) [tail appendFormat:@" · %@", count];
    if (next) [tail appendFormat:@" · next: %@", next];
    UILabel *label = self.routeTripLabel;
    BOOL rtl = label.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    NSString *plain = [NSString stringWithFormat:@"%@ %@ %@%@", from, rtl ? @"←" : @"→", to, tail];
    // A line breaks between the places and not within "127 Walker St".
    NSString *(^whole)(NSString *) = ^NSString *(NSString *name) {
        if (name.length > 24) return name;
        name = [name stringByReplacingOccurrencesOfString:@" " withString:@"\u00A0"];
        return [name stringByReplacingOccurrencesOfString:@"[-–]" withString:@"$0\u2060" options:NSRegularExpressionSearch range:NSMakeRange(0, name.length)];
    };
    // Text and appearance both count: the marker colours are resolved into the images.
    NSString *key = [NSString stringWithFormat:@"%@|%ld|%ld|%@", plain, (long)label.traitCollection.userInterfaceStyle,
                     (long)label.traitCollection.accessibilityContrast, label.traitCollection.preferredContentSizeCategory];
    if (!label.attributedText.length || ![self.routeTripKey isEqualToString:key]) {
        self.routeTripKey = key;
        UIFont *font = label.font;
        UITraitCollection *traits = label.traitCollection;
        NSDictionary *attributes = @{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.labelColor};
        NSAttributedString *(^marker)(NSInteger) = ^NSAttributedString *(NSInteger target) {
            UIColor *color = [LSFillColor(LSTargetColor(target)) resolvedColorWithTraitCollection:traits];
            UIImageSymbolConfiguration *size = [UIImageSymbolConfiguration configurationWithFont:font scale:UIImageSymbolScaleMedium];
            // A white letter, as on the rail and on the map.
            UIImageSymbolConfiguration *colors = [UIImageSymbolConfiguration configurationWithPaletteColors:@[UIColor.whiteColor, color]];
            UIImage *symbol = [UIImage systemImageNamed:kLSTargetSymbols[target] withConfiguration:[size configurationByApplyingConfiguration:colors]];
            // In text a symbol has one colour, so both are drawn into a plain image.
            NSTextAttachment *attachment = [[NSTextAttachment alloc] init];
            attachment.image = [[[UIGraphicsImageRenderer alloc] initWithSize:symbol.size] imageWithActions:^(__unused UIGraphicsImageRendererContext *context) { [symbol drawAtPoint:CGPointZero]; }];
            attachment.bounds = CGRectMake(0, (font.capHeight - symbol.size.height) / 2, symbol.size.width, symbol.size.height);
            NSMutableAttributedString *mark = [[NSAttributedString attributedStringWithAttachment:attachment] mutableCopy];
            [mark appendAttributedString:[[NSAttributedString alloc] initWithString:@"\u00A0" attributes:attributes]];
            return mark;
        };
        NSMutableAttributedString *text = [[NSMutableAttributedString alloc] init];
        [text appendAttributedString:marker(LSEndpointFrom)];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"%@\u00A0%@ ", whole(from), rtl ? @"←" : @"→"] attributes:attributes]];
        [text appendAttributedString:marker(LSEndpointTo)];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:whole(to) attributes:attributes]];
        if (tail.length) {
            [text appendAttributedString:[[NSAttributedString alloc] initWithString:tail
                attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
        }
        // Reaching a stop changes "next: Stop N"; that change cross-dissolves (not motion).
        BOOL nextChanged = self.routeTripNext && ![self.routeTripNext isEqualToString:next ?: @""];
        if (nextChanged && label.window) {
            [UIView transitionWithView:label duration:0.2 options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                            animations:^{ label.attributedText = text; } completion:nil];
        } else {
            label.attributedText = text;
        }
        self.routeTripNext = next ?: @"";
    }
    NSMutableString *spoken = [NSMutableString stringWithFormat:@"Route from %@ to %@", from, to];
    if (stops) [spoken appendFormat:@", via %@", count];
    if (next) [spoken appendFormat:@", next %@", next];
    self.routeTripRow.accessibilityLabel = spoken;
}

- (void)renderInstrumentActive:(BOOL)active complete:(BOOL)complete {
    LSRouteSimulator *engine = LSRouteSimulator.shared;
    LSRouteInstrumentView *gauge = self.routeInstrument;
    LSRoute *route = engine.route;
    double total = engine.totalDistance;
    double covered = complete ? total : MIN(total, MAX(0, engine.distanceCovered));
    double progress = total > 0 ? covered / total : 0;
    double remaining = MAX(0, total - covered);
    if (gauge.boundRoute != route) {
        gauge.boundRoute = route;
        NSMutableArray<NSNumber *> *fractions = [NSMutableArray array];
        for (NSUInteger index = 0; index < route.stopDistances.count && index < route.stopDwells.count; index++) {
            if (route.stopDwells[index].doubleValue < 0 && total > 0) [fractions addObject:@(route.stopDistances[index].doubleValue / total)];
        }
        gauge.bar.stopFractions = fractions;
        LSSetText(gauge.headingLabel, route.destinationTitle);
    }
    NSUInteger planned = gauge.bar.stopFractions.count;
    NSUInteger reached = complete ? planned : MIN(planned, engine.plannedStopsReached);
    BOOL paused = active && engine.isPaused, lost = active && engine.signalLost, heldUp = NO;
    double wait = NAN;
    NSString *state = active ? LSPlaybackState(engine, NULL, &heldUp, &wait) : @"Arrived";
    gauge.bar.stopsPassed = reached;
    gauge.bar.fillColor = heldUp || lost ? LSCachedWarningColor() : LSCachedRouteColor();
    [gauge.bar setProgress:progress animated:YES];
    LSSetText(gauge.percentLabel, LSPercentText(progress));

    NSMutableArray<NSString *> *spoken = [NSMutableArray array];
    NSString *detail = @"";
    if (complete) {
        [self setTripRowPauseAction:nil];
        [gauge.stateChip setTitle:@"Arrived" symbol:@"flag.checkered" color:LSSuccessColor() active:NO];
        [gauge.timeLeft setValue:LSDistance(total) caption:@"travelled" spoken:LSSpokenDistance(total)];
        LSSetText(gauge.doneLabel, @"Whole route done");
        LSSetText(gauge.leftLabel, @"");
        detail = @"Holding the destination until you replay or replace it.";
        [spoken addObjectsFromArray:@[state, [NSString stringWithFormat:@"%@ travelled", LSSpokenDistance(total)]]];
    } else {
        NSTimeInterval timeLeft = [engine remainingTimeEstimate];
        BOOL knownArrival = !paused && isfinite(timeLeft) && timeLeft >= 0;
        NSString *arrives = knownArrival ? LSClockTime([NSDate dateWithTimeIntervalSinceNow:timeLeft]) : nil;
        [gauge.timeLeft setValue:LSTimeLeftText(timeLeft, NO) caption:arrives ? [NSString stringWithFormat:@"left · arrives %@", arrives] : @"left"
                          spoken:LSTimeLeftText(timeLeft, YES)];
        double kmh = engine.currentSpeed * 3.6;
        LSSetText(gauge.doneLabel, [NSString stringWithFormat:@"%@ done", LSDistance(covered)]);
        LSSetText(gauge.leftLabel, [NSString stringWithFormat:@"%@ to go", LSDistance(remaining)]);
        if (paused) detail = @"The location stays put until you resume.";
        else if (lost) detail = @"No signal: your app keeps the last spot from before the tunnel until the exit.";
        [spoken addObjectsFromArray:@[state, [NSString stringWithFormat:@"%@ left", LSTimeLeftText(timeLeft, YES)],
                                      [NSString stringWithFormat:@"%@ to go", LSSpokenDistance(remaining)], LSPercentText(progress),
                                      [NSString stringWithFormat:@"%@ now", LSSpokenSpeed(kmh)]]];
        if (arrives) [spoken addObject:[NSString stringWithFormat:@"Arrives %@", arrives]];
        if (isfinite(wait)) [spoken insertObject:[NSString stringWithFormat:@"moving on in %@", LSTimeLeftText(wait, YES)] atIndex:1];

        LSPlaybackOptions *options = engine.options;
        BOOL recorded = options.recordedPace && route.hasTiming;
        // The speed set for the leg being played: its own, or the route's. Slower and Faster step it.
        double chosen = engine.setSpeedKmh;
        BOOL legOwn = !recorded && engine.currentLegHasOwnSpeed;
        LSSetText(gauge.speedLabel, recorded ? [NSString stringWithFormat:@"Recorded pace ×%@", LSFormatDecimal(options.paceMultiplier, 2)]
                                             : [NSString stringWithFormat:legOwn ? @"Set to %@ on this leg" : @"Set to %@", LSSpeedText(chosen)]);
        gauge.speedLabel.accessibilityLabel = legOwn ? @"Speed on this leg" : @"Speed";
        // At the speed of the road, Slower and Faster say how far under or over it to go.
        BOOL limits = engine.currentLegFollowsRoad;
        if (limits) {
            LSSetText(gauge.speedLabel, LSRoadSpeedText(engine, NO));
            gauge.speedLabel.accessibilityLabel = @"Speed of the road";
        }
        gauge.speedLabel.accessibilityValue = limits ? LSRoadSpeedText(engine, YES) : recorded ? [NSString stringWithFormat:@"%@ times the recorded pace", LSFormatDecimal(options.paceMultiplier, 2)] : LSSpokenSpeed(chosen);
        // Without its row of buttons the set speed or the limit stands with the speed.
        NSString *set = self.sheetPlays ? gauge.speedLabel.text : nil;
        [gauge.speedNow setValue:LSSpeedText(kmh) caption:set.length ? [NSString stringWithFormat:@"now · %@%@", [set substringToIndex:1].lowercaseString, [set substringFromIndex:1]] : @"now"
                          spoken:LSSpokenSpeed(kmh)];
        BOOL miles = LSUsesMiles();
        BOOL fastest = recorded ? options.paceMultiplier >= kLSFastestPace - 0.001 : LSNextSpeedKmh(chosen, 1, miles) <= chosen + 0.01;
        BOOL slowest = recorded ? options.paceMultiplier <= kLSSlowestPace + 0.001 : LSNextSpeedKmh(chosen, -1, miles) >= chosen - 0.01;
        if (limits) { fastest = options.limitFactor > 1.499; slowest = options.limitFactor < 0.501; }
        if (gauge.fasterButton.enabled == fastest) gauge.fasterButton.enabled = !fastest;
        if (gauge.slowerButton.enabled == slowest) gauge.slowerButton.enabled = !slowest;
        gauge.fasterButton.accessibilityValue = fastest ? @"Fastest speed" : nil;
        gauge.slowerButton.accessibilityValue = slowest ? @"Slowest speed" : nil;
        [gauge setPaused:paused];
        // The footer pauses the route on this tab, unless another draft wants to replace it.
        [gauge setShowsPlay:!self.sheetPlays && (route != self.fetchedRoute || self.routeDraftChanged)];
        [self setTripRowPauseAction:paused ? @"Resume route" : @"Pause route"];
    }
    gauge.speedNow.hidden = complete;
    if (gauge.arrivalRow.hidden == complete) gauge.arrivalRow.hidden = !complete;
    BOOL plays = self.sheetPlays, heading = complete || plays, buttons = !complete && !plays;
    if (gauge.headingLabel.hidden == heading) gauge.headingLabel.hidden = !heading;
    gauge.leftLabel.hidden = complete;
    if (gauge.transport.hidden == buttons) gauge.transport.hidden = !buttons;
    // Between Slower and Faster it goes with their row. Hidden by itself, it would leave two buttons
    // of a fixed width to fill the card, and the card shrank to them.
    gauge.speedLabel.hidden = complete && gauge.speedLabel.superview != gauge.transportRow;
    LSSetText(gauge.detailLabel, detail);
    gauge.detailLabel.hidden = detail.length == 0;
    if (detail.length) [spoken addObject:detail];
    gauge.readout.accessibilityValue = [spoken componentsJoinedByString:@". "];
}

// Spoken milestones while the picker is open: halfway, each planned stop, and arrival, each
// once per run. Opening the picker mid-route only records where it is, silently.
- (void)trackMilestonesActive:(BOOL)active complete:(BOOL)complete {
    LSRouteSimulator *engine = LSRouteSimulator.shared;
    LSRoute *route = engine.route;
    if (!route || (!active && !complete)) {
        // No longer the applied one: its passed stops get their numbers back.
        if (self.milestoneRoute) { self.milestoneRoute = nil; [self refreshStopProgress]; }
        return;
    }
    double total = engine.totalDistance;
    double covered = complete ? total : engine.distanceCovered;
    NSUInteger stops = complete ? route.plannedStopCount : engine.plannedStopsReached;
    BOOL halfway = total > 0 && covered >= total / 2;
    if (route != self.milestoneRoute || covered + 5 < self.milestoneCovered) {
        self.milestoneRoute = route;
        self.milestoneCovered = covered;
        self.milestoneStops = stops;
        self.milestoneHalfway = halfway;
        self.milestoneArrived = complete;
        [self refreshStopProgress];
        return;
    }
    self.milestoneCovered = covered;
    NSString *message = nil;
    BOOL arrived = complete && !self.milestoneArrived;
    if (arrived) {
        NSString *destination = route.destinationTitle;
        message = [destination hasPrefix:@"To "] ? [NSString stringWithFormat:@"Arrived at %@.", [destination substringFromIndex:3]] : @"Arrived.";
        [self celebrateArrival];
    } else if (stops > self.milestoneStops) {
        message = [NSString stringWithFormat:@"Reached stop %lu of %lu.", (unsigned long)stops, (unsigned long)route.plannedStopCount];
    } else if (halfway && !self.milestoneHalfway) {
        message = [NSString stringWithFormat:@"Halfway. About %@ left.", LSTimeLeftText(engine.remainingTimeEstimate, YES)];
    }
    BOOL stopsChanged = stops != self.milestoneStops;
    self.milestoneArrived = complete;
    self.milestoneStops = stops;
    self.milestoneHalfway = halfway;
    if (stopsChanged || arrived) [self refreshStopProgress];
    if (message && self.view.window) LSAnnounce(message);
}

- (void)celebrateArrival {
    if (!self.view.window) return;
    LSHapticSuccess();
    LSBump(self.routeInstrument.stateChip);
    [self springAppliedMarker];
}

// A short spring on the applied marker when a route starts or arrives.
- (void)springAppliedMarker {
    if (!self.appliedPin || !LSMapAnimationsEnabled()) return;
    MKAnnotationView *view = [self.mapView viewForAnnotation:self.appliedPin];
    if (!view) return;
    view.transform = CGAffineTransformMakeScale(0.55, 0.55);
    LSAnimateBouncy(^{ view.transform = CGAffineTransformIdentity; }, nil);
}

- (NSUInteger)passedStopCount {
    LSRouteSimulator *engine = LSRouteSimulator.shared;
    LSRoute *route = self.fetchedRoute;
    if (!route || self.routeDraftChanged || engine.route != route) return 0;
    if (engine.totalDistance > 0 && engine.distanceCovered >= engine.totalDistance) return route.plannedStopCount;
    return engine.isSimulating ? engine.plannedStopsReached : 0;
}

- (void)refreshStopProgress {
    [self updateTripSummary];
    for (LSStopAnnotation *stop in self.routeStops) {
        MKMarkerAnnotationView *view = (id)[self.mapView viewForAnnotation:stop];
        if ([view isKindOfClass:MKMarkerAnnotationView.class]) [self styleRouteAnnotationView:view];
    }
    [self refreshStopRails];
}

#pragma mark - Saved routes and resume (#20)

// A saved route with only its places: each leg's path and speed as saved, for the lookup.
- (void)adoptLegsOfArchive:(LSRouteArchive *)archive {
    NSArray<MKPointAnnotation *> *places = [self legDepartures];
    if (archive.legs.count != places.count) return;
    MKDirectionsTransportType routeType = [self routePathType];
    for (NSUInteger leg = 0; leg < places.count; leg++) {
        LSArchivedLeg *saved = archive.legs[leg];
        MKDirectionsTransportType type = LSTransportTypeForArchivePath(saved.path, routeType);
        LSLegChoice *choice = LSLegChoiceOf(places[leg]);
        choice.transport = type != routeType ? type : 0;
        choice.speedKmh = saved.speedKmh;
    }
}

- (void)updateResumeButton {
    LSResumeOffer *offer = LSSessionController.shared.resumeOffer;
    // Only over the route it belongs to; another draft keeps the planner for itself.
    BOOL show = offer && self.fetchedRoute == offer.route && !self.routeDraftChanged && !self.directions;
    NSString *summary = show ? LSResumeSummary(offer, NO) : @"";
    NSString *key = [NSString stringWithFormat:@"%d|%@", show, summary];
    if ([key isEqualToString:self.resumeButtonKey]) return;
    self.resumeButtonKey = key;
    if (show) {
        UIButtonConfiguration *config = self.resumeRouteButton.configuration;
        config.subtitle = summary;
        self.resumeRouteButton.configuration = config;
        self.resumeRouteButton.accessibilityLabel = @"Resume route";
        self.resumeRouteButton.accessibilityValue = LSResumeSummary(offer, YES);
    }
    self.resumeRouteButton.hidden = !show;
}

- (void)resumeStoppedRoute {
    LSResumeOffer *offer = LSSessionController.shared.resumeOffer;
    if (!offer || self.closed) { [self updateResumeButton]; return; }
    [self routeResumed:[LSSessionController.shared resumeRoute] offer:offer];
}

- (void)resumeRouteOffer:(LSResumeOffer *)offer {
    [self routeResumed:[LSSessionController.shared resumeOffer:offer] offer:offer];
}

- (void)keepRouteOffer:(LSResumeOffer *)offer {
    [LSSessionController.shared keepOffer:offer];
    // The planner may have the same route with the names of its places by now.
    if (!self.routeDraftChanged && [self.fetchedRoute hasSamePathAs:offer.route]) self.fetchedRoute = offer.route;
    [self refreshSession];
    [self routeStoppedPartWay];
}

// The card said how the route set off or went on.
- (void)routeStoppedPartWay {
    LSResumeOffer *offer = LSSessionController.shared.resumeOffer;
    if (offer && self.fetchedRoute == offer.route && !self.routeDraftChanged) [self setRouteFeedback:kLSStoppedHint tone:LSRouteToneInfo];
    [self updateRouteUI];
}

- (void)routeResumed:(BOOL)resumed offer:(LSResumeOffer *)offer {
    if (resumed) {
        // The planner shows this route, so it is the one playing again.
        if (!self.routeDraftChanged && [self.fetchedRoute hasSamePathAs:offer.route]) self.fetchedRoute = offer.route;
        if (self.fetchedRoute == offer.route) self.routeDraftChanged = NO;
        [self setRouteFeedback:@"Route resumed where it stopped." tone:LSRouteToneSuccess];
        LSHapticApplied();
        [self showMessage:@"Route resumed." symbol:@"location.north.line.fill"];
        if (self.tab == LSPickerTabRoute && self.fetchedRoute == offer.route) [self setSheetHeight:LSSheetLow animated:YES]; // As after Start.
        [self refreshSession];
        [self updateRouteUI];
        [self springAppliedMarker];
    } else {
        [self setRouteFeedback:@"The route could not be resumed. Replay it, or build it again." tone:LSRouteToneError];
        [self updateRouteStatus];
        LSHapticWarning();
    }
    LSAnnounce(self.routeFeedback.text);
}

- (void)promptRouteName:(NSString *)name title:(NSString *)title button:(NSString *)button save:(BOOL (^)(NSString *name))save {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:@"Choose a name from 1 to 120 characters." preferredStyle:UIAlertControllerStyleAlert];
    NSString *initial = name.length > 120 ? [name substringToIndex:120] : (name ?: @"");
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = initial;
        field.placeholder = @"Route name";
        field.accessibilityLabel = @"Route name";
        field.autocapitalizationType = UITextAutocapitalizationTypeWords;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak UIAlertController *weakAlert = alert;
    UIAlertAction *confirm = [UIAlertAction actionWithTitle:button style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *entered = [LSRouteArchive validName:weakAlert.textFields.firstObject.text];
        if (entered) save(entered);
    }];
    confirm.enabled = [LSRouteArchive validName:initial] != nil;
    __weak UIAlertAction *weakConfirm = confirm;
    [alert.textFields.firstObject addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        BOOL valid = [LSRouteArchive validName:weakAlert.textFields.firstObject.text] != nil;
        weakConfirm.enabled = valid;
        weakAlert.message = valid ? @"This name identifies your saved route." : @"Enter a name from 1 to 120 characters.";
    }] forControlEvents:UIControlEventEditingChanged];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:confirm];
    alert.preferredAction = confirm;
    [self presentViewController:alert animated:LSMapAnimationsEnabled() completion:nil];
}

- (void)saveCurrentRoute {
    [self finishDrawing];
    LSRoute *route = self.fetchedRoute;
    if (!route || self.directions || self.closed) return;
    LSRouteArchive *existing = self.savedRouteSource == route && self.savedRouteSourceID ? [LSRouteStore.shared routeWithID:self.savedRouteSourceID] : nil;
    __weak typeof(self) weakSelf = self;
    if (existing) {
        [self confirmAction:@"Already saved" message:[NSString stringWithFormat:@"This route is saved as “%@”.", existing.name] button:@"Save another copy" action:^{
            [weakSelf nameNewRoute:route];
        }];
        return;
    }
    [self nameNewRoute:route];
}

- (void)nameNewRoute:(LSRoute *)route {
    if (LSRouteStore.shared.count >= LSRouteStore.capacity) {
        UIAlertController *limit = [UIAlertController alertControllerWithTitle:@"50 saved routes maximum" message:@"Delete a saved route before adding another." preferredStyle:UIAlertControllerStyleAlert];
        [limit addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:limit animated:LSMapAnimationsEnabled() completion:nil];
        LSHapticWarning();
        return;
    }
    __weak typeof(self) weakSelf = self;
    LSRoute *asked = route;
    LSRoutePlayback *playback = ([self currentVersionOfRoute:route] == self.fetchedRoute ? [self draftOptions] : LSRouteSimulator.shared.options).playback;
    [self promptRouteName:route.title title:@"Save route" button:@"Save" save:^BOOL(NSString *name) {
        typeof(self) self = weakSelf;
        if (!self) return NO;
        LSRoute *route = [self currentVersionOfRoute:asked];
        // The whole definition: places, path, and the speed, motion and waits it plays with.
        LSRouteArchive *archive = route.archive;
        archive.name = name;
        archive.playback = playback;
        BOOL saved = [LSRouteStore.shared addRoute:archive];
        if (saved) {
            self.savedRouteSource = route;
            self.savedRouteSourceID = archive.identifier;
            LSHapticSuccess();
        } else {
            LSHapticWarning();
        }
        [self showMessage:saved ? @"Route saved. It’s on the Saved tab." : @"Could not save. Check the name and the 50-route limit."
                   symbol:saved ? @"bookmark.fill" : @"exclamationmark.triangle.fill"];
        if (saved) LSBump(self.saveRouteButton);
        [self updateRouteStatus];
        [self reloadSavedPlaces];
        return saved;
    }];
}

// Saved while its roads were still being looked up: the saved copy gets them too.
- (void)savedRouteLearned:(LSRoute *)route {
    LSRouteArchive *saved = self.savedRouteSourceID ? [LSRouteStore.shared routeWithID:self.savedRouteSourceID] : nil;
    if (!saved) return;
    LSRouteArchive *archive = route.archive;
    archive.name = saved.name;
    archive.playback = saved.playback;
    archive.createdAt = saved.createdAt;
    [LSRouteStore.shared replaceRouteWithID:saved.identifier by:archive];
}

- (void)loadSavedRoute:(LSRouteArchive *)archive start:(BOOL)start {
    if (![archive isKindOfClass:LSRouteArchive.class] || archive.places.count < 2 || self.closed) return;
    [self showTab:LSPickerTabRoute animated:YES];
    [self willEditRoute:[NSString stringWithFormat:@"loaded “%@”", archive.name] scope:LSRouteEditEverything];
    [self clearRouteDraft];
    NSArray<LSArchivedPlace *> *places = archive.places;
    LSArchivedPlace *first = places.firstObject, *last = places.lastObject;
    self.startPin = [[LSStartAnnotation alloc] init];
    self.startPin.coordinate = CLLocationCoordinate2DMake(first.latitude, first.longitude);
    self.startPin.title = @"From";
    self.startPin.subtitle = first.name;
    self.endPin = [[LSDestinationAnnotation alloc] init];
    self.endPin.coordinate = CLLocationCoordinate2DMake(last.latitude, last.longitude);
    self.endPin.title = @"To";
    self.endPin.subtitle = last.name;
    for (NSUInteger index = 1; index + 1 < places.count && self.routeStops.count < kLSMaximumStops; index++) {
        LSStopAnnotation *stop = [[LSStopAnnotation alloc] init];
        stop.coordinate = CLLocationCoordinate2DMake(places[index].latitude, places[index].longitude);
        stop.subtitle = places[index].name;
        LSLegChoiceOf(stop).wait = places[index].wait;
        [self storeVisit:places[index].visit ofPlace:stop];
        [self.routeStops addObject:stop];
    }
    [self storeVisit:first.visit ofPlace:self.startPin];
    [self storeVisit:last.visit ofPlace:self.endPin];
    [self renumberStops];
    [self.mapView addAnnotations:@[self.startPin, self.endPin]];
    [self.mapView addAnnotations:self.routeStops];
    [self setRoutePathType:LSTransportTypeForArchivePath(archive.path, MKDirectionsTransportTypeWalking)];
    // Each leg's own path and speed, from the built route (whose leg directions are then known),
    // or as saved when only the places survived.
    LSRoute *route = [LSRoute routeWithArchive:archive];
    if (route) [self adoptLegsOfRoute:route];
    else [self adoptLegsOfArchive:archive];
    [self rebuildStopRows];
    self.endpointSegment.selectedSegmentIndex = LSEndpointTo;
    self.endpoint = LSEndpointTo;
    // The planner's speed, and the motion and waits it shares with Settings, as saved.
    LSPlaybackOptions *options = [LSPlaybackOptions optionsWithPlayback:archive.playback];
    if (options) {
        self.draftSpeedKmh = options.speedKmh;
        self.draftPaceMultiplier = options.paceMultiplier;
        // Routes saved before the road switches existed leave them as they are, and so do tracks,
        // which have no use for them.
        [self adoptSettingsOfOptions:options roads:archive.playback.choosesRoads && !archive.fromTrack];
    }
    if (!route) {
        // Only its places survived: look the streets up again, as for a new draft.
        [self updateRouteUI];
        [self fetchRoute];
        for (MKPointAnnotation *place in [self.routeStops arrayByAddingObject:(id)self.endPin]) [self lookUpVisitOfPlace:place];
        LSAnnounce([NSString stringWithFormat:@"Loaded %@. Building the route.", archive.name]);
        return;
    }
    [self showDraftRoute:route];
    self.draftRecordedPace = options.recordedPace && route.hasTiming;
    self.savedRouteSource = route;
    self.savedRouteSourceID = archive.identifier;
    [self setRouteFeedback:[NSString stringWithFormat:@"Loaded “%@”. Tap Start route when you’re ready.", archive.name] tone:LSRouteToneSuccess];
    [self routeWasBuilt];
    [self updateRouteUI];
    if (start) [self startDraftRoute];
    else LSAnnounce([NSString stringWithFormat:@"Loaded %@. Start it when you’re ready.", archive.name]);
}
@end

@implementation MapPickerViewController (LSRouteMapStyle)
- (MKOverlayRenderer *)routeRendererForOverlay:(id<MKOverlay>)overlay {
    MKOverlayRenderer *drawing = [self drawRendererForOverlay:overlay];
    if (drawing) return drawing;
    UITraitCollection *traits = self.mapView.traitCollection;
    if (self.routePolyline && (id)overlay == self.routePolyline) {
        LSRouteLineRenderer *renderer = [[LSRouteLineRenderer alloc] initWithPolyline:self.routePolyline];
        renderer.lineWidth = LSRouteLineWidth();
        renderer.lineCap = kCGLineCapRound;
        renderer.lineJoin = kCGLineJoinRound;
        double location = [self traveledLocation];
        [renderer applyTraveled:location traits:traits];
        renderer.alpha = [self routeLineAlpha];
        self.routeLineRenderer = renderer;
        self.routeTraveledShown = location;
        self.routeTraveledAt = NSProcessInfo.processInfo.systemUptime;
        [self updateRouteTrail];
        return renderer;
    }
    if (self.routeCasing && (id)overlay == self.routeCasing) {
        LSRouteCasingRenderer *renderer = [[LSRouteCasingRenderer alloc] initWithPolyline:self.routeCasing];
        renderer.lineWidth = LSRouteLineWidth() + 4;
        renderer.lineCap = kCGLineCapRound;
        renderer.lineJoin = kCGLineJoinRound;
        [renderer applyTraits:traits];
        renderer.alpha = [self routeLineAlpha];
        self.routeCasingRenderer = renderer;
        return renderer;
    }
    if (self.routeTrail && (id)overlay == self.routeTrail) {
        LSRouteCasingRenderer *renderer = [[LSRouteCasingRenderer alloc] initWithPolyline:self.routeTrail];
        renderer.color = LSRouteTraveledColor();
        renderer.lineWidth = LSRouteLineWidth();
        renderer.lineCap = kCGLineCapRound;
        renderer.lineJoin = kCGLineJoinRound;
        [renderer applyTraits:traits];
        renderer.alpha = [self routeTrailAlpha];
        self.routeTrailRenderer = renderer;
        return renderer;
    }
    if (self.routeArrows && (id)overlay == self.routeArrows) {
        LSRouteArrowRenderer *renderer = [[LSRouteArrowRenderer alloc] initWithOverlay:self.routeArrows];
        [renderer applyTraits:traits];
        renderer.zoom = [self mapZoom];
        renderer.alpha = [self routeLineAlpha];
        self.routeArrowRenderer = renderer;
        return renderer;
    }
    return nil;
}

- (void)styleRouteAnnotationView:(MKMarkerAnnotationView *)view {
    id<MKAnnotation> annotation = view.annotation;
    view.titleVisibility = MKFeatureVisibilityAdaptive;
    view.subtitleVisibility = MKFeatureVisibilityHidden;
    if ([annotation isKindOfClass:LSStartAnnotation.class]) {
        view.markerTintColor = LSFillColor(LSSuccessColor());
        view.glyphImage = nil;
        view.glyphText = @"A";
        view.accessibilityLabel = [NSString stringWithFormat:@"From: %@", LSPlaceText(annotation)];
    } else if ([annotation isKindOfClass:LSDestinationAnnotation.class]) {
        view.markerTintColor = LSFillColor(LSErrorColor());
        view.glyphImage = nil;
        view.glyphText = @"B";
        view.accessibilityLabel = [NSString stringWithFormat:@"To: %@", LSPlaceText(annotation)];
    } else if ([annotation isKindOfClass:LSStopAnnotation.class]) {
        NSUInteger index = [self.routeStops indexOfObject:(LSStopAnnotation *)annotation];
        BOOL passed = index != NSNotFound && index < [self passedStopCount];
        // Numbered while ahead; a grey check once the playing route has passed it.
        view.markerTintColor = passed ? UIColor.systemGrayColor : LSFillColor(LSWarningColor());
        view.glyphImage = passed ? [UIImage systemImageNamed:@"checkmark"] : nil;
        view.glyphText = passed || index == NSNotFound ? nil : [NSString stringWithFormat:@"%lu", (unsigned long)index + 1];
        NSString *place = LSPlaceText(annotation);
        view.accessibilityLabel = index == NSNotFound ? place : [NSString stringWithFormat:@"Stop %lu%@: %@", (unsigned long)index + 1, passed ? @", passed" : @"", place];
    }
}
@end
