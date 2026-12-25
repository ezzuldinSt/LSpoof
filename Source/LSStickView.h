#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// The joystick on the screen (#34): a round pad with a knob, the speed, a button that keeps it
// going and one to close it. It can be moved by its edges and remembers where it was left. Shows
// and drives LSSteering.
@interface LSStickViewController : UIViewController
// The part that takes touches; the app gets all others.
@property (nonatomic, readonly) UIView *panel;
- (void)stickWillAppear;
@end

NS_ASSUME_NONNULL_END
