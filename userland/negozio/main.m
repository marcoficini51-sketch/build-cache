// Negozio: an app store for iOS on OneiOS. Browses AltStore-format catalogs and installs their
// unencrypted IPAs through idroid-installd. It has no part of Apple's store or account.
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <sys/stat.h>
#import "Core.h"

@interface LSApplicationProxy : NSObject
+ (instancetype)applicationProxyForIdentifier:(NSString *)ident;
@property(readonly) NSURL *bundleURL;
@end
@interface LSApplicationWorkspace : NSObject
+ (instancetype)defaultWorkspace;
- (BOOL)applicationIsInstalled:(NSString *)ident;
- (BOOL)openApplicationWithBundleID:(NSString *)ident;
@end

static NSString *const kSourcesKey = @"sources";
static NSArray *defaultSources(void) {
  // The authors' own catalogs first (the first one wins): the community one lists older versions of some.
  return @[@"https://apps.altstore.io", @"https://ish.app/altstore.json", @"https://alt.getutm.app",
           @"https://provenance-emu.com/apps.json", @"https://altstore.oatmealdome.me",
           @"https://xitrix.github.io/iTorrent/AltStore.json", @"https://community-apps.sidestore.io/sidecommunity.json"];
}
static NSArray<NSString *> *sources(void) {
  return [NSUserDefaults.standardUserDefaults stringArrayForKey:kSourcesKey] ?: defaultSources();
}
// Installers that need a computer or Apple's developer services, and jailbreak tools for real iPhones: of no use here.
static BOOL hidden(NSDictionary *app) {
  NSString *i = [app[@"id"] lowercaseString];
  return [i hasPrefix:@"com.rileytestut.altstore"] || [i hasPrefix:@"com.sidestore."] ||
         [@[@"unc0ver", @"xpatcher", @"provenance alpha"] containsObject:[app[@"name"] lowercaseString]];
}

static NSString *bundlePath(NSString *ident) {
  LSApplicationWorkspace *ws = [NSClassFromString(@"LSApplicationWorkspace") defaultWorkspace];
  if (![ws applicationIsInstalled:ident]) return nil;
  return [[NSClassFromString(@"LSApplicationProxy") applicationProxyForIdentifier:ident] bundleURL].path;
}
static ino_t bundleInode(NSString *ident) {
  struct stat st;
  NSString *p = bundlePath(ident);
  return p && stat(p.fileSystemRepresentation, &st) == 0 ? st.st_ino : 0;
}
static NSString *installedVersion(NSString *ident) {
  NSString *p = bundlePath(ident);
  NSData *d = p ? [NSData dataWithContentsOfFile:[p stringByAppendingPathComponent:@"Info.plist"]] : nil;
  NSDictionary *info = d ? [NSPropertyListSerialization propertyListWithData:d options:0 format:NULL error:nil] : nil;
  return p ? ([info[@"CFBundleShortVersionString"] description] ?: @"?") : nil;
}

#pragma mark - Store: catalogs, downloads, installs

static NSString *const kChanged = @"NegozioChanged";
@interface Store : NSObject
@property NSArray<NSDictionary *> *apps;
@property NSMutableDictionary<NSString *, NSString *> *status;      // id -> what is going on
@property NSMutableDictionary<NSString *, NSURLSessionTask *> *tasks;  // id -> download
@property NSMutableDictionary<NSString *, NSString *> *installed;   // id -> version
@property NSArray<NSString *> *failedSources;
@property NSCache *icons;
@end
@implementation Store
+ (Store *)shared {
  static Store *s; static dispatch_once_t once;
  dispatch_once(&once, ^{ s = [Store new]; });
  return s;
}
- (instancetype)init {
  self = [super init];
  _apps = @[]; _failedSources = @[];
  _status = [NSMutableDictionary dictionary]; _tasks = [NSMutableDictionary dictionary];
  _installed = [NSMutableDictionary dictionary]; _icons = [NSCache new];
  return self;
}
- (void)changed { [NSNotificationCenter.defaultCenter postNotificationName:kChanged object:nil]; }

- (void)refreshInstalled {
  [_installed removeAllObjects];
  for (NSDictionary *a in _apps) { NSString *v = installedVersion(a[@"id"]); if (v) _installed[a[@"id"]] = v; }
}

- (void)reload:(void (^)(void))done {
  NSArray *urls = sources();
  NSMutableDictionary *got = [NSMutableDictionary dictionary];
  NSMutableArray *failed = [NSMutableArray array];
  dispatch_group_t g = dispatch_group_create();
  for (NSString *u in urls) {
    dispatch_group_enter(g);
    NSURLRequest *r = [NSURLRequest requestWithURL:[NSURL URLWithString:u] cachePolicy:NSURLRequestUseProtocolCachePolicy timeoutInterval:20];
    [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
      NSArray *apps = parseSource(d, NULL);
      dispatch_async(dispatch_get_main_queue(), ^{
        if (apps) got[u] = apps; else [failed addObject:u];
        dispatch_group_leave(g);
      });
    }] resume];
  }
  dispatch_group_notify(g, dispatch_get_main_queue(), ^{
    NSMutableDictionary *byId = [NSMutableDictionary dictionary];
    for (NSString *u in urls)
      for (NSDictionary *a in got[u]) if (!byId[a[@"id"]] && !hidden(a)) byId[a[@"id"]] = a;  // first source wins
    if (byId.count || !failed.count)
      self.apps = [byId.allValues sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES selector:@selector(localizedCaseInsensitiveCompare:)]]];
    self.failedSources = failed;
    [self refreshInstalled];
    [self changed];
    if (done) done();
  });
}

- (void)fail:(NSString *)ident name:(NSString *)name why:(NSString *)why {
  [_status removeObjectForKey:ident]; [_tasks removeObjectForKey:ident];
  [self changed];
  UIAlertController *a = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%@ non è stata installata", name]
                                                             message:why preferredStyle:UIAlertControllerStyleAlert];
  [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
  UIWindowScene *sc = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
  UIViewController *top = sc.windows.firstObject.rootViewController;
  while (top.presentedViewController) top = top.presentedViewController;
  [top presentViewController:a animated:YES completion:nil];
}

// shortcut: a download stops when iOS suspends the app; a background NSURLSession once that proves a problem.
- (void)get:(NSDictionary *)app {
  NSString *ident = app[@"id"];
  if (_status[ident]) return;
  uint64_t space = [[NSFileManager.defaultManager attributesOfFileSystemForPath:NSHomeDirectory() error:nil][NSFileSystemFreeSize] unsignedLongLongValue];
  if (space && space < [app[@"size"] unsignedLongLongValue] * 4 + (200ull << 20)) {
    [self fail:ident name:app[@"name"] why:@"Non c'è abbastanza spazio libero."];
    return;
  }
  _status[ident] = @"Scarico…";
  NSURLSessionDownloadTask *t = [NSURLSession.sharedSession downloadTaskWithURL:[NSURL URLWithString:app[@"url"]]
      completionHandler:^(NSURL *file, NSURLResponse *r, NSError *e) {
    NSInteger code = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 200;
    NSString *why = e ? (e.code == NSURLErrorCancelled ? @"" : e.localizedDescription)
                      : code != 200 ? [NSString stringWithFormat:@"Il sito ha risposto con l'errore %ld.", (long)code] : nil;
    if (!why && [app[@"sha256"] length] && ![sha256Of(file.path) isEqual:app[@"sha256"]])
      why = @"Il file scaricato è diverso da quello dichiarato dal catalogo.";
    [self hand:why ? nil : file.path app:app why:why];
  }];
  _tasks[ident] = t;
  [t resume];
  [self changed];
}

- (void)cancel:(NSString *)ident { [_tasks[ident] cancel]; }

// On a background queue, while the downloaded file still exists.
- (void)hand:(NSString *)file app:(NSDictionary *)app why:(NSString *)why {
  NSString *ident = app[@"id"];
  __block ino_t before = 0;
  dispatch_sync(dispatch_get_main_queue(), ^{
    before = bundleInode(ident);
    [self.tasks removeObjectForKey:ident];
    if (!why) { self.status[ident] = @"Installo…"; [self changed]; }
  });
  if (!why) why = queueIPA(file, kInbox);
  dispatch_async(dispatch_get_main_queue(), ^{
    if (!why) [self wait:app before:before left:90];
    else if (why.length) [self fail:ident name:app[@"name"] why:why];
    else { [self.status removeObjectForKey:ident]; [self changed]; }  // cancelled
  });
}

// The installer's receipts are for Android's jobs only: a new bundle on disk is the proof here.
- (void)wait:(NSDictionary *)app before:(ino_t)before left:(int)left {
  NSString *ident = app[@"id"];
  ino_t now = bundleInode(ident);
  if (now && now != before) {
    [_status removeObjectForKey:ident];
    _installed[ident] = installedVersion(ident);
    [self changed];
  } else if (left == 0) {
    [self fail:ident name:app[@"name"] why:@"L'installatore non ha confermato entro 3 minuti. Se compare un suo avviso, spiega il motivo."];
  } else {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self wait:app before:before left:left - 1]; });
  }
}

- (void)image:(NSString *)url into:(void (^)(UIImage *))set {
  UIImage *have = [_icons objectForKey:url];
  if (have || !url.length) { set(have); return; }
  NSURL *u = [NSURL URLWithString:url];
  if (!u) return;
  [[NSURLSession.sharedSession dataTaskWithURL:u completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
    UIImage *i = d ? [UIImage imageWithData:d] : nil;
    if (!i) return;
    [self.icons setObject:i forKey:url];
    dispatch_async(dispatch_get_main_queue(), ^{ set(i); });
  }] resume];
}
@end

#pragma mark - Views

// The one button of an app: Ottieni, Aggiorna, Apri, or what is going on (a tap cancels a download).
static UIButton *actionButton(NSDictionary *app) {
  Store *s = Store.shared;
  NSString *ident = app[@"id"], *st = s.status[ident], *have = s.installed[ident];
  BOOL newer = have && [app[@"version"] length] && [app[@"version"] compare:have options:NSNumericSearch] == NSOrderedDescending;
  UIButtonConfiguration *c = UIButtonConfiguration.grayButtonConfiguration;
  c.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  c.title = st ? st : newer ? @"Aggiorna" : have ? @"Apri" : @"Ottieni";
  if (st) c.showsActivityIndicator = YES;
  UIButton *b = [UIButton buttonWithConfiguration:c primaryAction:[UIAction actionWithHandler:^(UIAction *_) {
    if (st) [s cancel:ident];
    else if (have && !newer) [[NSClassFromString(@"LSApplicationWorkspace") defaultWorkspace] openApplicationWithBundleID:ident];
    else [s get:app];
  }]];
  if (st) b.accessibilityLabel = [NSString stringWithFormat:@"%@ %@", app[@"name"], st];
  [b sizeToFit];
  return b;
}

@interface Detail : UIViewController
@property NSDictionary *app;
@end
@implementation Detail { UIStackView *_head; UIProgressView *_bar; }
- (void)viewDidLoad {
  [super viewDidLoad];
  self.title = _app[@"name"];
  self.view.backgroundColor = UIColor.systemBackgroundColor;
  self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
  UIImageView *icon = [UIImageView new];
  icon.layer.cornerRadius = 20; icon.clipsToBounds = YES; icon.backgroundColor = UIColor.secondarySystemBackgroundColor;
  [icon.widthAnchor constraintEqualToConstant:88].active = YES;
  [icon.heightAnchor constraintEqualToConstant:88].active = YES;
  [Store.shared image:_app[@"icon"] into:^(UIImage *i) { icon.image = i; }];
  UILabel *name = [UILabel new];
  name.numberOfLines = 0; name.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2]; name.text = _app[@"name"];
  UILabel *info = [UILabel new];
  info.numberOfLines = 0; info.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline]; info.textColor = UIColor.secondaryLabelColor;
  NSString *size = [_app[@"size"] longLongValue] ? [NSByteCountFormatter stringFromByteCount:[_app[@"size"] longLongValue] countStyle:NSByteCountFormatterCountStyleFile] : @"dimensione non indicata";
  info.text = [NSString stringWithFormat:@"%@\nVersione %@ · %@\nDa %@", _app[@"dev"], _app[@"version"], size, [NSURL URLWithString:_app[@"url"]].host];
  UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[name, info]];
  text.axis = UILayoutConstraintAxisVertical; text.spacing = 4;
  UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[icon, text]];
  top.spacing = 14; top.alignment = UIStackViewAlignmentTop;
  _head = [UIStackView new];
  _bar = [UIProgressView new];
  UIStackView *shots = [UIStackView new];
  shots.spacing = 10;
  for (NSString *u in _app[@"shots"]) {
    UIImageView *v = [UIImageView new];
    v.contentMode = UIViewContentModeScaleAspectFit; v.layer.cornerRadius = 12; v.clipsToBounds = YES;
    [v.heightAnchor constraintEqualToConstant:360].active = YES;
    [shots addArrangedSubview:v];
    [Store.shared image:u into:^(UIImage *i) {
      v.image = i;
      if (i.size.height > 0) [v.widthAnchor constraintEqualToConstant:360 * i.size.width / i.size.height].active = YES;
    }];
  }
  UIScrollView *side = [UIScrollView new];
  side.hidden = ![_app[@"shots"] count];
  [side.heightAnchor constraintEqualToConstant:360].active = YES;
  shots.translatesAutoresizingMaskIntoConstraints = NO;
  [side addSubview:shots];
  UILabel *desc = [UILabel new];
  desc.numberOfLines = 0; desc.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody]; desc.text = _app[@"desc"];
  UIStackView *all = [[UIStackView alloc] initWithArrangedSubviews:@[top, _head, _bar, side, desc]];
  all.axis = UILayoutConstraintAxisVertical; all.spacing = 18; all.translatesAutoresizingMaskIntoConstraints = NO;
  UIScrollView *sv = [[UIScrollView alloc] initWithFrame:self.view.bounds];
  sv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [self.view addSubview:sv]; [sv addSubview:all];
  UILayoutGuide *c = sv.contentLayoutGuide, *f = sv.frameLayoutGuide, *sc = side.contentLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [all.topAnchor constraintEqualToAnchor:c.topAnchor constant:16], [all.bottomAnchor constraintEqualToAnchor:c.bottomAnchor constant:-24],
    [all.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:20], [all.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-20],
    [all.widthAnchor constraintEqualToAnchor:f.widthAnchor constant:-40],
    [shots.topAnchor constraintEqualToAnchor:sc.topAnchor], [shots.bottomAnchor constraintEqualToAnchor:sc.bottomAnchor],
    [shots.leadingAnchor constraintEqualToAnchor:sc.leadingAnchor], [shots.trailingAnchor constraintEqualToAnchor:sc.trailingAnchor]]];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(update) name:kChanged object:nil];
  [self update];
}
- (void)update {
  for (UIView *v in _head.arrangedSubviews) [v removeFromSuperview];
  [_head addArrangedSubview:actionButton(_app)];
  NSURLSessionTask *t = Store.shared.tasks[_app[@"id"]];
  _bar.hidden = !t;
  _bar.observedProgress = t.progress;
}
@end

@interface List : UITableViewController <UISearchResultsUpdating, UIDocumentPickerDelegate>
@end
@implementation List { NSArray<NSDictionary *> *_shown; UISegmentedControl *_tabs; UILabel *_note; }
- (void)viewDidLoad {
  [super viewDidLoad];
  self.title = @"Negozio";
  self.navigationController.navigationBar.prefersLargeTitles = YES;
  self.tableView.rowHeight = 76;
  UISearchController *sc = [[UISearchController alloc] initWithSearchResultsController:nil];
  sc.searchResultsUpdater = self; sc.obscuresBackgroundDuringPresentation = NO;
  sc.searchBar.placeholder = @"Cerca app";
  self.navigationItem.searchController = sc; self.navigationItem.hidesSearchBarWhenScrolling = NO;
  _tabs = [[UISegmentedControl alloc] initWithItems:@[@"Tutte", @"Installate"]];
  _tabs.selectedSegmentIndex = 0;
  [_tabs addTarget:self action:@selector(update) forControlEvents:UIControlEventValueChanged];
  self.navigationItem.titleView = _tabs;
  __weak List *me = self;
  self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"] menu:[UIMenu menuWithChildren:@[
    [UIAction actionWithTitle:@"Installa un file IPA" image:[UIImage systemImageNamed:@"doc.badge.plus"] identifier:nil handler:^(UIAction *_) { [me pick]; }],
    [UIAction actionWithTitle:@"Aggiungi catalogo" image:[UIImage systemImageNamed:@"plus"] identifier:nil handler:^(UIAction *_) { [me addSource]; }],
    [UIAction actionWithTitle:@"Cataloghi predefiniti" image:[UIImage systemImageNamed:@"arrow.counterclockwise"] identifier:nil handler:^(UIAction *_) {
      [NSUserDefaults.standardUserDefaults removeObjectForKey:kSourcesKey]; [me load]; }]]]];
  self.navigationItem.rightBarButtonItem.accessibilityLabel = @"Altro";
  _note = [UILabel new];
  _note.numberOfLines = 0; _note.textAlignment = NSTextAlignmentCenter; _note.textColor = UIColor.secondaryLabelColor;
  self.tableView.backgroundView = _note;
  self.refreshControl = [UIRefreshControl new];
  [self.refreshControl addTarget:self action:@selector(load) forControlEvents:UIControlEventValueChanged];
  NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
  [nc addObserver:self selector:@selector(update) name:kChanged object:nil];
  [nc addObserver:self selector:@selector(back) name:UIApplicationWillEnterForegroundNotification object:nil];
  _note.text = @"Carico i cataloghi…";
  [self load];
}
- (void)load { [Store.shared reload:^{ [self.refreshControl endRefreshing]; }]; }
- (void)back { [Store.shared refreshInstalled]; [self update]; }
- (void)update {
  Store *s = Store.shared;
  NSString *q = self.navigationItem.searchController.searchBar.text;
  BOOL mine = _tabs.selectedSegmentIndex == 1;
  _shown = [s.apps filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *a, NSDictionary *_) {
    if (mine && !s.installed[a[@"id"]]) return NO;
    if (!q.length) return YES;
    for (NSString *k in @[@"name", @"dev", @"subtitle"]) if ([a[k] localizedStandardContainsString:q]) return YES;
    return NO;
  }]];
  _note.text = _shown.count ? @"" : !s.apps.count ? @"Nessun catalogo raggiungibile.\nControlla la rete e trascina in basso per riprovare."
      : mine && !q.length ? @"Le app installate da qui compaiono in questo elenco." : @"Nessuna app trovata.";
  [self.tableView reloadData];
}
- (void)updateSearchResultsForSearchController:(UISearchController *)c { [self update]; }
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { return _shown.count; }
- (NSString *)tableView:(UITableView *)t titleForFooterInSection:(NSInteger)s {
  NSUInteger n = Store.shared.failedSources.count;
  return n && _shown.count ? [NSString stringWithFormat:@"Cataloghi non raggiungibili: %lu", (unsigned long)n] : nil;
}
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)ip {
  UITableViewCell *c = [t dequeueReusableCellWithIdentifier:@"a"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"a"];
  NSDictionary *a = _shown[ip.row];
  UIListContentConfiguration *k = UIListContentConfiguration.subtitleCellConfiguration;
  k.text = a[@"name"];
  k.secondaryText = [a[@"subtitle"] length] ? a[@"subtitle"] : a[@"dev"];
  k.secondaryTextProperties.numberOfLines = 2; k.secondaryTextProperties.color = UIColor.secondaryLabelColor;
  k.imageProperties.maximumSize = CGSizeMake(54, 54); k.imageProperties.reservedLayoutSize = CGSizeMake(54, 54); k.imageProperties.cornerRadius = 12;
  k.image = [Store.shared.icons objectForKey:a[@"icon"]];
  c.contentConfiguration = k;
  c.accessoryView = actionButton(a);
  NSString *ident = a[@"id"];
  if (!k.image) [Store.shared image:a[@"icon"] into:^(UIImage *i) {
    NSUInteger row = [self->_shown indexOfObjectPassingTest:^BOOL(NSDictionary *o, NSUInteger _, BOOL *stop) { return [o[@"id"] isEqual:ident]; }];
    if (!i || row == NSNotFound) return;
    UITableViewCell *now = [t cellForRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:0]];
    UIListContentConfiguration *n = (UIListContentConfiguration *)[(id)now.contentConfiguration copy];
    if (n) { n.image = i; now.contentConfiguration = n; }
  }];
  return c;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)ip {
  [t deselectRowAtIndexPath:ip animated:YES];
  Detail *d = [Detail new];
  d.app = _shown[ip.row];
  [self.navigationController pushViewController:d animated:YES];
}
- (void)addSource {
  UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Aggiungi catalogo" message:@"Indirizzo https di un catalogo in formato AltStore. Aggiungi solo cataloghi di cui ti fidi."
                                                      preferredStyle:UIAlertControllerStyleAlert];
  [a addTextFieldWithConfigurationHandler:^(UITextField *f) { f.placeholder = @"https://"; f.keyboardType = UIKeyboardTypeURL; f.autocapitalizationType = UITextAutocapitalizationTypeNone; }];
  [a addAction:[UIAlertAction actionWithTitle:@"Annulla" style:UIAlertActionStyleCancel handler:nil]];
  [a addAction:[UIAlertAction actionWithTitle:@"Aggiungi" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
    NSString *u = [a.textFields[0].text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (![[NSURL URLWithString:u].scheme.lowercaseString isEqual:@"https"] || [sources() containsObject:u]) return;
    [NSUserDefaults.standardUserDefaults setObject:[sources() arrayByAddingObject:u] forKey:kSourcesKey];
    [self load];
  }]];
  [self presentViewController:a animated:YES completion:nil];
}
- (void)pick {
  UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[[UTType typeWithFilenameExtension:@"ipa"] ?: UTTypeData, UTTypeZIP] asCopy:YES];
  p.delegate = self;
  [self presentViewController:p animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)p didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
  NSString *file = urls.firstObject.path;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *why = queueIPA(file, kInbox);
    [NSFileManager.defaultManager removeItemAtPath:file error:nil];  // the picker's copy
    dispatch_async(dispatch_get_main_queue(), ^{
      UIAlertController *a = [UIAlertController alertControllerWithTitle:why ? @"Non installata" : @"Consegnata all'installatore"
          message:why ?: @"L'app comparirà nella schermata Home. Se non può essere installata, un avviso dirà perché." preferredStyle:UIAlertControllerStyleAlert];
      [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
      [self presentViewController:a animated:YES completion:nil];
    });
  });
}
@end

#pragma mark - App

@interface Scene : UIResponder <UIWindowSceneDelegate>
@property(nonatomic) UIWindow *window;
@end
@implementation Scene
- (void)scene:(UIScene *)s willConnectToSession:(UISceneSession *)ss options:(UISceneConnectionOptions *)o {
  _window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)s];
  _window.rootViewController = [[UINavigationController alloc] initWithRootViewController:[[List alloc] initWithStyle:UITableViewStylePlain]];
  [_window makeKeyAndVisible];
}
@end
@interface App : UIResponder <UIApplicationDelegate>
@end
@implementation App
@end
int main(int argc, char **argv) {
  @autoreleasepool { return UIApplicationMain(argc, argv, nil, @"App"); }
}
