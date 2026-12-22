// SCForm — see SCForm.h.

#import "SCForm.h"

#import "SCLanguage.h"

#pragma mark - Rows

@implementation SCRow

+ (instancetype)title:(NSString *)title value:(NSString *)value action:(SCRowAction)action {
    SCRow *row = [self new];
    row.title = title;
    row.value = value;
    row.action = action;
    return row;
}

+ (instancetype)title:(NSString *)title value:(NSString *)value opens:(UIViewController * (^)(void))page from:(UIViewController *)from {
    __weak UIViewController *weakFrom = from;
    SCRow *row = [self title:title value:value action:^(UIView *source) {
        UIViewController *next = page();
        if (next) [weakFrom.navigationController pushViewController:next animated:YES];
    }];
    row.leads = YES;
    return row;
}

+ (instancetype)button:(NSString *)title action:(SCRowAction)action {
    SCRow *row = [self title:title value:nil action:action];
    row.buttonLike = YES;
    return row;
}

+ (instancetype)title:(NSString *)title on:(BOOL)on toggled:(void (^)(BOOL))toggled {
    SCRow *row = [self title:title value:nil action:nil];
    row.on = on;
    row.toggled = toggled;
    return row;
}

+ (instancetype)title:(NSString *)title number:(double)number from:(double)minimum to:(double)maximum step:(double)step
                 text:(NSString * (^)(double))text slid:(void (^)(double, BOOL))slid {
    SCRow *row = [self title:title value:nil action:nil];
    row.number = number;
    row.minimum = row.typedMinimum = minimum;
    row.maximum = row.typedMaximum = maximum;
    row.step = step;
    row.text = text;
    row.slid = slid;
    return row;
}

+ (instancetype)view:(UIView *)view height:(CGFloat)height {
    SCRow *row = [self new];
    row.view = view;
    row.viewHeight = height;
    return row;
}

@end

@implementation SCFormSection
+ (instancetype)header:(NSString *)header footer:(NSString *)footer rows:(NSArray<SCRow *> *)rows {
    SCFormSection *section = [self new];
    section.header = header;
    section.footer = footer;
    section.rows = rows;
    return section;
}
@end

#pragma mark - Cells

static UILabel *label(UIFontTextStyle style, UIColor *color) {
    UILabel *l = [UILabel new];
    l.font = [UIFont preferredFontForTextStyle:style];
    l.adjustsFontForContentSizeCategory = YES;
    l.textColor = color;
    l.numberOfLines = 0;
    return l;
}

static UIButton *iconButton(NSString *symbol, NSString *name) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
    button.accessibilityLabel = name;
    button.frame = CGRectMake(0, 0, 40, 40);
    return button;
}

static NSString *resetName(SCRow *row) { return row.resetName ?: [NSString stringWithFormat:SCText(@"恢复默认：%@", @"Reset %@ to default"), row.title ?: @""]; }

// Above and below what is in a cell. Numbers of our own, because the system's margins are not
// the same before and after the table is in a window, and the rows would differ in height.
static const CGFloat kValuePadding = 13, kSliderPadding = 12, kViewPadding = 14;

// The size of a label's text within `width`, in whole points.
static CGSize textSize(UILabel *label, CGFloat width) {
    if (label.hidden || width <= 0) return CGSizeZero;
    CGSize size = [label sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)];
    return CGSizeMake(MIN(ceil(size.width), width), ceil(size.height));
}

// A cell that is laid out by hand: a label that has wrapped tells Auto Layout the width it
// wrapped to, and stays that narrow when there is more room later.
@interface SCArrangedCell : UITableViewCell
// Puts everything into the cell as wide as it is, and returns the height that takes.
- (CGFloat)arrange;
@end

@implementation SCArrangedCell

- (CGFloat)arrange { return 0; }

- (void)layoutSubviews {
    [super layoutSubviews];
    [self arrange];
}

- (CGSize)systemLayoutSizeFittingSize:(CGSize)size withHorizontalFittingPriority:(UILayoutPriority)horizontal
              verticalFittingPriority:(UILayoutPriority)vertical {
    // How wide the content is depends on what stands at the right of it.
    self.bounds = CGRectMake(0, 0, size.width, MAX(self.bounds.size.height, 52));
    [self setNeedsLayout];
    [self layoutIfNeeded];
    return CGSizeMake(size.width, [self arrange]);
}

// From left to right, inside the margins, in whole points.
- (void)getLeft:(CGFloat *)left width:(CGFloat *)width {
    CGRect margins = self.contentView.layoutMarginsGuide.layoutFrame;
    *left = ceil(CGRectGetMinX(margins));
    *width = floor(CGRectGetMaxX(margins)) - *left;
}

@end

// Title and detail at the left, a value at the right, and what belongs to the row behind it.
@interface SCValueCell : SCArrangedCell
- (void)show:(SCRow *)row reset:(void (^)(void))reset;
@end

@implementation SCValueCell {
    UILabel *_title, *_detail, *_value;
    UIImageView *_symbol;
    SCRow *_row;
    void (^_reset)(void);
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if (!(self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) return nil;
    _symbol = [UIImageView new];
    _symbol.contentMode = UIViewContentModeCenter;
    _symbol.tintColor = [UIColor secondaryLabelColor];
    _title = label(UIFontTextStyleBody, [UIColor labelColor]);
    _detail = label(UIFontTextStyleFootnote, [UIColor secondaryLabelColor]);
    _value = label(UIFontTextStyleBody, [UIColor secondaryLabelColor]);
    _value.textAlignment = NSTextAlignmentRight;
    for (UIView *view in @[_symbol, _title, _detail, _value]) [self.contentView addSubview:view];
    return self;
}

- (CGFloat)arrange {
    CGFloat x, width, height = self.contentView.bounds.size.height;
    [self getLeft:&x width:&width];
    if (!_symbol.hidden) {
        _symbol.frame = CGRectMake(x, 0, 28, height);
        x += 38;
        width -= 38;
    }
    // The value takes what the title leaves, and half of the line in any case.
    CGFloat gap = _value.hidden ? 0 : 10, titleWidth = textSize(_title, CGFLOAT_MAX).width;
    CGFloat most = MAX(width - gap - titleWidth, floor(width / 2));
    CGSize value = textSize(_value, MIN(textSize(_value, CGFLOAT_MAX).width, most));
    CGFloat left = width - gap - value.width;
    CGFloat title = textSize(_title, left).height, detail = textSize(_detail, left).height;
    CGFloat texts = title + (detail > 0 ? 2 + detail : 0);
    CGFloat y = round((height - texts) / 2);
    _title.frame = CGRectMake(x, y, left, title);
    _detail.frame = CGRectMake(x, y + title + 2, left, detail);
    _value.frame = CGRectMake(x + width - value.width, round((height - value.height) / 2), value.width, value.height);
    return MAX(MAX(texts, value.height), 26) + 2 * kValuePadding;
}

- (void)show:(SCRow *)row reset:(void (^)(void))reset {
    _row = row;
    _reset = reset;
    _title.text = row.title;
    _title.textColor = row.destructive ? [UIColor systemRedColor] : row.buttonLike ? self.tintColor
                     : row.dimmed ? [UIColor secondaryLabelColor] : [UIColor labelColor];
    _detail.text = row.detail;
    _detail.hidden = row.detail.length == 0;
    _value.text = row.value;
    _value.hidden = row.value.length == 0;
    _value.textColor = row.dimmed || row.placeholder ? [UIColor tertiaryLabelColor] : row.changed ? self.tintColor : [UIColor secondaryLabelColor];
    _symbol.image = row.symbol ? [UIImage systemImageNamed:row.symbol] : nil;
    _symbol.hidden = row.symbol == nil;
    self.accessibilityIdentifier = row.identifier;
    self.selectionStyle = row.action ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;

    // At the very right: the way back to the default, the gear, a switch.
    NSMutableArray<UIView *> *extras = [NSMutableArray array];
    self.accessibilityTraits = row.checked ? UIAccessibilityTraitSelected : UIAccessibilityTraitNone;
    if (row.checked && row.hasGear) [extras addObject:[[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark"]]];
    if (row.changed && row.reset) {
        UIButton *back = iconButton(@"arrow.counterclockwise", resetName(row));
        [back addTarget:self action:@selector(resetTapped) forControlEvents:UIControlEventTouchUpInside];
        [extras addObject:back];
    }
    if (row.hasGear) {
        UIButton *gear = iconButton(@"gearshape", [NSString stringWithFormat:SCText(@"设置：%@", @"Settings of %@"), row.title ?: @""]);
        gear.accessibilityIdentifier = row.identifier ? [row.identifier stringByAppendingString:@".gear"] : nil;
        gear.enabled = row.gearMenu || row.gearAction;
        if (row.gearMenu) {
            gear.menu = row.gearMenu;
            gear.showsMenuAsPrimaryAction = YES;
        } else {
            [gear addTarget:self action:@selector(gearTapped:) forControlEvents:UIControlEventTouchUpInside];
        }
        [extras addObject:gear];
    }
    if (row.toggled) {
        UISwitch *toggle = [UISwitch new];
        toggle.on = row.on;
        toggle.enabled = !row.dimmed;
        toggle.accessibilityLabel = row.title;
        [toggle addTarget:self action:@selector(toggled:) forControlEvents:UIControlEventValueChanged];
        [extras addObject:toggle];
    }
    [self setNeedsLayout];
    self.accessoryView = nil;
    self.accessoryType = UITableViewCellAccessoryNone;
    if (extras.count) {
        UIView *box = [UIView new];
        CGFloat x = 0, tallest = 0;
        for (UIView *view in extras) tallest = MAX(tallest, view.bounds.size.height);
        for (UIView *view in extras) {
            CGSize size = view.bounds.size;
            view.frame = CGRectMake(x, (tallest - size.height) / 2, size.width, size.height);
            [box addSubview:view];
            x += size.width + (view == extras.lastObject ? 0 : 4);
        }
        box.frame = CGRectMake(0, 0, x, tallest);
        self.accessoryView = box;
    } else if (row.checked) {
        self.accessoryType = UITableViewCellAccessoryCheckmark;
    } else if (row.leads) {
        self.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
}

- (void)resetTapped { if (_reset) _reset(); }
- (void)gearTapped:(UIButton *)gear { if (_row.gearAction) _row.gearAction(gear); }
- (void)toggled:(UISwitch *)toggle { if (_row.toggled) _row.toggled(toggle.on); }

@end

// A number: its title and value on one line, the slider across the whole width below, with a
// step to either side for fine adjustment. A tap on the value types it in.
@interface SCSliderCell : SCArrangedCell
- (void)show:(SCRow *)row type:(void (^)(void))type reset:(void (^)(void))reset;
@end

@implementation SCSliderCell {
    UILabel *_title, *_detail;
    UIButton *_value, *_back, *_less, *_more;
    UISlider *_slider;
    SCRow *_row;
    void (^_type)(void), (^_reset)(void);
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if (!(self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    _title = label(UIFontTextStyleBody, [UIColor labelColor]);
    _detail = label(UIFontTextStyleFootnote, [UIColor secondaryLabelColor]);
    _value = [UIButton buttonWithType:UIButtonTypeSystem];
    [_value addTarget:self action:@selector(typeTapped) forControlEvents:UIControlEventTouchUpInside];
    _back = iconButton(@"arrow.counterclockwise", @"");
    [_back addTarget:self action:@selector(resetTapped) forControlEvents:UIControlEventTouchUpInside];
    _slider = [UISlider new];
    [_slider addTarget:self action:@selector(slid) forControlEvents:UIControlEventValueChanged];
    [_slider addTarget:self action:@selector(letGo) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    _less = iconButton(@"minus", @"");
    _more = iconButton(@"plus", @"");
    [_less addTarget:self action:@selector(less) forControlEvents:UIControlEventTouchUpInside];
    [_more addTarget:self action:@selector(more) forControlEvents:UIControlEventTouchUpInside];
    for (UIView *view in @[_title, _detail, _back, _value, _less, _slider, _more]) [self.contentView addSubview:view];
    return self;
}

- (CGFloat)arrange {
    CGFloat x, width, y = kSliderPadding;
    [self getLeft:&x width:&width];
    // The buttons are taller than the line they stand in, for the finger.
    CGFloat value = ceil([_value sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)].width), right = x + width - value;
    CGFloat end = _back.hidden ? right - 12 : right - 44;
    CGFloat title = textSize(_title, end - x).height, line = MAX(title, 26);
    _title.frame = CGRectMake(x, y + round((line - title) / 2), end - x, title);
    _value.frame = CGRectMake(right, y + line / 2 - 20, value, 40);
    _back.frame = CGRectMake(end, y + line / 2 - 20, 40, 40);
    y += line;
    CGFloat detail = textSize(_detail, width).height;
    _detail.frame = CGRectMake(x, y, width, detail);
    y += detail + 2;
    CGFloat slider = _slider.intrinsicContentSize.height;
    _less.frame = CGRectMake(x, y, 32, 36);
    _more.frame = CGRectMake(x + width - 32, y, 32, 36);
    _slider.frame = CGRectMake(x + 36, y + round((36 - slider) / 2), width - 72, slider);
    return y + 36 + kSliderPadding;
}

- (void)showNumber {
    NSString *text = _row.text ? _row.text(_row.number) : [NSString stringWithFormat:@"%g", _row.number];
    // Without an animation, or the number would flicker while the slider moves.
    [UIView performWithoutAnimation:^{
        [self->_value setTitle:text forState:UIControlStateNormal];
        [self setNeedsLayout];
        [self layoutIfNeeded];
    }];
    _value.accessibilityLabel = [NSString stringWithFormat:SCText(@"%@：%@，点按输入数值", @"%@: %@, tap to type a number"), _row.title, text];
    _slider.accessibilityValue = text;
}

- (void)show:(SCRow *)row type:(void (^)(void))type reset:(void (^)(void))reset {
    _row = row;
    _type = type;
    _reset = reset;
    _title.text = row.title;
    _detail.text = row.detail;
    _detail.hidden = row.detail.length == 0;
    _back.hidden = !(row.changed && row.reset);
    _slider.minimumValue = (float)row.minimum;
    _slider.maximumValue = (float)row.maximum;
    _slider.value = (float)row.number;
    _slider.accessibilityLabel = row.title;
    _slider.accessibilityIdentifier = row.identifier;
    _less.accessibilityLabel = [NSString stringWithFormat:SCText(@"%@：减少一点", @"%@: a little less"), row.title];
    _more.accessibilityLabel = [NSString stringWithFormat:SCText(@"%@：增加一点", @"%@: a little more"), row.title];
    _back.accessibilityLabel = resetName(row);
    _value.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:_title.font.pointSize weight:UIFontWeightMedium];
    [self showNumber];
}

// Moves to the step next to `number`.
- (void)take:(double)number {
    if (_row.step > 0) number = _row.minimum + round((number - _row.minimum) / _row.step) * _row.step;
    number = MIN(MAX(number, _row.typedMinimum), _row.typedMaximum);
    number = round(number * 1e6) / 1e6;
    if (number == _row.number) return;
    _row.number = number;
    [self showNumber];
    if (_row.slid) _row.slid(number, NO);
}

// The number stays as it is, on a step or not: a default need not be on one.
- (void)letGo {
    _slider.value = (float)_row.number;
    if (_row.slid) _row.slid(_row.number, YES);
}

- (void)slid {
    [self take:_slider.value];
    if (!_slider.isTracking) [self letGo];      // VoiceOver moved it
}
- (void)less { [self take:_row.number - _row.step]; [self letGo]; }
- (void)more { [self take:_row.number + _row.step]; [self letGo]; }
- (void)typeTapped { if (_type) _type(); }
- (void)resetTapped { if (_reset) _reset(); }

@end

// Holds a view of the page's own.
@interface SCViewCell : UITableViewCell
- (void)show:(SCRow *)row;
@end

@implementation SCViewCell {
    UIView *_shown;
    NSLayoutConstraint *_height;    // of the cell: one on the view would stay with it when the page is loaded again
}
- (void)show:(SCRow *)row {
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    if (!_height) {
        _height = [self.contentView.heightAnchor constraintEqualToConstant:0];
        _height.priority = UILayoutPriorityRequired - 1;
        _height.active = YES;
    }
    _height.constant = row.viewHeight + 2 * kViewPadding;
    if (_shown.superview == self.contentView) [_shown removeFromSuperview];
    _shown = row.view;
    if (!_shown) return;
    _shown.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:_shown];
    UILayoutGuide *margins = self.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_shown.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [_shown.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [_shown.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kViewPadding],
        [_shown.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kViewPadding],
    ]];
}
@end

#pragma mark - The page

// The first header is higher than the others.
static NSString *nameOfText(NSInteger section, NSString *text) { return [NSString stringWithFormat:@"%ld: %@", (long)section, text]; }

@implementation SCFormController {
    NSArray<SCFormSection *> *_sections;
    NSMutableDictionary<NSString *, NSNumber *> *_heights;      // of every row, header and footer that has been shown
}

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    _heights = [NSMutableDictionary dictionary];
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
}

// Not in viewWillAppear: the page has its size and its margins only now.
- (void)viewIsAppearing:(BOOL)animated {
    [super viewIsAppearing:animated];
    [self reload];
}

- (NSArray<SCFormSection *> *)buildSections { return @[]; }

- (void)reload {
    _sections = [self buildSections];
    // No animation: rows come and go with the values, and a slide of the whole table would
    // hide which one was changed.
    [UIView performWithoutAnimation:^{
        [self.tableView reloadData];
        [self.tableView layoutIfNeeded];
    }];
}

- (SCRow *)rowAt:(NSIndexPath *)indexPath { return _sections[(NSUInteger)indexPath.section].rows[(NSUInteger)indexPath.row]; }

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return (NSInteger)_sections.count; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)_sections[(NSUInteger)section].rows.count; }
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section { return _sections[(NSUInteger)section].header; }
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section { return _sections[(NSUInteger)section].footer; }

- (void)tableView:(UITableView *)tableView willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section {
    _heights[nameOfText(section, _sections[(NSUInteger)section].header)] = @(view.bounds.size.height);
    // As it is written, without the capitals of older systems.
    if (![view isKindOfClass:[UITableViewHeaderFooterView class]]) return;
    UITableViewHeaderFooterView *header = (UITableViewHeaderFooterView *)view;
    if ([header.contentConfiguration isKindOfClass:[UIListContentConfiguration class]]) return;
    header.textLabel.text = _sections[(NSUInteger)section].header;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    SCRow *row = [self rowAt:indexPath];
    __weak SCFormController *weakSelf = self;
    void (^reset)(void) = row.reset ? ^{ row.reset(); [weakSelf reload]; } : nil;
    if (row.view) {
        SCViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"view"] ?: [[SCViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"view"];
        [cell show:row];
        return cell;
    }
    if (row.slid) {
        SCSliderCell *cell = [tableView dequeueReusableCellWithIdentifier:@"slider"] ?: [[SCSliderCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"slider"];
        [cell show:row type:^{ [weakSelf typeNumberOf:row]; } reset:reset];
        return cell;
    }
    SCValueCell *cell = [tableView dequeueReusableCellWithIdentifier:@"value"] ?: [[SCValueCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"value"];
    [cell show:row reset:reset];
    return cell;
}

// Every change loads the page again. If the rows above the ones in sight were guessed at anew
// each time, the page would jump.
- (NSString *)nameAt:(NSIndexPath *)indexPath {
    SCRow *row = [self rowAt:indexPath];
    return row.identifier ?: [NSString stringWithFormat:@"%@ %@", _sections[(NSUInteger)indexPath.section].header, row.title];
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
    _heights[[self nameAt:indexPath]] = @(cell.bounds.size.height);
}

- (CGFloat)tableView:(UITableView *)tableView estimatedHeightForRowAtIndexPath:(NSIndexPath *)indexPath {
    return MAX(_heights[[self nameAt:indexPath]].doubleValue, 52);
}

- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section {
    _heights[nameOfText(section, _sections[(NSUInteger)section].footer)] = @(view.bounds.size.height);
}

- (CGFloat)estimateOf:(NSString *)text in:(NSInteger)section {
    NSNumber *known = text ? _heights[nameOfText(section, text)] : nil;
    return known ? known.doubleValue : UITableViewAutomaticDimension;
}

- (CGFloat)tableView:(UITableView *)tableView estimatedHeightForHeaderInSection:(NSInteger)section { return [self estimateOf:_sections[(NSUInteger)section].header in:section]; }
- (CGFloat)tableView:(UITableView *)tableView estimatedHeightForFooterInSection:(NSInteger)section { return [self estimateOf:_sections[(NSUInteger)section].footer in:section]; }

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)indexPath { return [self rowAt:indexPath].action != nil; }

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    SCRow *row = [self rowAt:indexPath];
    if (row.action) row.action([tableView cellForRowAtIndexPath:indexPath] ?: tableView);
}

- (void)typeNumberOf:(SCRow *)row {
    NSString *(^plain)(double) = ^(double n) { return [NSString stringWithFormat:@"%.10g", n]; };
    __weak SCFormController *weakSelf = self;
    [self ask:row.title ?: @"" message:[NSString stringWithFormat:SCText(@"%@ 到 %@", @"%@ to %@"), plain(row.typedMinimum), plain(row.typedMaximum)]
         text:plain(row.number) numeric:YES done:^(NSString *text) {
        NSScanner *scanner = [NSScanner scannerWithString:[text stringByReplacingOccurrencesOfString:@"," withString:@"."]];
        double number = 0;
        if (![scanner scanDouble:&number] || !scanner.isAtEnd || !isfinite(number)) {
            [weakSelf alert:SCText(@"这不是一个数字", @"This Is Not a Number") message:text];
            return;
        }
        // Taken as typed: the steps are the slider's.
        row.slid(round(MIN(MAX(number, row.typedMinimum), row.typedMaximum) * 1e6) / 1e6, YES);
        [weakSelf reload];
    }];
}

#pragma mark Dialogs

- (void)push:(UIViewController *)page { [self.navigationController pushViewController:page animated:YES]; }

- (void)willType {}
- (void)didType {}

- (void)alert:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:SCText(@"好", @"OK") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirm:(NSString *)title message:(NSString *)message action:(NSString *)action destructive:(BOOL)destructive then:(void (^)(void))then {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:SCText(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:action style:destructive ? UIAlertActionStyleDestructive : UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) { then(); }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)ask:(NSString *)title message:(NSString *)message text:(NSString *)text numeric:(BOOL)numeric done:(void (^)(NSString *))done {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    __weak UIAlertController *weakAlert = alert;
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = text;
        field.clearButtonMode = UITextFieldViewModeAlways;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        if (numeric) field.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:SCText(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) { [self didType]; }]];
    [alert addAction:[UIAlertAction actionWithTitle:SCText(@"好", @"OK") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self didType];
        done(weakAlert.textFields.firstObject.text ?: @"");
    }]];
    [self willType];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
