#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// A sheet as one piece of glass over the picker behind it. The content's own views leave their
// background clear.
@interface LSGlassSheet : UIViewController
- (instancetype)initWithContent:(UIViewController *)content;
// Called with the sheet's way in and before its way out, for what should not shine through it.
@property (nonatomic, copy, nullable) void (^covers)(BOOL covered);
@end

NS_ASSUME_NONNULL_END
