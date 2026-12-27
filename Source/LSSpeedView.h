#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// The route's speed in one control: the number, which can be typed, over a slider with the presets
// (Walk, Jog, Run, Bike, Drive) as notches. Each notch ticks as the thumb gets there and holds the speed a little.
@interface LSSpeedView : UIView
// The speed to use, in km/h: when the thumb is let go, a number was typed, or a preset was tapped.
@property (nonatomic, copy, nullable) void (^chosen)(double kmh, BOOL tapped);
// The speed under the thumb or in the field, before it is used.
@property (nonatomic, copy, nullable) void (^previewed)(double kmh);
@property (nonatomic, copy, nullable) dispatch_block_t settled; // It was previewed, and stays what it was.
// The keyboard comes or goes.
@property (nonatomic, copy, nullable) dispatch_block_t typingChanged;
@property (nonatomic, readonly) BOOL typing;
// phrase stands in for the number ("Speed limits"). muted: the slider is not what sets the pace.
- (void)showSpeed:(double)kmh phrase:(nullable NSString *)phrase muted:(BOOL)muted driveFollowsLimits:(BOOL)limits;
@end

NS_ASSUME_NONNULL_END
