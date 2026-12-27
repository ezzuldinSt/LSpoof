#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// The root of a window that floats over the app. How the screen turns and what hides at its edges stays
// up to the app below: a locked orientation is not unlocked by a button.
@interface LSOverlayRootController : UIViewController
@end

NS_ASSUME_NONNULL_END
