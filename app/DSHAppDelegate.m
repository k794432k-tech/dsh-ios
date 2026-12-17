//
//  DSHAppDelegate.m
//  DSH
//

#import "DSHAppDelegate.h"
#import "DSHBootCoordinator.h"
#import "DSHHarness.h"
#import "DSHRootViewController.h"
#import <AVFoundation/AVFoundation.h>

#pragma mark - 后台常驻

// iOS 会在 App 进入后台约 30 秒后把它挂起，iSH 里的 DSH 服务随之冻结，回来时连接
// 已断，还要重启服务（约 45 秒）。开启「后台保持运行」后，App 在后台循环播放一段静音
// 音频（与其他 App 的声音混合，不打断音乐），iOS 就不会挂起它，服务一直在线。
// 代价是耗电增加；系统内存紧张时仍可能被结束。
NSString *const DSHKeepAliveEnabledKey = @"DSHKeepAliveEnabled";

@interface DSHKeepAlive : NSObject
+ (instancetype)shared;
@property (nonatomic, readonly, getter=isRunning) BOOL running;
- (void)start;
- (void)stop;
@end

@implementation DSHKeepAlive {
    AVAudioEngine *_engine;
    AVAudioPlayerNode *_player;
}

+ (instancetype)shared {
    static DSHKeepAlive *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s = [DSHKeepAlive new];
        [NSNotificationCenter.defaultCenter addObserver:s selector:@selector(interrupted:)
                                                   name:AVAudioSessionInterruptionNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:s selector:@selector(mediaReset:)
                                                   name:AVAudioSessionMediaServicesWereResetNotification object:nil];
    });
    return s;
}

+ (BOOL)enabled {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    return [d objectForKey:DSHKeepAliveEnabledKey] == nil ? YES : [d boolForKey:DSHKeepAliveEnabledKey];
}

- (void)start {
    if (_running) return;
    NSError *err = nil;
    AVAudioSession *session = AVAudioSession.sharedInstance;
    [session setCategory:AVAudioSessionCategoryPlayback
                    mode:AVAudioSessionModeDefault
                 options:AVAudioSessionCategoryOptionMixWithOthers
                   error:&err];
    if (err || ![session setActive:YES error:&err]) {
        [DSHHarness.shared.log append:[NSString stringWithFormat:@"[dsh-ios] keep-alive: audio session failed: %@", err.localizedDescription]];
        return;
    }
    _engine = [AVAudioEngine new];
    _player = [AVAudioPlayerNode new];
    AVAudioFormat *fmt = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:8000 channels:1];
    [_engine attachNode:_player];
    [_engine connect:_player to:_engine.mainMixerNode format:fmt];
    _engine.mainMixerNode.outputVolume = 0;
    AVAudioPCMBuffer *silence = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:8000];
    silence.frameLength = 8000;   // 1 秒静音，循环播放；缓冲区默认就是全零
    if (![_engine startAndReturnError:&err]) {
        [DSHHarness.shared.log append:[NSString stringWithFormat:@"[dsh-ios] keep-alive: audio engine failed: %@", err.localizedDescription]];
        _engine = nil; _player = nil;
        return;
    }
    [_player scheduleBuffer:silence atTime:nil options:AVAudioPlayerNodeBufferLoops completionHandler:nil];
    [_player play];
    _running = YES;
    [DSHHarness.shared.log append:@"[dsh-ios] keep-alive: on (silent audio)"];
}

- (void)stop {
    if (!_running) return;
    [_player stop];
    [_engine stop];
    _player = nil; _engine = nil;
    [AVAudioSession.sharedInstance setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
    _running = NO;
    [DSHHarness.shared.log append:@"[dsh-ios] keep-alive: off"];
}

// 来电、闹钟等会打断音频会话，结束后要重新开始，否则后台保活失效。
- (void)interrupted:(NSNotification *)note {
    NSUInteger type = [note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (type == AVAudioSessionInterruptionTypeBegan) {
            self->_running = NO;
        } else if (DSHKeepAlive.enabled) {
            [self stop];
            [self start];
        }
    });
}

- (void)mediaReset:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_running = NO;
        self->_engine = nil; self->_player = nil;
        if (DSHKeepAlive.enabled) [self start];
    });
}
@end

void DSHKeepAliveApplyPreference(void) {
    if (DSHKeepAlive.enabled) [DSHKeepAlive.shared start];
    else [DSHKeepAlive.shared stop];
}

BOOL DSHKeepAliveIsEnabled(void) { return DSHKeepAlive.enabled; }

static NSString *const kCapabilityPreferenceRepair = @"DSHCapabilityPreferenceRepair.2";

static void DSHRepairPreferencesPollutedByLegacyTests(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults boolForKey:kCapabilityPreferenceRepair])
        return;

    // Builds through 1.0.13 ran unit tests inside the application process and
    // wrote their temporary capability switches into the production defaults.
    // An App Store/TestFlight update preserves those defaults. Forget only this
    // namespace once so every capability returns to its declared product
    // default; HealthKit and the other system privacy choices are untouched.
    for (NSString *key in defaults.dictionaryRepresentation.allKeys) {
        if ([key hasPrefix:@"DSHCapabilityEnabled."])
            [defaults removeObjectForKey:key];
    }
    [defaults setBool:YES forKey:kCapabilityPreferenceRepair];
}

// iSH's AppDelegate boots the kernel inside -willFinishLaunching. That takes
// far longer than iOS's launch watchdog allows on a phone (importing the guest
// image alone can take a minute), so DSH overrides both launch methods, keeps
// only their cheap parts, and lets DSHBootCoordinator do the work in the
// background while the UI is already on screen.
@implementation DSHAppDelegate

- (BOOL)application:(UIApplication *)application willFinishLaunchingWithOptions:(NSDictionary<UIApplicationLaunchOptionsKey,id> *)launchOptions {
    DSHRepairPreferencesPollutedByLegacyTests();
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults boolForKey:@"hail mary"]) {
        [defaults removeObjectForKey:@"Boot Command"];
        [defaults removeObjectForKey:@"Init Command"];
        [defaults setBool:NO forKey:@"hail mary"];
    }
    return YES;   // deliberately no [super ...]: that would boot synchronously
}

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"recovery"])
        return YES;
    // Kicks off image import → kernel boot → data migration → harness start.
    [DSHBootCoordinator.shared start];
    DSHKeepAliveApplyPreference();
    return YES;
}

- (void)applicationDidEnterBackground:(UIApplication *)application {
    // 保险：进入后台时确认静音播放还在（可能被别的 App 的音频会话顶掉）。
    if (DSHKeepAliveIsEnabled() && !DSHKeepAlive.shared.isRunning)
        [DSHKeepAlive.shared start];
}

- (void)applicationWillEnterForeground:(UIApplication *)application {
    // Suspension may have broken the guest's sockets. Confirm the server still
    // answers; DSHHarness restarts it otherwise and the UI reloads.
    [DSHHarness.shared verifyAliveWithCompletion:nil];
}

@end
