# 粘贴后不复原剪贴板、纯文本重写与无权限零阻断降级

选定 **Clip** 执行自动粘贴时，采用「同步复核 **Accessibility Access**（`AXIsProcessTrusted()` + `CGPreflightPostEventAccess()`；其中 L1/L2 光标定位仅依赖 `AXIsProcessTrusted()`，且当 macOS 15 出现 `AXIsProcessTrusted() == true` 但 `CGPreflightPostEventAccess()` 进程内陈旧缓存 `false` 时，引导页需提供一键重启生效入口）→ 写入规范 **Clip Payload**（含双层自采防回环）→ `orderOut(nil)` 并在 **`@MainActor` 主线程前置解析** TIS 动态布局 `v` 键码（严禁在后台队列调用 `TISCopyCurrentKeyboardLayoutInputSource()`，否则 macOS 15 直接触发 `dispatch_assert_queue` `SIGTRAP` 崩溃）→ 后台队列等待 `20–40ms` 归还焦点并对带修饰键触发短等物理干扰键释放 → 以 `CGEventSource(.privateState)` + `NX_DEVICELCMDKEYMASK (0x000008)` 向 `.cgSessionEventTap` 投递 `⌘V`」链路。**Paste Action** 统一为原样粘贴、去格式纯文本粘贴（仅写 `public.utf8-plain-text` 后发标准 `⌘V`）与仅写回剪贴板三态；v1 明确不在粘贴后自动复原旧剪贴板，且未获 **Accessibility Access** 时自动无缝降级为「鼠标定位 + 写剪贴板 + 轻量 HUD 提示」。

## Considered Options

- **粘贴后定时还原用户原剪贴板（Clipboard Restore）**：放弃。macOS 不提供目标应用“已完成读取 `NSPasteboard`”的同步通知，Electron、Office、大图与富文本读取常延迟 150–500ms+，定时写回极易触发异步竞态导致粘贴错内容；且选定历史复用后使其成为当前最新剪贴板更符合直觉并天然契合复用置顶策略。
- **保留原剪贴板并发送 `⌘⌥⇧V`（Paste and Match Style）实现去格式粘贴**：放弃。终端、VS Code、大量 Web/Electron 编辑器与办公软件不遵循 AppKit `⌘⌥⇧V` 约定，且叠加多修饰键显著增加与物理按键的修饰键串味风险。
- **使用 `CGEventSource(.combinedSessionState)` 与硬编码 `kVK_ANSI_V` 投递 `⌘V`**：放弃。共享全局会话状态表会在用户按住 `⇧Enter` 等修饰键触发粘贴时把物理 `⇧`/`⌥` 混入 `⌘V`，且硬编码键码在 Dvorak/Colemak/非拉丁布局下失效。
- **未授辅助功能权限时阻断启动或强制弹出系统权限框**：放弃。`NSPasteboard` 采集与 Carbon 全局热键均无需 **Accessibility Access**，硬阻断会大幅提高上手门槛。

## Consequences

- 从架构根源彻底消除了跨应用剪贴板恢复竞态与跨宿主去格式失灵，并让 `FileList` 形成「普通粘贴输出有效 `fileURL`、去格式纯文本粘贴输出完整 POSIX 路径文本」的清晰能力分工。
- 未授予或因非沙盒重编译丢失 **Accessibility Access**（TCC 假授权）时，核心采集、检索、置顶与复制能力零阻断可用，并在权限引导中提供系统设置直达与后台 `tccutil reset Accessibility` 自救入口。
- 用户若希望保留原系统剪贴板不被选定复用项覆盖，需依赖历史列表直接重新选用前一条 **Clip**，v1 不提供实验性定时复原开关。
