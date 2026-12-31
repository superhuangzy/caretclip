# 纯瞬时非激活 Quick Panel、无侵入光标降级与原生 IME 键路

**Quick Panel** 采用 `LSUIElement = true`（`.accessory`）与纯瞬时非激活 `NSPanel`（`.nonactivatingPanel`、`canBecomeKey = true`、`canBecomeMain = false`、`hidesOnDeactivate = false`、`animationBehavior = .none`、默认窗口层级 `.statusBar`，`collectionBehavior` 遵守 `NSWindow.h` 五组互斥契约设为 `[.moveToActiveSpace, .fullScreenAuxiliary, .stationary, .ignoresCycle, .canJoinAllApplications]`），不提供常驻钉住浮窗或拖拽定位，失焦时以 `resignKey()` + 可见期局部全局鼠标点击监听 + 应用/Space 切换通知双保险严格 `orderOut(nil)`。**Placement Anchor** 解析采用无侵入四级降级链（精确文本光标 → `height <= 80pt` 紧凑单行输入控件 → `NSEvent.mouseLocation` → 活动窗口/当前屏居中），严禁读取 `AXValue` 且 v1 绝不主动向 Electron/Chromium 写入 `AXEnhancedUserInterface` 或 `AXManualAccessibility`。主全局热键锁定零权限 Carbon `RegisterEventHotKey`（默认 `⇧⌘V`，支持 Toggle 与默认开启、偏好可关的两段式 Hold-to-Cycle），弹层搜索框以 `NSViewRepresentable` 封装无边框原生 `NSTextField`（规避 `NSSearchField` 内置放大镜重影，配合非凭据自定义 `contentType` 与关闭 Field Editor 自动补全 / `inlinePredictionType = .no` 抑制 macOS 14/15 AutoFill 误弹），并经 `control(_:textView:doCommandBy:)` + `!textView.hasMarkedText()` + 系统字符选择器未显示守卫处理动作键。

## Considered Options

- **允许将弹层钉住常驻屏幕（Stay-Open / Pinned Panel）与拖拽定位**：放弃。跨桌面常驻会迫使在 `.moveToActiveSpace` 与 `.canJoinAllSpaces` 间动态切换、引入失焦防误关与无边框拖丢状态复杂度，并破坏 **Quick Panel** 毫秒级瞬出瞬收与无感焦点归还的核心心智。
- **向 Electron / Chromium 强写 `AXEnhancedUserInterface` 或 `AXManualAccessibility`（或安装辅助 `IMKInputController`）提升光标命中率**：放弃。macOS Sonoma+ 下 Electron 开启完整无障碍树存在 2 秒防抖延迟（热键瞬间仍来不及命中），还会拖垮第三方窗口管理器并触发 VS Code 读屏器弹窗与渲染模式变化；辅助输入法方案则安装门槛与 IPC 维护成本过高，不适合 v1。
- **使用 `CGEventTap` 支持双击 `⌘` / 纯单修饰键唤起**：放弃。`CGEventTap` 强依赖系统辅助功能/输入监控权限且会被密码框 Secure Event Input 静默阻断，破坏未授权用户开箱即用热键搜索复制的体验。
- **纯 SwiftUI `TextField` + `.onKeyPress` / `.keyboardShortcut` 处理弹层按键**：放弃。SwiftUI `.onKeyPress` 缺少物理 `keyCode` 导致中文/非拉丁布局修饰键失灵，且 `.keyboardShortcut(.return/.escape)` 易绕过 Field Editor 抢占中文拼音/Rime 组合态的 `Enter`/`Esc`（`Maccy#1222`），同时原生控件更便于抑制 macOS 14/15 无 `contentType` 搜索框误弹 AutoFill 浮层。

## Consequences

- 在原生 AppKit/SwiftUI、Safari 与原生终端中可无侵入跟随文本光标；在 Ghostty、Zed、Canvas 网页与未开启完整 AX 的 Electron/Chromium 应用中于超时预算内平滑降级至鼠标指针，绝不引发宿主卡顿或读屏副作用。
- 即使在无 **Accessibility Access** 或密码框开启 Secure Event Input 时，仍能 100% 通过全局热键唤起 **Quick Panel** 并在中文 IME 下稳定搜索与导航；原生全屏应用与 Stage Manager 上叠加展现不会触发切回桌面 Space。
- 明确舍弃了 v1 阶段的纯单修饰键/双击修饰键唤起、常驻多桌面剪贴板浮窗以及 Electron/GPU 终端像素级光标穿透能力。
