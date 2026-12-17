//
//  DSHAppDelegate.h
//  DSH
//
//  Boots the iSH kernel (inherited) and then starts the harness supervisor.
//

#import "AppDelegate.h"

NS_ASSUME_NONNULL_BEGIN

/// 后台常驻（静音音频保活）。偏好保存在 NSUserDefaults 的 DSHKeepAliveEnabled，默认开启。
FOUNDATION_EXPORT NSString *const DSHKeepAliveEnabledKey;
FOUNDATION_EXPORT void DSHKeepAliveApplyPreference(void);
FOUNDATION_EXPORT BOOL DSHKeepAliveIsEnabled(void);

@interface DSHAppDelegate : AppDelegate
@end

NS_ASSUME_NONNULL_END
