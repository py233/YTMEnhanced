#import "YTMUModelPickerController.h"
#import "../Headers/Localization.h"

typedef NS_ENUM(NSInteger, YTMUModelPickerSection) {
    YTMUModelPickerSectionManual,
    YTMUModelPickerSectionUnavailable,
    YTMUModelPickerSectionModels,
};

@interface YTMUModelPickerController ()
@property (nonatomic, copy) NSArray<NSNumber *> *sections;
@property (nonatomic, copy, nullable) NSString *unavailableModel;
@property (nonatomic) BOOL scrolledToSelection;
@end

@implementation YTMUModelPickerController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.unavailableModel = [self.list unavailableSelection:self.selectedModel];
    NSMutableArray *sections = [NSMutableArray arrayWithObject:@(YTMUModelPickerSectionManual)];
    if (self.unavailableModel) [sections addObject:@(YTMUModelPickerSectionUnavailable)];
    [sections addObject:@(YTMUModelPickerSectionModels)];
    self.sections = sections;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (self.scrolledToSelection) return;
    self.scrolledToSelection = YES;
    // The long lists are the reason for this screen: open on the checked
    // model rather than at the top.
    NSUInteger row = [self.list.identifiers indexOfObject:self.selectedModel ?: @""];
    NSUInteger section = [self.sections indexOfObject:@(YTMUModelPickerSectionModels)];
    if (row == NSNotFound || section == NSNotFound) return;
    [self.tableView layoutIfNeeded];
    [self.tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)row inSection:(NSInteger)section]
                          atScrollPosition:UITableViewScrollPositionMiddle animated:NO];
}

- (YTMUModelPickerSection)kindOfSection:(NSInteger)section {
    return (YTMUModelPickerSection)[self.sections[(NSUInteger)section] integerValue];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return (NSInteger)self.sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch ([self kindOfSection:section]) {
        case YTMUModelPickerSectionManual: return 1;
        case YTMUModelPickerSectionUnavailable: return 1;
        case YTMUModelPickerSectionModels: return (NSInteger)self.list.models.count;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch ([self kindOfSection:section]) {
        case YTMUModelPickerSectionManual: return nil;
        case YTMUModelPickerSectionUnavailable: return LOC(@"MODEL_LIST_CURRENT_HEADER");
        case YTMUModelPickerSectionModels: return LOC(@"MODEL_LIST_AVAILABLE_HEADER");
    }
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    switch ([self kindOfSection:section]) {
        case YTMUModelPickerSectionManual: return nil;
        case YTMUModelPickerSectionUnavailable: return LOC(@"MODEL_LIST_CURRENT_UNAVAILABLE");
        case YTMUModelPickerSectionModels: return [self.list footerText];
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    YTMUModelPickerSection kind = [self kindOfSection:indexPath.section];
    if (kind == YTMUModelPickerSectionManual) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manualCell"];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"manualCell"];
        cell.textLabel.text = LOC(@"TRANSLATION_MODEL_ENTER_MANUALLY");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.imageView.image = [UIImage systemImageNamed:@"keyboard"];
        cell.imageView.tintColor = [UIColor systemBlueColor];
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"modelCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"modelCell"];
        cell.textLabel.adjustsFontSizeToFitWidth = YES;
        cell.textLabel.minimumScaleFactor = 0.7;
        cell.detailTextLabel.font = [UIFont monospacedDigitSystemFontOfSize:[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline].pointSize weight:UIFontWeightRegular];
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    }
    if (kind == YTMUModelPickerSectionUnavailable) {
        cell.textLabel.text = self.unavailableModel;
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        cell.detailTextLabel.text = nil;
        cell.accessoryType = UITableViewCellAccessoryCheckmark;
        return cell;
    }
    YTMULLMModelOption *option = self.list.models[(NSUInteger)indexPath.row];
    cell.textLabel.text = option.identifier;
    cell.textLabel.textColor = [UIColor labelColor];
    cell.detailTextLabel.text = [option priceLabel];
    cell.accessoryType = [option.identifier isEqualToString:self.selectedModel ?: @""] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    switch ([self kindOfSection:indexPath.section]) {
        case YTMUModelPickerSectionManual: {
            // The entry alert belongs to the settings screen: show it once
            // this screen is gone.
            void (^handler)(void) = self.manualEntryHandler;
            [CATransaction begin];
            [CATransaction setCompletionBlock:^{ if (handler) handler(); }];
            [self.navigationController popViewControllerAnimated:YES];
            [CATransaction commit];
            return;
        }
        case YTMUModelPickerSectionUnavailable:
            // Keeping it is a choice too: nothing to write.
            [self.navigationController popViewControllerAnimated:YES];
            return;
        case YTMUModelPickerSectionModels: {
            NSString *model = self.list.models[(NSUInteger)indexPath.row].identifier;
            if (self.selectionHandler) self.selectionHandler(model);
            [self.navigationController popViewControllerAnimated:YES];
            return;
        }
    }
}

@end
