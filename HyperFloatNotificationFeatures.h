#pragma once
#import <UIKit/UIKit.h>

#ifdef __cplusplus
extern "C" {
#endif

// 给通知短视图控制器挂载 HyperFloat 自定义手势（幂等，自动区分横幅与通知中心）
void HFNotificationAttachGestureIfNeeded(UIViewController *shortLookVC);

// 判断是否应拦截系统原生的长按/下拉展开（Long Look / 快捷回复）
BOOL HFNotificationShouldSuppressNativeLongLook(id senderOrVC);

// 处理通知短视图上的点击事件；返回 YES 表示已由 HyperFloat 接管并打开小窗，应跳过原生逻辑
BOOL HFNotificationHandleTapIfIntercepted(UIViewController *shortLookVC);

// 在通知直达路由窗口期内，拦截 SBMainWorkspace 对目标 App 的全屏拉起，提取 BSAction 并投递到小窗 FBScene
BOOL HFNotificationShouldInterceptWorkspaceTransition(id workspace, id request);

#ifdef __cplusplus
}
#endif
