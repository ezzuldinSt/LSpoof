#import "LSOverlayRoot.h"

@implementation LSOverlayRootController
// The app's controller in front, where UIKit would ask.
- (nullable UIViewController *)appController {
    UIWindow *own = self.viewIfLoaded.window, *found = nil;
    for (UIWindow *window in own.windowScene.windows) {
        if (window == own || window.hidden || window.windowLevel != UIWindowLevelNormal || !window.rootViewController ||
            [window.rootViewController isKindOfClass:LSOverlayRootController.class]) continue;
        if (!found || window.isKeyWindow) found = window;
    }
    UIViewController *controller = found.rootViewController;
    for (UIViewController *next = controller.presentedViewController; next && !next.isBeingDismissed; next = next.presentedViewController) {
        if (next.modalPresentationStyle == UIModalPresentationFullScreen || next.modalPresentationStyle == UIModalPresentationOverFullScreen) controller = next;
    }
    return controller;
}
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return [self appController].supportedInterfaceOrientations ?: [super supportedInterfaceOrientations]; }
- (BOOL)prefersHomeIndicatorAutoHidden {
    UIViewController *controller = [self appController];
    for (UIViewController *child = controller; child; child = child.childViewControllerForHomeIndicatorAutoHidden) controller = child;
    return controller.prefersHomeIndicatorAutoHidden;
}
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    UIViewController *controller = [self appController];
    for (UIViewController *child = controller; child; child = child.childViewControllerForScreenEdgesDeferringSystemGestures) controller = child;
    return controller.preferredScreenEdgesDeferringSystemGestures;
}
@end
