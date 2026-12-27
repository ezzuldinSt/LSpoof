#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Where a list ends on glass there is no solid bar to run under, so what scrolls out fades out.
typedef struct {
    CGFloat top, bottom; // Length of the fade, while there is more that way.
    CGFloat covered;     // Height at the lower end where nothing shows: behind a button that floats there.
} LSFadeEdges;

@interface LSFadingScrollView : UIScrollView
@property (nonatomic) LSFadeEdges fade;
@end
@interface LSFadingTableView : UITableView
@property (nonatomic) LSFadeEdges fade;
@end

// A row of chips that scrolls sideways. It starts with the first one, also right to left.
@interface LSChipStrip : UIScrollView
- (instancetype)initWithRow:(UIView *)row;
- (void)scrollToStart;
@end

NS_ASSUME_NONNULL_END
