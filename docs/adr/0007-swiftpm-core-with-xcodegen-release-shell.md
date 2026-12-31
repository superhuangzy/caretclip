# SwiftPM 核心 + XcodeGen 薄壳双模构建与 macOS 14+ 极简原生基线

`cvs` v1 采用 `AeroSpace` 式双模工程架构：95% 以上业务代码拆为根目录 `Package.swift`（`swift-tools-version: 6.1`、`macOS 14.0+`）下的双库——`CvsCore`（纯领域、采集归一化与隐私过滤、GRDB+CAS 存储、两层检索与拼音、**Retention Policy**、更新检查协议与系统边界抽象，仅依赖 `GRDB.swift` 7.x 与系统基础框架，零 UI 依赖）与 `CvsApp`（系统桥接、`KeyboardShortcuts 2.4.0`、AppKit `NSApplicationDelegate` / `NSStatusItem` / 常驻暖池 `NSPanel` 骨架与 SwiftUI `@Observable` 内容视图），再由本地 `CvsDev` 可执行目标（`Scripts/package-dev-app.sh` 组装 `cvs-Dev.app`）与 CI 正式壳 `App/`（`XcodeGen` `project.yml`，`.xcodeproj` 不入库，在 GitHub Actions `macos-15` / Xcode 16.4 上 `xcodebuild archive` 编译 `.xcassets` 并产出 `arm64 + x86_64` Universal 包）共享同一 `CvsApp` 入口。全仓库开启 Swift 6 严格并发（显式 `@MainActor` + 后台 `actor` + 跨回调 `Sendable`）、强制使用 **Swift Testing（`import Testing`）** 并明文禁止 `XCTest`、多语言采用双模全兼容的 `en.lproj` / `zh-Hans.lproj`，且不引入 `LaunchAtLogin-Modern`，直接自封装完整四态 `SMAppService.mainApp`；本地 dev 脚本将 `.bundle` 置于 `Contents/Resources/` 以通过 `codesign` 并借运行期 `.build/` 回退免除对第三方 `Bundle.module` 打热补丁，而正式发版由 `xcodebuild` 原生解析 `resourceURL`。

## Considered Options

- **纯 SwiftPM + 打包脚本覆盖全部开发与正式发版（如 CodexBar 模式）**：放弃。在无 `Xcode.app` 的 CLT 环境下 `swift build` 无法编译 `.xcassets` 与 `.xcstrings`；更致命的是 SwiftPM 生成的 `Bundle.module` 硬编码查找 `.app/` 根目录，放根目录触发 `codesign` `unsealed contents present in the bundle root` 错误，移入 `Contents/Resources/` 则在用户机器触发 `Swift.fatalError`，迫使打包脚本对 `KeyboardShortcuts` 等含资源包的依赖执行脆弱的源码热补丁。
- **手写并提交 `.xcodeproj`（或要求本机立即安装 Xcode / 采用 Tuist）**：放弃。`.pbxproj` 极易冲突且对 Agent 协作不友好，且会打破当前无 `Xcode.app` 本机 `swift test` 零摩擦开发闭环；`Tuist` 对双库单应用项目过于沉重。
- **采用 `.xcstrings` String Catalog、升级 `KeyboardShortcuts 3.x` 或引入 `LaunchAtLogin-Modern`**：放弃。`.xcstrings` 缺少本机 `xcstringstool` 编译导致 dev `.app` 全部退回 raw key；`KeyboardShortcuts 3.x` 已硬性要求 Swift 6.2（本机与 CI 默认 Xcode 16.4 为 Swift 6.1.2）；`LaunchAtLogin-Modern` 仍停留在旧 `ObservableObject` 且未暴露 `SMAppService.Status.requiresApproval`。
- **使用 SwiftUI `App` + `MenuBarExtra` + `Settings` Scene 掌管主骨架**：放弃。AppKit `NSApplicationDelegate`（`LSUIElement = true`）对多态 `NSStatusItem` 图标反馈、暖池复用非激活 `NSPanel`（配合收敛 `NSHostingView.sizingOptions` 与安全 `withObservationTracking` 桥接）及冷启动零窗口闪烁具备确定性控制力。

## Consequences

- 当前仅安装 Swift 6.1.2 CLT 的本机无需安装 `Xcode.app` 即可完成 100% 核心开发、毫秒级 Swift Testing 单测、中英文 `.lproj` 实时排版校验与 `cvs-Dev.app`（独立 `.dev` Bundle ID 隔离数据目录与 TCC 记录）交互调试；正式发版同时享有 Xcode 原生 Asset Catalog 编译、合规 `Bundle.module` 与 Universal 跨架构打包。
- 明确约束两项版本/编码契约：仓库严禁引入 `XCTest` 与对剪贴板原文/路径/搜索词输出 `OSLog` `.public`（纳入 CI SwiftLint 守卫）；`KeyboardShortcuts` 锁定 `2.4.0` 直至本机与 CI 工具链同步升级至 Swift 6.2+。
