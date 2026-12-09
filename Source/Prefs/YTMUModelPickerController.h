#import <UIKit/UIKit.h>
#import "../Translation/YTMUModelList.h"

NS_ASSUME_NONNULL_BEGIN

// The model chooser behind a Model row: "Enter manually", then — when the
// configured model is not among them — that model on its own, still
// checked, with a note; then the models the provider says are available,
// each with its price where the list has one. Opens scrolled to the
// checked model. Picking a row calls `selectionHandler`; the manual row
// calls `manualEntryHandler`. Nothing is written here.
@interface YTMUModelPickerController : UITableViewController
@property (nonatomic, strong) YTMULLMModelList *list;
@property (nonatomic, copy, nullable) NSString *selectedModel;
@property (nonatomic, copy) void (^selectionHandler)(NSString *model);
@property (nonatomic, copy) void (^manualEntryHandler)(void);
@end

NS_ASSUME_NONNULL_END
