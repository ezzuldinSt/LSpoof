#import "LSGlassSheet.h"
#import "LSUI.h"

static const CGFloat kLSSheetRadius = 24;

// iOS 26.1 and later; newer than the SDK this builds with.
@protocol LSSheetBackground <NSObject>
- (void)setBackgroundEffect:(nullable UIVisualEffect *)effect;
@end

// Enough of the page's colour under the glass to read on. It closes towards the lower end, where the
// picker behind ends before the sheet does.
@interface LSSheetGround : UIView
@end
@implementation LSSheetGround
+ (Class)layerClass { return CAGradientLayer.class; }
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.userInteractionEnabled = NO;
    [self updateColors];
    return self;
}
- (void)updateColors {
    UIColor *page = [UIColor.systemGroupedBackgroundColor resolvedColorWithTraitCollection:self.traitCollection];
    CGFloat open = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark ? 0.6 : 0.7;
    CAGradientLayer *gradient = (CAGradientLayer *)self.layer;
    gradient.colors = @[(id)[page colorWithAlphaComponent:open].CGColor, (id)[page colorWithAlphaComponent:open].CGColor, (id)page.CGColor];
    gradient.locations = @[@0, @0.6, @0.94];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self updateColors];
}
@end

@implementation LSGlassSheet {
    UIViewController *_content;
}
- (instancetype)initWithContent:(UIViewController *)content {
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _content = content;
    self.modalPresentationStyle = UIModalPresentationPageSheet;
    UISheetPresentationController *sheet = self.sheetPresentationController;
    sheet.detents = @[[UISheetPresentationControllerDetent largeDetent]];
    sheet.prefersGrabberVisible = YES;
    sheet.preferredCornerRadius = kLSSheetRadius;
    // iOS paints a sheet of full height solid, also behind a clear view.
    if ([sheet respondsToSelector:@selector(setBackgroundEffect:)]) [(id<LSSheetBackground>)sheet setBackgroundEffect:[[UIVisualEffect alloc] init]];
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    // The ground is behind the glass, not in it: glass lets what is behind shine through whatever stands on it.
    LSSheetGround *ground = [[LSSheetGround alloc] init];
    UIVisualEffectView *glass = LSGlassView(kLSSheetRadius, NO);
    UIView *content = _content.view;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [self addChildViewController:_content];
    [self.view addSubview:ground];
    [self.view addSubview:glass];
    [glass.contentView addSubview:content];
    for (NSArray<UIView *> *pair in @[@[ground, self.view], @[glass, self.view], @[content, glass.contentView]]) {
        [NSLayoutConstraint activateConstraints:@[
            [pair[0].topAnchor constraintEqualToAnchor:pair[1].topAnchor], [pair[0].bottomAnchor constraintEqualToAnchor:pair[1].bottomAnchor],
            [pair[0].leadingAnchor constraintEqualToAnchor:pair[1].leadingAnchor], [pair[0].trailingAnchor constraintEqualToAnchor:pair[1].trailingAnchor]]];
    }
    [_content didMoveToParentViewController:self];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    void (^covers)(BOOL) = self.covers;
    if (covers && ![self.transitionCoordinator animateAlongsideTransition:^(__unused id<UIViewControllerTransitionCoordinatorContext> context) { covers(YES); } completion:nil]) covers(YES);
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // Not for a dialog or a share sheet on top of this one.
    // Back at once, still under the sheet: glass that fades in takes longer than the sheet does.
    if (self.isBeingDismissed && self.covers) [UIView performWithoutAnimation:^{ self.covers(NO); }];
}
@end
