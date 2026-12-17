//
//  DSHRootViewController.m
//  DSH
//

#import "DSHRootViewController.h"
#import "DSHAppDelegate.h"
#import "DSHHarness.h"
#import "DSHBootCoordinator.h"
#import "DSHLogViewController.h"
#import "DSHCapabilitiesViewController.h"
#import "DSHActivityViewController.h"
#import "DSHActivityLog.h"
#import "DSHTurnPresence.h"
#import "DSHRootUpgrader.h"
#import "DSHStartupMetrics.h"
#import "DSHStatusOverlayView.h"
#import "TerminalViewController.h"
#import "AppDelegate.h"
#import <WebKit/WebKit.h>

static NSString *const kDSHUserAgentSuffix = @" DSH-iOS/1.0";

@interface DSHRootViewController () <WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate>
@property (nonatomic) WKWebView *webView;
@property (nonatomic) DSHStatusOverlayView *overlay;
@property (nonatomic) UIView *controlBar;
@property (nonatomic) NSLayoutConstraint *controlBarHeight;
@property (nonatomic) UILabel *titleLabel;
@property (nonatomic) UIView *statusDot;
@property (nonatomic) UIButton *menuButton;
@property (nonatomic) UIButton *activityIndicatorButton;
@property (nonatomic) UIButton *terminalButton;
@property (nonatomic, nullable) TerminalViewController *terminalVC;
@property (nonatomic) uint16_t loadedPort;
@property (nonatomic) BOOL pageLoaded;
@property (nonatomic, strong, nullable) NSDate *tokenWaitStartedAt;
@property (nonatomic) uint16_t tokenWaitPort;
@property (nonatomic) NSUInteger pageLoadGeneration;
@property (nonatomic) NSMutableDictionary<NSValue *, NSURL *> *downloadDestinations;
@end

@implementation DSHRootViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorNamed:@"DSHBackground"] ?: UIColor.systemBackgroundColor;
    self.downloadDestinations = [NSMutableDictionary dictionary];

    [self buildWebView];
    [self buildControlBar];
    [self buildOverlay];

    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(harnessStateChanged:) name:DSHHarnessStateDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(logChanged:) name:DSHLogBufferDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(bootStateChanged:) name:DSHBootStateDidChangeNotification object:nil];
    [self observeActivity];
    [DSHTurnPresence.shared start];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(turnWasInterrupted:)
                                               name:DSHTurnWasInterruptedNotification object:nil];
    [self applyHarnessState];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

#pragma mark - Building the view

- (void)buildWebView {
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.allowsInlineMediaPlayback = YES;
    config.websiteDataStore = WKWebsiteDataStore.defaultDataStore;
    config.applicationNameForUserAgent = kDSHUserAgentSuffix;
    config.defaultWebpagePreferences.allowsContentJavaScript = YES;
    // 中文版：DSH 网页界面在没有显式语言设置时跟随浏览器语言。WKWebView 报告的是
    // App 自身的本地化语言，这里固定为简体中文；用户在 DSH 设置里手动选的语言仍然优先。
    NSString *zhLocale =
        @"(function(){try{var l=['zh-CN','zh','en'];"
        @"Object.defineProperty(navigator,'languages',{get:function(){return l.slice();},configurable:true});"
        @"Object.defineProperty(navigator,'language',{get:function(){return 'zh-CN';},configurable:true});"
        @"}catch(e){}})();";
    [config.userContentController addUserScript:[[WKUserScript alloc] initWithSource:zhLocale
                                                                       injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                                                    forMainFrameOnly:NO]];
    self.webView =[[WKWebView alloc] initWithFrame:CGRectZero configuration:config];
    self.webView.navigationDelegate = self;
    self.webView.UIDelegate = self;
    self.webView.allowsBackForwardNavigationGestures = NO;
    self.webView.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.webView.scrollView.bounces = NO;
    self.webView.opaque = NO;
    self.webView.backgroundColor = UIColor.clearColor;
    self.webView.scrollView.backgroundColor = UIColor.clearColor;
    self.webView.translatesAutoresizingMaskIntoConstraints = NO;
    self.webView.accessibilityIdentifier = @"dsh.webview";
#if DEBUG
    if (@available(iOS 16.4, *))
        self.webView.inspectable = YES;
#endif
    [self.view addSubview:self.webView];
}

- (void)buildControlBar {
    UIView *bar = [UIView new];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    bar.backgroundColor = UIColor.clearColor;
    bar.accessibilityIdentifier = @"dsh.controlbar";
    self.controlBar = bar;
    [self.view addSubview:bar];

    UIView *dot = [UIView new];
    dot.translatesAutoresizingMaskIntoConstraints = NO;
    dot.layer.cornerRadius = 4;
    dot.backgroundColor = UIColor.systemOrangeColor;
    dot.accessibilityIdentifier = @"dsh.statusdot";
    dot.isAccessibilityElement = YES;
    dot.accessibilityLabel = @"DSH 状态";
    self.statusDot = dot;

    UILabel *title = [UILabel new];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.text = @"DSH";
    title.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightSemibold];
    title.textColor = UIColor.secondaryLabelColor;
    title.accessibilityIdentifier = @"dsh.title";
    self.titleLabel = title;

    // Mirrors iOS's own privacy indicator: something on the device was just
    // used, here is where to look. Hidden until it has something to say.
    UIButton *activity = [self barButtonWithSymbol:@"antenna.radiowaves.left.and.right"
                                            action:@selector(presentActivity)
                                        identifier:@"dsh.activityindicator"];
    activity.accessibilityLabel = @"最近使用的设备能力";
    activity.tintColor = UIColor.systemOrangeColor;
    activity.hidden = YES;
    self.activityIndicatorButton = activity;

    UIButton *terminal = [self barButtonWithSymbol:@"terminal" action:@selector(presentTerminal) identifier:@"dsh.terminal"];
    terminal.accessibilityLabel = @"终端";
    self.terminalButton = terminal;

    UIButton *menu = [self barButtonWithSymbol:@"ellipsis.circle" action:nil identifier:@"dsh.menu"];
    menu.accessibilityLabel = @"更多";
    menu.showsMenuAsPrimaryAction = YES;
    menu.menu = [self buildMenu];
    self.menuButton = menu;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[dot, title, [UIView new], activity, terminal, menu]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 8;
    [bar addSubview:stack];

    self.controlBarHeight = [bar.heightAnchor constraintEqualToConstant:32];
    [NSLayoutConstraint activateConstraints:@[
        [bar.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [bar.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [bar.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor],
        self.controlBarHeight,
        [stack.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:12],
        [stack.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-8],
        [stack.topAnchor constraintEqualToAnchor:bar.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor],
        [dot.widthAnchor constraintEqualToConstant:8],
        [dot.heightAnchor constraintEqualToConstant:8],

        [self.webView.topAnchor constraintEqualToAnchor:bar.bottomAnchor],
        [self.webView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.webView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        // Keep the harness composer above the software keyboard. WKWebView's
        // own viewport updates are not reliable across iOS releases when its
        // scroll view uses contentInsetAdjustmentNever; the keyboard layout
        // guide makes the native contract explicit and is a no-op for a
        // hardware keyboard.
        [self.webView.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor],
    ]];
}

- (UIButton *)barButtonWithSymbol:(NSString *)symbol action:(nullable SEL)action identifier:(NSString *)identifier {
    UIButtonConfiguration *conf = [UIButtonConfiguration plainButtonConfiguration];
    conf.image = [UIImage systemImageNamed:symbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightMedium]];
    conf.contentInsets = NSDirectionalEdgeInsetsMake(2, 6, 2, 6);
    conf.baseForegroundColor = UIColor.secondaryLabelColor;
    UIButton *button = [UIButton buttonWithConfiguration:conf primaryAction:nil];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.accessibilityIdentifier = identifier;
    if (action)
        [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (UIMenu *)buildMenu {
    __weak typeof(self) weakSelf = self;
    UIAction *reload = [UIAction actionWithTitle:@"重新加载" image:[UIImage systemImageNamed:@"arrow.clockwise"] identifier:@"dsh.reload" handler:^(UIAction *a) { [weakSelf reloadWebView]; }];
    UIAction *terminal = [UIAction actionWithTitle:@"终端" image:[UIImage systemImageNamed:@"terminal"] identifier:@"dsh.terminal.menu" handler:^(UIAction *a) { [weakSelf presentTerminal]; }];
    UIAction *capabilities = [UIAction actionWithTitle:@"设备能力" image:[UIImage systemImageNamed:@"switch.2"] identifier:@"dsh.capabilities" handler:^(UIAction *a) { [weakSelf presentCapabilities]; }];
    UIAction *activity = [UIAction actionWithTitle:@"活动记录" image:[UIImage systemImageNamed:@"list.bullet.rectangle"] identifier:@"dsh.activity" handler:^(UIAction *a) { [weakSelf presentActivity]; }];
    UIAction *log = [UIAction actionWithTitle:@"服务日志" image:[UIImage systemImageNamed:@"doc.text.magnifyingglass"] identifier:@"dsh.log" handler:^(UIAction *a) { [weakSelf presentLog]; }];
    UIAction *restart = [UIAction actionWithTitle:@"重启 DSH" image:[UIImage systemImageNamed:@"arrow.triangle.2.circlepath"] identifier:@"dsh.restart" handler:^(UIAction *a) { [weakSelf confirmRestart]; }];
    restart.attributes = UIMenuElementAttributesDestructive;
    UIAction *repair = [UIAction actionWithTitle:@"修复 Linux 环境" image:[UIImage systemImageNamed:@"wrench.and.screwdriver"] identifier:@"dsh.repair" handler:^(UIAction *a) { [weakSelf confirmRepair]; }];
    UIAction *safari = [UIAction actionWithTitle:@"在 Safari 中打开" image:[UIImage systemImageNamed:@"safari"] identifier:@"dsh.safari" handler:^(UIAction *a) {
        NSURL *url = DSHHarness.shared.entryURL ?: DSHHarness.shared.baseURL;
        if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    }];
    UIAction *keepAlive = [UIAction actionWithTitle:@"后台保持运行" image:[UIImage systemImageNamed:@"bolt.horizontal.circle"] identifier:@"dsh.keepalive" handler:^(UIAction *a) {
        BOOL on = !DSHKeepAliveIsEnabled();
        [NSUserDefaults.standardUserDefaults setBool:on forKey:DSHKeepAliveEnabledKey];
        DSHKeepAliveApplyPreference();
        if ([a.sender isKindOfClass:UIButton.class])
            ((UIButton *) a.sender).menu = [weakSelf buildMenu];
    }];
    keepAlive.state = DSHKeepAliveIsEnabled() ? UIMenuElementStateOn : UIMenuElementStateOff;
    keepAlive.discoverabilityTitle = @"切到后台时服务不中断（静音音频保活，会多耗电）";
    UIAction *about = [UIAction actionWithTitle:@"关于 DSH" image:[UIImage systemImageNamed:@"info.circle"] identifier:@"dsh.about" handler:^(UIAction *a) { [weakSelf presentAbout]; }];
    NSMutableArray<UIMenuElement *> *children = [NSMutableArray arrayWithObjects:reload, terminal, nil];
    [children addObjectsFromArray:@[capabilities, activity, log, [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[keepAlive, safari, restart, repair]], about]];
    return [UIMenu menuWithChildren:children];
}

- (void)buildOverlay {
    self.overlay = [[DSHStatusOverlayView alloc] initWithFrame:CGRectZero];
    self.overlay.translatesAutoresizingMaskIntoConstraints = NO;
    __weak typeof(self) weakSelf = self;
    self.overlay.retryHandler = ^{ [DSHHarness.shared restart]; };
    self.overlay.terminalHandler = ^{ [weakSelf presentTerminal]; };
    self.overlay.logHandler = ^{ [weakSelf presentLog]; };
    [self.view addSubview:self.overlay];
    [NSLayoutConstraint activateConstraints:@[
        [self.overlay.topAnchor constraintEqualToAnchor:self.controlBar.bottomAnchor],
        [self.overlay.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.overlay.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.overlay.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
}

#pragma mark - Harness state

- (void)harnessStateChanged:(NSNotification *)note {
    [self applyHarnessState];
}

- (void)bootStateChanged:(NSNotification *)note {
    [self applyHarnessState];
}

- (void)logChanged:(NSNotification *)note {
    [self.overlay setLogText:[DSHHarness.shared.log tail:12]];
}

- (void)applyHarnessState {
    DSHHarness *h = DSHHarness.shared;
    UIColor *dotColor;
    switch (h.state) {
        case DSHHarnessStateReady: dotColor = UIColor.systemGreenColor; break;
        case DSHHarnessStateFailed: dotColor = UIColor.systemRedColor; break;
        case DSHHarnessStateStopped: dotColor = UIColor.systemGrayColor; break;
        default: dotColor = UIColor.systemOrangeColor; break;
    }
    self.statusDot.backgroundColor = dotColor;
    self.statusDot.accessibilityValue = DSHHarnessStateName(h.state);
    self.titleLabel.text = h.port ? [NSString stringWithFormat:@"DSH · :%u", h.port] : @"DSH";

    // Before the guest is up, the boot coordinator owns the overlay.
    DSHBootCoordinator *boot = DSHBootCoordinator.shared;
    self.terminalButton.enabled = boot.phase == DSHBootPhaseReady;
    if (boot.phase != DSHBootPhaseReady) {
        if (boot.phase == DSHBootPhaseFailed) {
            [self.overlay showFailure:boot.statusMessage];
        } else {
            [self.overlay showStarting:boot.statusMessage];
            [self.overlay setDeterminateProgress:boot.progress
                                          detail:boot.progress >= 0
                                                 ? [NSString stringWithFormat:@"%.0f%% · 仅首次启动需要", boot.progress * 100]
                                                 : @"首次启动需要一点时间"];
        }
        return;
    }

    switch (h.state) {
        case DSHHarnessStateIdle:
        case DSHHarnessStateStarting:
            [self.overlay showStarting:@"正在启动 DeepSeek Harness…"];
            [self.overlay setProgressStartedAt:h.launchStartedAt ?: NSDate.date expected:h.expectedStartupDuration];
            break;
        case DSHHarnessStateRestarting:
            [self.overlay showStarting:@"正在重启 DSH…"];
            [self.overlay setProgressStartedAt:nil expected:0];
            self.pageLoaded = NO;
            break;
        case DSHHarnessStateReady:
            if (!self.pageLoaded || self.loadedPort != h.port)
                [self loadHarness];
            else
                [self.overlay hide];
            break;
        case DSHHarnessStateFailed:
            [self.overlay showFailure:h.lastError ?: @"DSH 无法启动。"];
            break;
        case DSHHarnessStateStopped:
            [self.overlay showFailure:@"DSH 已停止。"];
            break;
    }
}

- (void)loadHarness {
    NSURL *url = DSHHarness.shared.entryURL;
    if (url == nil) {
        // dsh 0.3 要先用启动时打印的 token 换取 Cookie，否则只会得到 unauthorized。
        // token 在服务就绪后才打印，先等一会儿；等不到（比如旧 Cookie 仍有效）再直接打开。
        if (DSHHarness.shared.baseURL == nil)
            return;
        if (self.tokenWaitStartedAt == nil || self.tokenWaitPort != DSHHarness.shared.port) {
            self.tokenWaitStartedAt = NSDate.date;
            self.tokenWaitPort = DSHHarness.shared.port;
        }
        if (-self.tokenWaitStartedAt.timeIntervalSinceNow < 15) {
            [self.overlay showStarting:@"正在登录 DSH…"];
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                typeof(self) self = weakSelf;
                if (self && !self.pageLoaded && DSHHarness.shared.state == DSHHarnessStateReady)
                    [self loadHarness];
            });
            return;
        }
        [DSHHarness.shared.log append:@"[dsh-ios] no launch token printed; opening without it"];
        url = DSHHarness.shared.baseURL;
    }
    self.tokenWaitStartedAt = nil;
    [self.overlay showStarting:@"正在加载界面…"];
    [self.overlay setProgressStartedAt:nil expected:0];
    self.loadedPort = DSHHarness.shared.port;
    self.pageLoaded = NO;
    self.pageLoadGeneration++;
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [self.webView loadRequest:req];
}

- (void)sceneDidBecomeActive {
    // After a suspension the page's websocket may be gone; the client
    // reconnects on its own, but a dead server needs a restart + reload.
    if (DSHHarness.shared.state == DSHHarnessStateReady && self.pageLoaded) {
        __weak typeof(self) weakSelf = self;
        [DSHHarness.shared verifyAliveWithCompletion:^(BOOL alive) {
            if (!alive) weakSelf.pageLoaded = NO;
        }];
    }
}

#pragma mark - Actions

- (void)reloadWebView {
    if (DSHHarness.shared.state == DSHHarnessStateReady)
        [self loadHarness];
    else
        [DSHHarness.shared start];
}

- (void)confirmRestart {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"重启 DSH？"
                                                                   message:@"正在进行的对话会被中断，会话记录会保留。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"重启" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        [DSHHarness.shared restart];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirmRepair {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"修复 Linux 环境？"
        message:@"下次启动时，DSH 会重新安装内置的 Linux 系统，并迁移你的会话、凭据和工作区。迁移成功前会保留当前系统。"
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"下次启动时修复" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        [DSHRootUpgrader.shared scheduleRepairOnNextLaunch];
        [DSHHarness.shared.log append:@"[dsh-ios] Linux environment repair scheduled for next launch"];
        UIAlertController *done = [UIAlertController alertControllerWithTitle:@"已安排修复"
            message:@"请关闭 DSH 后重新打开。新系统启动后会迁移你的数据。"
            preferredStyle:UIAlertControllerStyleAlert];
        [done addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:done animated:YES completion:nil];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)presentTerminal {
    // iSH's terminal offers to "install the built-in APK" on first use; our
    // guest ships with apk already, so skip that startup message.
    [NSUserDefaults.standardUserDefaults setInteger:1 forKey:@"Skip Startup Message"];
    if (self.terminalVC == nil) {
        UIStoryboard *sb = [UIStoryboard storyboardWithName:@"Terminal" bundle:nil];
        TerminalViewController *vc = [sb instantiateInitialViewController];
        vc.sceneSession = nil; // never let a shell exit tear down our scene
        vc.modalPresentationStyle = UIModalPresentationPageSheet;
        [vc startNewSession];
        self.terminalVC = vc;
    }
    if (self.terminalVC.presentingViewController != nil)
        return;
    [self presentViewController:self.terminalVC animated:YES completion:nil];
}

- (void)presentLog {
    DSHLogViewController *vc = [[DSHLogViewController alloc] initWithLog:DSHHarness.shared.log];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)presentCapabilities {
    DSHCapabilitiesViewController *vc = [DSHCapabilitiesViewController new];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)presentActivity {
    DSHActivityViewController *vc = [DSHActivityViewController new];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)presentAbout {
    DSHHarness *h = DSHHarness.shared;
    NSString *version = [NSString stringWithFormat:@"%@ (%@)",
                         [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"],
                         [NSBundle.mainBundle objectForInfoDictionaryKey:(NSString *) kCFBundleVersionKey]];
    NSString *message = [NSString stringWithFormat:
                         @"DSH %@\n\nDeepSeek Harness 运行在本 App 内置的 Alpine Linux 环境中（iSH ARM64 模拟器）。\n\n服务地址：%@\n状态：%@\n启动耗时：%.1f 秒 · 重启次数：%lu\n\n%@",
                         version, h.baseURL.absoluteString ?: @"–", DSHHarnessStateName(h.state), h.lastStartupDuration,
                         (unsigned long) h.restartCount, DSHStartupMetrics.shared.summary];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"关于 DSH" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - A turn that did not survive the background

/// Long enough to read once, and it goes away on the next status update anyway.
static const NSTimeInterval kInterruptedNoticeVisible = 8;

- (void)turnWasInterrupted:(NSNotification *)note {
    // The bar, not an alert: the user came back to carry on, and a dialog to
    // dismiss first would be in the way of the thing they returned for.
    BOOL ready = [note.userInfo[DSHTurnRecoveryStatusKey] isEqualToString:@"server-ready"];
    self.titleLabel.text = ready ? @"DSH · 正在检查被中断的对话" : @"DSH · 对话被中断";
    self.titleLabel.accessibilityLabel =
        ready ? @"DSH 在后台时有一轮对话被中断了。服务可用，请先查看对话再重试。"
              : @"DSH 在后台时有一轮对话被中断，服务暂不可用，正在恢复。";
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(applyHarnessState) object:nil];
    [self performSelector:@selector(applyHarnessState) withObject:nil afterDelay:kInterruptedNoticeVisible];
}

#pragma mark - Capability activity indicator

/// Long enough to notice out of the corner of an eye, short enough that it
/// means "just now" rather than "at some point today".
static const NSTimeInterval kActivityIndicatorVisible = 6;

- (void)observeActivity {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(activityChanged)
                                               name:DSHActivityLogDidChangeNotification object:nil];
}

- (void)activityChanged {
    DSHActivityEntry *latest = DSHActivityLog.shared.entries.firstObject;
    // Only device capabilities light it up. A shell command in the guest is
    // recorded, but it is not the thing the user needs to be told about.
    if (latest.source != DSHActivitySourceCapability || -latest.date.timeIntervalSinceNow > kActivityIndicatorVisible)
        return;
    [self showActivityIndicatorFor:latest];
}

- (void)showActivityIndicatorFor:(DSHActivityEntry *)entry {
    self.activityIndicatorButton.tintColor = entry.outcome == DSHActivityOutcomeOK
        ? UIColor.systemOrangeColor : UIColor.systemGrayColor;
    self.activityIndicatorButton.accessibilityLabel =
        [NSString stringWithFormat:@"%@ 已使用（%@）", entry.name, DSHActivityOutcomeName(entry.outcome)];
    if (self.activityIndicatorButton.isHidden) {
        self.activityIndicatorButton.hidden = NO;
        self.activityIndicatorButton.alpha = 0;
        [UIView animateWithDuration:0.2 animations:^{ self.activityIndicatorButton.alpha = 1; }];
    }
    // Each new call restarts the clock, so a busy stretch stays lit throughout
    // rather than flickering once per call.
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideActivityIndicator) object:nil];
    [self performSelector:@selector(hideActivityIndicator) withObject:nil afterDelay:kActivityIndicatorVisible];
}

- (void)hideActivityIndicator {
    [UIView animateWithDuration:0.3 animations:^{
        self.activityIndicatorButton.alpha = 0;
    } completion:^(BOOL finished) {
        self.activityIndicatorButton.hidden = YES;
    }];
}

#pragma mark - Keyboard shortcuts

- (NSArray<UIKeyCommand *> *)keyCommands {
    UIKeyCommand *reload = [UIKeyCommand keyCommandWithInput:@"r" modifierFlags:UIKeyModifierCommand action:@selector(reloadWebView)];
    reload.discoverabilityTitle = @"重新加载";
    UIKeyCommand *terminal = [UIKeyCommand keyCommandWithInput:@"t" modifierFlags:UIKeyModifierCommand | UIKeyModifierShift action:@selector(presentTerminal)];
    terminal.discoverabilityTitle = @"终端";
    return @[reload, terminal];
}

- (BOOL)canBecomeFirstResponder {
    return YES;
}

#pragma mark - WKNavigationDelegate

- (BOOL)isHarnessURL:(NSURL *)url {
    NSURL *base = DSHHarness.shared.baseURL;
    return base != nil && [url.host isEqualToString:base.host] && [url.port isEqual:base.port ?: @80];
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    NSURL *url = action.request.URL;
    if (url == nil || [self isHarnessURL:url] || [url.scheme isEqualToString:@"about"] || [url.scheme isEqualToString:@"blob"] || [url.scheme isEqualToString:@"data"]) {
        decisionHandler(WKNavigationActionPolicyAllow);
        return;
    }
    // Anything leaving the local server (docs links, OAuth pages) opens in Safari.
    if ([url.scheme hasPrefix:@"http"] || [url.scheme isEqualToString:@"mailto"]) {
        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }
    decisionHandler(WKNavigationActionPolicyAllow);
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationResponse:(WKNavigationResponse *)response decisionHandler:(void (^)(WKNavigationResponsePolicy))decisionHandler {
    if (!response.canShowMIMEType) {
        decisionHandler(WKNavigationResponsePolicyDownload);
        return;
    }
    if ([response.response isKindOfClass:NSHTTPURLResponse.class]) {
        NSString *disposition = ((NSHTTPURLResponse *) response.response).allHeaderFields[@"Content-Disposition"];
        if ([disposition.lowercaseString hasPrefix:@"attachment"]) {
            decisionHandler(WKNavigationResponsePolicyDownload);
            return;
        }
    }
    decisionHandler(WKNavigationResponsePolicyAllow);
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    self.pageLoaded = YES;
    [DSHHarness.shared.log append:[NSString stringWithFormat:@"[perf] web interface loaded (harness %.3fs)", DSHHarness.shared.lastStartupDuration]];
    [DSHStartupMetrics.shared mark:@"web_ready"];
    [self.overlay hide];
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self handleLoadError:error];
}

- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self handleLoadError:error];
}

- (void)handleLoadError:(NSError *)error {
    if (error.code == NSURLErrorCancelled)
        return;
    self.pageLoaded = NO;
    NSUInteger generation = self.pageLoadGeneration;
    [DSHHarness.shared.log append:[NSString stringWithFormat:@"[dsh-ios] page load failed: %@", error.localizedDescription]];
    [self.overlay showStarting:@"正在等待 DSH…"];
    // The server was answering a moment ago; give it a beat and retry, and
    // let the harness restart it if it is really gone.
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (self == nil || self.pageLoaded || generation != self.pageLoadGeneration)
            return;
        [DSHHarness.shared verifyAliveWithCompletion:^(BOOL alive) {
            if (alive) [self loadHarness];
        }];
    });
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    [DSHHarness.shared.log append:@"[dsh-ios] web content process terminated; reloading"];
    self.pageLoaded = NO;
    if (DSHHarness.shared.state == DSHHarnessStateReady)
        [self loadHarness];
}

- (void)webView:(WKWebView *)webView navigationResponse:(WKNavigationResponse *)navigationResponse didBecomeDownload:(WKDownload *)download {
    download.delegate = self;
}

- (void)webView:(WKWebView *)webView navigationAction:(WKNavigationAction *)navigationAction didBecomeDownload:(WKDownload *)download {
    download.delegate = self;
}

#pragma mark - WKDownloadDelegate

- (void)download:(WKDownload *)download decideDestinationUsingResponse:(NSURLResponse *)response suggestedFilename:(NSString *)suggestedFilename completionHandler:(void (^)(NSURL * _Nullable))completionHandler {
    NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *dir = [docs URLByAppendingPathComponent:@"Downloads" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *name = suggestedFilename.length ? suggestedFilename : @"download";
    NSURL *dest = [dir URLByAppendingPathComponent:name];
    NSUInteger n = 1;
    while ([NSFileManager.defaultManager fileExistsAtPath:dest.path]) {
        NSString *stem = name.stringByDeletingPathExtension, *ext = name.pathExtension;
        NSString *alt = ext.length ? [NSString stringWithFormat:@"%@-%lu.%@", stem, (unsigned long) n++, ext] : [NSString stringWithFormat:@"%@-%lu", stem, (unsigned long) n++];
        dest = [dir URLByAppendingPathComponent:alt];
    }
    self.downloadDestinations[[NSValue valueWithNonretainedObject:download]] = dest;
    completionHandler(dest);
}

- (void)downloadDidFinish:(WKDownload *)download {
    NSValue *key = [NSValue valueWithNonretainedObject:download];
    NSURL *dest = self.downloadDestinations[key];
    [self.downloadDestinations removeObjectForKey:key];
    if (dest == nil)
        return;
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[dest] applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.menuButton;
    [self presentViewController:share animated:YES completion:nil];
}

- (void)download:(WKDownload *)download didFailWithError:(NSError *)error resumeData:(NSData *)resumeData {
    [self.downloadDestinations removeObjectForKey:[NSValue valueWithNonretainedObject:download]];
    [DSHHarness.shared.log append:[NSString stringWithFormat:@"[dsh-ios] download failed: %@", error.localizedDescription]];
}

#pragma mark - WKUIDelegate

- (WKWebView *)webView:(WKWebView *)webView createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration forNavigationAction:(WKNavigationAction *)navigationAction windowFeatures:(WKWindowFeatures *)windowFeatures {
    // target=_blank: keep local URLs in place, hand external ones to Safari.
    NSURL *url = navigationAction.request.URL;
    if (url == nil)
        return nil;
    if ([self isHarnessURL:url])
        [webView loadRequest:navigationAction.request];
    else
        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    return nil;
}

- (void)webView:(WKWebView *)webView runJavaScriptAlertPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(void))completionHandler {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:nil message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { completionHandler(); }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)webView:(WKWebView *)webView runJavaScriptConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL))completionHandler {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:nil message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) { completionHandler(NO); }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { completionHandler(YES); }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)webView:(WKWebView *)webView runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt defaultText:(NSString *)defaultText initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSString * _Nullable))completionHandler {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:nil message:prompt preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = defaultText; }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) { completionHandler(nil); }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { completionHandler(alert.textFields.firstObject.text); }]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Status bar

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleDefault;
}

@end
