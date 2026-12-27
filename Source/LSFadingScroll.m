#import "LSFadingScroll.h"

@interface LSFadeStrip : UIView
@end
@implementation LSFadeStrip
+ (Class)layerClass { return CAGradientLayer.class; }
@end

// Three views and not one gradient: their frames follow along when the list's size is animated.
@interface LSFadeMask : UIView
@end
@implementation LSFadeMask {
    LSFadeStrip *_upper, *_lower;
    UIView *_middle;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _upper = [[LSFadeStrip alloc] init];
    _lower = [[LSFadeStrip alloc] init];
    _middle = [[UIView alloc] init];
    _middle.backgroundColor = UIColor.blackColor;
    id clear = (id)UIColor.clearColor.CGColor, solid = (id)UIColor.blackColor.CGColor;
    ((CAGradientLayer *)_upper.layer).colors = @[clear, solid];
    ((CAGradientLayer *)_lower.layer).colors = @[solid, clear];
    for (UIView *view in @[_upper, _middle, _lower]) [self addSubview:view];
    return self;
}
- (void)place:(LSFadeEdges)fade in:(UIScrollView *)scroll {
    CGRect bounds = scroll.bounds;
    self.frame = bounds;
    CGFloat width = bounds.size.width, end = MAX(0, bounds.size.height - fade.covered);
    // As long as there is less left than the fade is tall, it is only that tall.
    CGFloat above = MIN(fade.top, MAX(0, bounds.origin.y + scroll.adjustedContentInset.top));
    CGFloat below = MIN(fade.bottom, MAX(0, scroll.contentSize.height - bounds.origin.y - end));
    _upper.frame = CGRectMake(0, 0, width, above);
    _middle.frame = CGRectMake(0, above, width, MAX(0, end - above - below));
    _lower.frame = CGRectMake(0, MAX(above, end - below), width, below);
}
+ (void)fade:(LSFadeEdges)fade in:(UIScrollView *)scroll {
    LSFadeMask *mask = (LSFadeMask *)scroll.maskView;
    if (![mask isKindOfClass:LSFadeMask.class]) {
        mask = [[LSFadeMask alloc] init];
        scroll.maskView = mask;
    }
    [mask place:fade in:scroll];
}
@end

@implementation LSFadingScrollView
- (void)setFade:(LSFadeEdges)fade { _fade = fade; [self setNeedsLayout]; }
- (void)layoutSubviews {
    [super layoutSubviews];
    [LSFadeMask fade:self.fade in:self];
}
@end
@implementation LSFadingTableView
- (void)setFade:(LSFadeEdges)fade { _fade = fade; [self setNeedsLayout]; }
- (void)layoutSubviews {
    [super layoutSubviews];
    [LSFadeMask fade:self.fade in:self];
}
@end

@implementation LSChipStrip {
    BOOL _started;
}
- (instancetype)initWithRow:(UIView *)row {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.showsHorizontalScrollIndicator = NO;
    self.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:self.contentLayoutGuide.topAnchor],
        [row.bottomAnchor constraintEqualToAnchor:self.contentLayoutGuide.bottomAnchor],
        [row.leadingAnchor constraintEqualToAnchor:self.contentLayoutGuide.leadingAnchor],
        [row.trailingAnchor constraintEqualToAnchor:self.contentLayoutGuide.trailingAnchor],
        [row.heightAnchor constraintEqualToAnchor:self.frameLayoutGuide.heightAnchor]]];
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    if (_started || self.contentSize.width <= 0 || self.bounds.size.width <= 0) return;
    _started = YES;
    [self scrollToStart];
}
- (void)scrollToStart {
    UIEdgeInsets inset = self.contentInset;
    BOOL mirrored = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat last = self.contentSize.width + inset.right - self.bounds.size.width;
    self.contentOffset = CGPointMake(mirrored ? MAX(-inset.left, last) : -inset.left, 0);
}
@end
