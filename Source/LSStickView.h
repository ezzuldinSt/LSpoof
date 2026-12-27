#import <UIKit/UIKit.h>
#import "LSOverlayRoot.h"

NS_ASSUME_NONNULL_BEGIN

// The joystick on the screen (#34): a round pad with a knob, the speed, a button that keeps it
// going and one to close it. It can be moved by its edges and remembers where it was left. Shows
// and drives LSSteering. With a game controller it shrinks to its speed, until it is tapped.
@interface LSStickViewController : LSOverlayRootController
// The part that takes touches; the app gets all others.
@property (nonatomic, readonly) UIView *panel;
- (void)stickWillAppear;
@end

NS_ASSUME_NONNULL_END
