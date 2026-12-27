#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
// The small player that grows out of the floating button while a route plays: where it goes, the time
// left and the speed, with Slower, Pause and Faster. The button stays where it is, as the bar's end.
@interface LSMiniPlayer : UIView
@property (nonatomic, copy, nullable) dispatch_block_t tapped;  // Anywhere beside the buttons.
@property (nonatomic, copy, nullable) dispatch_block_t toggled; // Pause or Resume.
@property (nonatomic, copy, nullable) void (^stepped)(NSInteger direction);
@property (nonatomic, copy, nullable) dispatch_block_t closed;  // Back in the button.
@property (nonatomic, readonly) BOOL isOpen;
// Also while it shrinks back: the glass of the button is part of the bar until then.
@property (nonatomic, readonly) BOOL isShowing;
// frame is the open bar, button what it grows from, both in the superview; right says at which end
// the button is.
- (void)openInFrame:(CGRect)frame button:(CGRect)button right:(BOOL)right;
- (void)close;
// Gone at once, or with the button inside an animation of the caller's; reset afterwards.
- (void)vanish;
- (void)reset;
// What the route is doing now. Cheap enough for four times a second.
- (void)refresh;
// A few words in place of the time and speed for two seconds, such as the speed just set.
- (void)say:(NSString *)words;
// The route is over: no more buttons.
- (void)showArrival;
@end
NS_ASSUME_NONNULL_END
