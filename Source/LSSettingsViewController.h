#import <UIKit/UIKit.h>
NS_ASSUME_NONNULL_BEGIN
// Every change applies at once, with Undo in the bar for as long as the screen is open.
@interface LSSettingsViewController : UIViewController
// After each change that was stored, and after each one taken back.
@property (nonatomic, copy, nullable) void (^didChange)(void);
// After a backup restore, with a message to show.
@property (nonatomic, copy, nullable) void (^didRestore)(NSString *message);
@end
NS_ASSUME_NONNULL_END
