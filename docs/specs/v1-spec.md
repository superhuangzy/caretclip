# CaretClip v1.0.0 完整设计规格

> 本文记录 v1.0 的设计基线。v1.1 的来源筛选、快捷键、命中定位、图片预览与验收标准见 [CaretClip v1.1.0 增量设计规格](v1.1-spec.md)。

**CaretClip** 是一款面向开源直装分发（DMG / Homebrew Cask）的非沙盒 macOS 14.0+（Sonoma）纯原生剪贴板历史工具，核心体验为轻量极速、键盘优先、中文拼音/IME 友好，以及在文本光标旁瞬时唤起的微型 **Quick Panel**。

---

## 1. 文档定位、事实源分工与 v1 范围边界

### 1.1 事实源分工（Source of Truth）

- **[`GLOSSARY.md`](../../GLOSSARY.md)**：项目唯一领域词汇表。所有代码类型、架构文档与 Issue 必须严格使用其中的规范英文术语（如 **Clip**、**Quick Panel**、**Placement Anchor**、**Retention Policy**），不得回退到 `_Avoid_` 同义词。
- **`docs/adr/0001–0009`**：不可变的历史架构决策记录（说明 *why*）。其中保留了正式定名前的暂定项目代号 `cvs` 及模块名 `CvsCore` / `CvsApp` / `CvsDev` / `CvsBench`，工程实现一律以本文档锁定的正式命名 **`CaretClip`** 体系为准。
- **本文档（`docs/specs/v1-spec.md`）**：CaretClip v1.0.0 工程落地的**唯一汇合规格**（说明 *what*），完整串联全部 14 项前置调研、原型实测与架构决策，并统一收口交叉校验中的 5 处细节契约。

### 1.2 上游权威资产索引

| 类别 | 路径 / 链接 | 覆盖范围 |
| :--- | :--- | :--- |
| 领域词汇 | [`GLOSSARY.md`](../../GLOSSARY.md) | 16 个规范领域术语与禁用同义词 |
| 架构 ADR | [`0001`](../adr/0001-normalization-first-capture-pipeline.md) / [`0002`](../adr/0002-plaintext-local-storage-and-capture-privacy-boundary.md) | 零读取前置过滤、四级单主类型归一化、本地明文存储与隐私边界 |
| 架构 ADR | [`0003`](../adr/0003-ephemeral-nonactivating-quick-panel-and-passive-caret-fallback.md) / [`0004`](../adr/0004-paste-without-restore-and-plain-text-rewrite.md) | 纯瞬时非激活 **Quick Panel**、四级 **Placement Anchor**、IME 键路、不复原粘贴与 `@MainActor` TIS / macOS 15 权限缓存铁律 |
| 架构 ADR | [`0005`](../adr/0005-grdb-sqlite-and-hybrid-cas-payload-storage.md) / [`0006`](../adr/0006-two-tier-in-memory-arena-search-and-native-pinyin-index.md) | GRDB v7 + 图片全外置 CAS + 紧预算淘汰、Tier 1 内存竞技场 + 零词库 `CFStringTokenizer` 拼音 + Tier 2 FTS5 |
| 架构 ADR | [`0007`](../adr/0007-swiftpm-core-with-xcodegen-release-shell.md) / [`0008`](../adr/0008-two-stage-signing-distribution-and-update-evolution.md) | SwiftPM 核心 + XcodeGen 薄壳双模构建、MIT 协议与两阶段签名分发更新演进 |
| 架构 ADR | [`0009`](../adr/0009-core-state-machine-seams-and-real-local-test-doubles.md) | 状态机下沉核心库、9 条 OS 协议接缝、真实本地存储测试与 Release 性能门禁 |
| 原型分支 | `prototype/quick-panel`（`30d7873`） | macOS 15.8.5 真机定型的变体 A 原型与 `Prototype Lab`（不合入 `master`） |
| 调研分支 | `research/competitor-analysis`、`research/nspasteboard-privacy`、`research/caret-panel-paste`、`research/storage-search-pinyin`、`research/build-stack-distribution` | 竞品基线、Pasteboard/隐私、AX/Panel/粘贴、存储/拼音、构建/分发实证报告 |

### 1.3 v1 明确非目标（Out of Scope）

以下能力明确排除在 v1.0.0 之外，实现阶段不得隐式引入：

1. iCloud / 跨设备同步、云端账号与团队共享；
2. 通用剪贴板（Universal Clipboard）跨设备采集（前置检测 `com.apple.is-remote-clipboard` 无条件忽略，不提供开关）；
3. 常驻钉住浮窗（Stay-Open / Pinned Panel）与手动拖拽定位；
4. 粘贴后定时复原用户原剪贴板（无复原开关）；
5. 强写 Electron / Chromium `AXEnhancedUserInterface` / `AXManualAccessibility`、辅助输入法穿透光标、`CGEventTap` 纯单/双击修饰键唤起；
6. AI 语义搜索、摘要、改写、自定义文本转换脚本/工作流管道、图片 OCR 检索；
7. 粘贴栈（Paste Stack）、多分组收藏夹（Pinboard）、静态片段模板（Snippets）；
8. 特种富卡片解析（链接抓取、色值卡片、音视频播放）；
9. 应用内主密码与数据库全量加密（SQLCipher）、启发式正则凭据拦截/UI 掩码、`CGWindowListCopyWindowInfo` 窗口归因反推；
10. Mac App Store 上架与沙盒适配；
11. 隐藏顶部状态栏图标、常驻 Dock 图标、应用内语言切换器、自定义迁移数据目录、多套外观/窗口宽高/层级切换、XCUITest 自动化。

---

## 2. 正式品牌、标识单一配置源与双模工程架构

### 2.1 全链路标识映射（Release vs Dev）

品牌名正式锁定为 **`CaretClip`**（简体中文与英文界面及 `.app` 名称均统一展示 `CaretClip`，不设中文译名）。

| 标识项 | 正式版（Release） | 本地开发版（Dev） |
| :--- | :--- | :--- |
| 产品名 / `CFBundleName` / `CFBundleDisplayName` | `CaretClip`（`CaretClip.app`） | `CaretClip Dev`（`CaretClip-Dev.app`） |
| `CFBundleIdentifier` | `io.github.superhuangzy.caretclip` | `io.github.superhuangzy.caretclip.dev` |
| `OSLog` subsystem / `UserDefaults` domain | `io.github.superhuangzy.caretclip` | `io.github.superhuangzy.caretclip.dev` |
| 主数据目录（`db.sqlite` + `blobs/`，排除 Time Machine） | `~/Library/Application Support/io.github.superhuangzy.caretclip/` | `~/Library/Application Support/io.github.superhuangzy.caretclip.dev/` |
| 缩略图缓存目录（`thumbs/`，可重建，排除 Time Machine） | `~/Library/Caches/io.github.superhuangzy.caretclip/` | `~/Library/Caches/io.github.superhuangzy.caretclip.dev/` |
| SwiftPM Package 与 Targets | Package `CaretClip`；Targets：`CaretClipCore`、`CaretClipApp`、`CaretClipDev`、`CaretClipBench`、`CaretClipCoreTests`、`CaretClipAppTests` | 同左（`CaretClipDev` 注入 `.dev` 后缀） |
| GitHub 仓库 | `superhuangzy/caretclip`（从 `superhuangzy/cvs` 更名） | — |
| 个人 Homebrew Tap & Cask | `superhuangzy/homebrew-tap`（`Casks/caretclip.rb`，`brew install --cask superhuangzy/tap/caretclip`） | — |

**单一配置源防漂移契约**：
- 仓库根目录维护唯一标识配置文件 `Config/AppIdentity.xcconfig`（声明产品名、Bundle ID、版本号与最低系统版本），同时被 `App/project.yml`（XcodeGen）与 `Scripts/package-dev-app.sh` 读取；
- 运行期主数据目录、缓存目录、`UserDefaults`、`OSLog` subsystem 与自采防回环标记（`<bundleID>.internal`）统一由 `Bundle.main.bundleIdentifier` 派生；
- `CaretClipCoreTests` 内置防漂移单测，校验 Swift `AppIdentity` 常量与 `Config/AppIdentity.xcconfig` 严格一致。

### 2.2 双模工程结构与技术栈基线

采用 `AeroSpace` 式双模架构（[ADR-0007](../adr/0007-swiftpm-core-with-xcodegen-release-shell.md)），支持无 `Xcode.app` 的 Swift 6.1.2 CLT 本机完整开发、单测与 `CaretClip-Dev.app` 交互调试，同时由 CI XcodeGen 正式壳产出 Universal 发版包：

```text
/
├── Package.swift                 # swift-tools-version: 6.1, macOS 14.0+
├── Config/AppIdentity.xcconfig   # 单一标识配置源
├── App/                          # XcodeGen 正式壳（project.yml / Info.plist / Assets.xcassets / Entitlements，.xcodeproj 不入库）
├── Sources/
│   ├── CaretClipCore/            # 零 UI 依赖：领域模型、采集归一化与隐私、GRDB+CAS+缩略图、两层检索+拼音、
│   │                             #   Quick Panel/Anchor/Paste/Accessibility/Retention 状态机、更新检查器、9 条 OS 协议
│   ├── CaretClipApp/             # 系统桥接（Pasteboard/Workspace/AX/CGEvent/TIS/SMAppService/KeyboardShortcuts）、
│   │                             #   AppKit 骨架（NSApplicationDelegate/NSStatusItem/NSPanel）、SwiftUI 视图、.lproj 资源
│   ├── CaretClipDev/             # 本地 SwiftPM 可执行入口，复用 CaretClipApp
│   └── CaretClipBench/           # 独立 -c release 性能基准 CLI
├── Tests/
│   ├── CaretClipCoreTests/       # Swift Testing，约 90% 核心逻辑 + 真本地 GRDB/ImageIO/CFStringTokenizer + 故障注入 + 并发压测
│   ├── CaretClipAppTests/        # Swift Testing，无头契约层（私有 NSPasteboard、@MainActor TIS、.lproj 键对等）
│   └── Fixtures/                 # 静态边界语料，总大小严格 < 200 KB
├── Scripts/
│   ├── package-dev-app.sh        # 本地 arm64 打包 CaretClip-Dev.app（iconutil 生成 .icns，零补丁 Bundle.module，ad-hoc 签名）
│   ├── generate-icons.sh         # 从 SVG/1024 母版生成 10 槽位 AppIcon.appiconset 与 Dev 徽标变体
│   └── release-package.sh        # 阶段 1/2 通用打包（SIGNING_MODE=adhoc|identity、由内向外签名、hdiutil DMG、ditto ZIP）
└── docs/
    ├── specs/v1-spec.md
    ├── adr/0001–0009
    └── qa/release-checklist.md   # 发版前 7 组真机冒烟清单（由发版流水线 Issue 落盘）
```

**锁定依赖与工程铁律**：
- **Swift 6.1 严格并发**（全仓库开启，显式 `@MainActor` + 后台 `actor` + 跨 Carbon/AX/`CGEvent` 回调仅传递 `Sendable` 值类型）；
- **外部依赖最小化**：
  - `GRDB.swift`：`>= 7.12.1 < 8.0.0`（使用系统 `libsqlite3`，默认启用 FTS5）；
  - `KeyboardShortcuts`：`exact: "2.4.0"`（锁定 Swift 6.1 兼容版本；待工具链升级至 Swift 6.2+ 后再评估 `3.x`）；
  - 不引入 `LaunchAtLogin-Modern`，在 `CaretClipApp` 自封装约 45 行 `@Observable @MainActor` `SMAppService.mainApp` 控制器；
  - 其余 100% 使用系统原生框架（AppKit / SwiftUI / Carbon / ApplicationServices / ImageIO / CoreServices / OSLog / UniformTypeIdentifiers）。
- **零补丁 `Bundle.module`**：本地 `Scripts/package-dev-app.sh` 将依赖 `.bundle` 放入 `Contents/Resources/` 以满足 `codesign` 封包要求，并利用开发态 `.build/` 回退免除修改第三方源码；正式包由 CI `xcodebuild archive` 原生解析 `resourceURL`。
- **多语言与协议**：双模全兼容 `en.lproj/Localizable.strings`（默认回退）与 `zh-Hans.lproj/Localizable.strings`（按需 `.stringsdict`），不采用 `.xcstrings`；开源协议锁定 **MIT License**。
- **AppKit / SwiftUI 分界**：AppKit `NSApplicationDelegate`（`LSUIElement = true`）掌管 `NSStatusItem`、暖池复用非激活 `NSPanel`、多屏定位、失焦监听与粘贴注入；SwiftUI（`@Observable`）仅负责内容/预览/设置/欢迎视图（收敛 `NSHostingView.sizingOptions`，AppKit 观测遵守 `withObservationTracking` 单次重注册 + 下一主线程周期读新值）。

---

## 3. 核心领域模型、剪贴板采集与隐私过滤

### 3.1 核心领域模型与统一字段

所有实体命名对齐 [`GLOSSARY.md`](../../GLOSSARY.md)：

- **Clip**（聚合根）：
  - `id: UUID`
  - `kind: ClipKind`（枚举：`plainText`、`richText`、`image`、`fileList`）
  - `contentFingerprint: String`（带 **Clip Kind** 域标识与长度前缀的 `SHA-256` 十六进制摘要）
  - `previewTitle: String`（经 Unicode scalar 剥离 `U+FFFC` / `U+200C` / `U+200B` 后的轻量展示摘要；不改动原始载荷）
  - `pinyinFull: String` / `pinyinInitials: String`（首 `256` 字符预计算拼音索引）
  - `source: ClipSource`（枚举：`.application(bundleID: String, displayName: String)` | `.unknown`）
  - `firstCopiedAt: Date`
  - `lastActivityAt: Date`（统一排序与淘汰时间基准；**废弃早期草稿中的 `lastCopiedAt`**）
  - `copyCount: Int` / `pasteCount: Int`
  - `pinnedAt: Date?`（非空即为 **Pinned Clip**，置顶区按 `pinnedAt DESC` 固定序排列）
  - `totalPayloadBytes: Int64`（该 **Clip** 全部规范载荷组件字节总和）
  - `imageMetadata: ImageMetadata?`（格式 UTI、像素宽/高、主外置字节数）
  - `fileSnapshots: [FileSnapshot]`（仅 `fileList`：`path`、`displayName`、`isDirectory`、`utTypeIdentifier`；不可变采集快照，不持久化实时存在性）
- **Capture State**：`active` | `paused(CapturePause)` | `accessDenied`（严格区分用户主动暂停与 macOS 15.4+ 系统拒权）。
- **Capture Pause**：`manual` | `timed(until: Date)`（预设 `5 分钟` / `15 分钟` / `1 小时`） | `ignoreNextCopy`。

### 3.2 监听节拍、即时触发与 App Nap 协同

- **基础轮询**：`500 ms` 间隔 + `100 ms` 容差（`.common` RunLoop Mode）；系统低电量模式自动退避至 `1,000 ms + 300 ms`；息屏/系统休眠暂停轮询，亮屏/唤醒后立即对齐同步。
- **零功耗即时触发点**：
  1. `NSWorkspace.didDeactivateApplicationNotification` 触发即时探测（归因给刚失活的 `notification.userInfo[NSWorkspace.applicationUserInfoKey]`，根治 `⌘C → ⌘Tab` 来源错归与黑名单竞态）；
  2. 唤起 **Quick Panel** 前同步执行 `pollNow()`，确保刚复制内容零延迟立现。
- **受控防 App Nap**：仅在「**Capture State** == `.active` 且亮屏且非低电量」期间持有 `ProcessInfo.ActivityOptions.userInitiatedAllowingIdleSystemSleep`（绝不阻止 Mac 空闲休眠）；暂停、拒权、低电量或息屏立即释放。

### 3.3 零读取前置过滤与隐私边界（[ADR-0001](../adr/0001-normalization-first-capture-pipeline.md)、[ADR-0002](../adr/0002-plaintext-local-storage-and-capture-privacy-boundary.md)）

在读取任何 `NSPasteboardItem` 载荷字节前，强制按序完成前置拦截（命中任一条即立即更新 `lastChangeCount` 并返回，**零 payload 读取**）：

1. **系统访问权限检查（macOS 15.4+）**：
   - `NSPasteboard.general.accessBehavior == .alwaysDeny` → 切入 **Capture State** = `.accessDenied`，跳过采集；恢复为 `.alwaysAllow` / `.default` 时自动回切 `.active` 并立即对齐 `lastChangeCount`（不补采拒绝期间旧剪贴板）；
   - `.ask` 保持 `.active`，不误入阻断态。
2. **Capture Pause 检查**：
   - `.manual` 或未到期 `.timed`：同步 `lastChangeCount` 并丢弃；定时到期或手动恢复瞬间必须先对齐 `lastChangeCount`，杜绝补录暂停期间最后一条剪贴板；
   - `.ignoreNextCopy`：检测到 `changeCount` 变化后同步 `lastChangeCount`、跳过本次采集，并自动切回 `.active`。
3. **自粘贴防回环**：检测整板 `pasteboard.types` 含自有空标记 `<bundleID>.internal`（叠加写回锁内同步更新 `lastChangeCount` 双层保险），直接忽略。
4. **跨设备通用剪贴板**：检测到 `com.apple.is-remote-clipboard`，无条件忽略。
5. **隐私元数据标记（整板 `pasteboard.types` 前置检查）**：
   - **强制不可关闭（7 项）**：`org.nspasteboard.ConcealedType`、`org.nspasteboard.TransientType`、`com.agilebits.onepassword`、`net.antelle.keeweb`、`de.petermaurer.TransientPasteboardType`、`com.typeit4me.clipping`、`Pasteboard generator type`；
   - **默认拦截（设置页可放行）**：`org.nspasteboard.AutoGeneratedType`；
   - **用户自定义忽略 UTI 列表**：精确匹配 `pasteboard.types`（输入校验：去首尾空白、去重、**硬性禁止**加入 `org.nspasteboard.source` 及 4 类核心主类型 UTI：`public.utf8-plain-text`、`public.plain-text`、`public.rtf`、`public.html`、`public.png`、`public.heic`、`public.jpeg`、`public.webp`、`public.tiff`、`public.file-url`）。
6. **Clip Source 归因与 App Exclusion**：
   - 归因优先级：`org.nspasteboard.source` 字符串（**若键存在且为空串 `""`，显式归为 `.unknown`，绝不回退 `frontmostApplication`**）→ `frontmostApplication`（失活触发优先取失活应用）；
   - 同时检查 `pasteboard.types` 前缀是否命中 **App Exclusion** Bundle ID（兜底部分不切焦浮窗）；
   - **预置 6 个密码应用（用户可增删，提供「仅补回缺失默认项、不覆盖用户自定义项」的恢复默认预设）**：
     - `com.apple.Passwords`
     - `com.apple.keychainaccess`
     - `com.1password.1password`
     - `com.agilebits.onepassword7`
     - `com.bitwarden.desktop`
     - `org.keepassxc.keepassxc`

### 3.4 四级单主类型归一化、硬上限与去重合并

前置检查通过后，按固定优先级折叠为单一规范 **Clip Kind** 与 **Clip Payload**（任一单条硬上限超出即**整条跳过不截断**）：

| 优先级 | **Clip Kind** | 归一化规则 | 单条硬上限（超限跳过） | 纯文本投影（检索 & 去格式粘贴） |
| :--- | :--- | :--- | :--- | :--- |
| **1** | `FileList` | 仅采集已落盘的 `public.file-url`（多选合为单条，经 `NSURL.filePathURL` 化解 `file:///.file/id=`），记录不可变 **File Snapshot** 列表。**严禁**兑现 `NSFilePromiseReceiver` 或读取 `com.apple.pasteboard.promised-suggested-file-name`。 | `<= 1,000` 个文件引用 | 换行（`\n`）分隔的完整 POSIX 路径列表 |
| **2** | `RichText` | 含 `public.rtf` 或 `public.html` 且可提取出非空文本时命中。**同时保留实际存在的 `public.rtf` 与 `public.html` 原始字节** + 1 份规范 `plainText` 投影；`plainText` 优先直接复用同项 `public.utf8-plain-text`，缺失时 RTF 走 `NSAttributedString`，HTML 走纯本地无网络文本剥离器（**严禁**后台调用 WebKit）。屏蔽 `com.apple.webarchive`、`com.apple.flat-rtfd`（降级采同项 `rtf`/`plainText`）及 Word `ObjectLink` 毒丸组合。 | `rtf` + `html` + `plainText` 合并 `<= 10 MB` | 规范纯文本投影 |
| **3** | `Image` | 按 `PNG > HEIC > JPEG > WebP > TIFF` **仅采集单一规范表示**；PNG/HEIC/JPEG/WebP 原样直存（保留 P3 色域与 DPI）；仅当仅有 TIFF 时在后台经 `ImageIO` 无损转为 PNG。 | 规范载荷 `<= 30 MB` 且 `max(width, height) <= 16,384 px` | 空（不参与正文搜索；检索索引来源应用名与格式/尺寸元信息） |
| **4** | `PlainText` | 逐项读取 `pasteboardItems`（禁止多 item 换行误拼）；**内置默认忽略纯空白字符复制**（前提是同项无有效富文本/图片/文件）。 | `<= 10 MB` | 完整原始 UTF-8 文本 |

- **Content Fingerprint 与去重**：对 `(kind, 规范载荷长度前缀序列)` 计算 `SHA-256`（纯文本与富文本独立成条；`FileList` 按有序 POSIX 路径列表计算）。
- **重复命中合并**：命中同指纹既有 **Clip** 时不新增行——递增 `copyCount`、保留 `firstCopiedAt` 与 `pinnedAt`、刷新 `lastActivityAt`（普通历史浮至首位；已 Pin 则保留在置顶区原位不动）。
- **复用移至顶部**：从 **Quick Panel** 选中历史执行 **Paste Action** 时递增 `pasteCount`；若「复用移至顶部」开启（默认开启）则同步刷新 `lastActivityAt`，关闭时保持原位。
- **剪贴板写回契约**：互斥串行化「`clearContents()` + 写入规范载荷 + 附带空标记 `<bundleID>.internal` + 按 `nspasteboard.org` 回写原始 `org.nspasteboard.source`（`.unknown` 写 `""`）+ 立即更新 `lastChangeCount`」，多文件使用 `writeObjects(_:)`；复用排序由领域层直接更新，不经自采回环。

---

## 4. 本地持久化、混合 CAS 存储、两层检索与生命周期

### 4.1 GRDB v7 与混合 Payload Component 存储（[ADR-0005](../adr/0005-grdb-sqlite-and-hybrid-cas-payload-storage.md)）

- **引擎与 PRAGMA**：`GRDB.swift` v7 `DatabasePool`（WAL）+ `DatabaseMigrator`：
  - 首次建库前显式执行：`PRAGMA page_size = 4096; PRAGMA auto_vacuum = INCREMENTAL;`
  - 每个连接初始化执行：`PRAGMA foreign_keys = ON; PRAGMA synchronous = NORMAL; PRAGMA busy_timeout = 5000; PRAGMA temp_store = MEMORY; PRAGMA secure_delete = ON;`
- **目录与 Time Machine 排除**：
  - 主数据目录 `Application Support/<bundleID>/` 含 `db.sqlite`（+ `-wal`/`-shm`）与 `blobs/<2hex>/<sha256>.<ext>`；
  - 缩略图缓存目录 `Caches/<bundleID>/thumbs/<sha256>_320.png`（或高效格式，可随时清空重建）；
  - 两个目录创建时默认均设置 `URLResourceValues.isExcludedFromBackup = true`。
- **逻辑 Schema 与按组件独立内联/CAS 落盘（收口契约）**：
  - `clips`（热主表）：`id`、`kind`、`content_fingerprint`（`UNIQUE`）、`preview_title`、`plain_text_prefix`（首 `512 B` 检索快照）、`pinyin_full`、`pinyin_initials`、`source_bundle_id`、`source_display_name`、`first_copied_at`、`last_activity_at`、`copy_count`、`paste_count`、`pinned_at`、`total_payload_bytes`、`image_width`、`image_height`、`image_uti`；
  - `clip_payloads`（载荷子表，`clip_id REFERENCES clips(id) ON DELETE CASCADE`）：每条 **Clip** 的每个规范载荷组件（`role`: `plainText` | `rtf` | `html` | `image`）独立一行，包含 `role`、`uti`、`sha256`、`byte_size`、`inline_data`（`BLOB NULL`）、`blob_rel_path`（`TEXT NULL`）：
    - `role == image`：**100% 强制外置 CAS**（无视体积大小，`inline_data = NULL`，`blob_rel_path = "blobs/<2hex>/<sha256>.<ext>"`）；
    - `role ∈ {plainText, rtf, html}`：`byte_size <= 65,536` 存入 `inline_data`；`byte_size > 65,536` 存入外置 CAS `blobs/<2hex>/<sha256>.<ext>`；
    - 外置写入严格遵守单向崩溃不变量：**先原子写临时文件再 `rename` 至目标 CAS 路径 → 后提交 GRDB 事务**，杜绝数据库悬挂路径指针。
  - `clip_file_snapshots`（`clip_id REFERENCES clips(id) ON DELETE CASCADE`）：`ordinal`、`path`、`display_name`、`is_directory`、`ut_type_identifier`；
  - `clips_fts`（外置内容 `FTS5` 虚表，`tokenize = 'trigram'`）：索引超过 `512 B` 的完整 `plainText` 及多文件完整 POSIX 路径，由触发器或存储协调器在事务内同步维护。
- **缩略图与解码内存控制**：
  - `Image` 落盘后后台低优先级经 `ImageIO`（`CGImageSourceCreateThumbnailAtIndex`，`kCGImageSourceShouldCache = false`）立即生成 `<= 320 px` 磁盘缩略图存入 `thumbs/`（缓存缺失时渲染懒补）；
  - 进程内保持有界缩略图 `NSCache`（上限 `50` 张）；全尺寸原图仅在打开侧边预览时按需懒解码，**关闭侧边预览或收起 Quick Panel 时立即清空全图解码缓存（`Full: 0`）**。

### 4.2 两层混合检索、零词库拼音与排序契约（[ADR-0006](../adr/0006-two-tier-in-memory-arena-search-and-native-pinyin-index.md)）

- **Tier 1 内存紧凑 UTF-8 竞技场（同步 `< 10 ms`）**：
  - 连续打包每条 **Clip** 的首 `512 B` 摘要（含 `FileList` 文件名截断摘要）、首 `256` 字符预计算全拼/首字母与来源应用名；
  - 64-bit 字符位掩码预筛 + `fzf` v2 改进 Smith-Waterman 模糊打分；条目数 `>= 4,000` 自动启用 4 分片并行扫描；
  - App 冷启动首屏 50 条直查 SQLite 索引（`<= 2 ms`），内存竞技场后台异步热身（就绪前同步前缀兜底，就绪即无感刷新）。
- **Tier 2 SQLite `FTS5 trigram` 异步冷回退**：
  - 仅当查询包含 `>= 3` 字符词项时，于后台只读连接异步补充超过 `512 B` 的长正文及多文件完整路径命中，并在内存中复核全部多词 AND 条件后增量并入结果；
  - **严禁**对超长正文 `1–2` 字查询退化为全表 `LIKE` 慢扫。
- **中文拼音预计算**：
  - 在采集写入后台串行队列调用可复用 `CFStringTokenizer(zh_CN)` + 约束型 N-音节切分器 + 内置约 50 个常见孤立单字多音字备选首字母表（绝不做多音字笛卡尔积展开）；
  - 空格分隔多词按 **AND 无序匹配**，大小写与声调不敏感；`Image` 无 OCR，仅索引来源应用名与格式/尺寸元信息。
- **Clip Filter 与排序规则**：
  - 用户侧类别：`全部`、`文本`（合并 `PlainText` + `RichText`）、`图片`、`文件`，加独立 `已置顶` 筛选，与搜索框正交组合（AND），每次关闭 **Quick Panel** 自动重置为 `全部`；
  - **空查询**：**Pinned Clip** 固定在列表顶部独立分区（按 `pinnedAt DESC`），下方普通历史按 `lastActivityAt DESC`，默认高亮落在**第一条普通未置顶 Clip**（普通为空时回落至首条置顶）；
  - **搜索态**：打破物理分区，按「分层匹配强度（原文精确 > 原文模糊 > 全拼 > 首字母 > 来源/路径）+ 匹配质量微调 + 有界近因/频次加权（`FrecencyBoost` 严格小于相邻层级差）+ 同层适度 `PinBoost`」统一混排，并自动高亮第 1 条命中。
- **安全展示清洗**：渲染与摘要字段按 Unicode scalar 剥离 `U+FFFC` / `U+200C` / `U+200B`（根治 CoreText 截断死循环）并可视化纯空白控制符（`␠`/`␉`/`␊`/`␍`），**Clip Payload** 原始字节 100% 无损。

### 4.3 Retention Policy、空间预算与擦除分流

- **三维联合保护（全部严格豁免 **Pinned Clip**，且永不淘汰刚采集的最新 1 条 **Clip**）**：
  - **条数上限**：默认 `1,000`（可选 `200` / `500` / `1,000` / `5,000` / `10,000` / `无上限`）；
  - **保留期限**：默认 `永久`（可选 `7 天` / `30 天` / `90 天` / `1 年` / `永久`）；
  - **存储空间预算**：默认 `1 GB`（可选 `200 MB` / `500 MB` / `1 GB` / `2 GB` / `5 GB` / `无上限`），仅计量普通未置顶历史（SQLite 主库含 WAL + 仅被普通历史引用的外置文件，**Pinned Clip** 独占空间不挤占普通配额）；触发磁盘超限时**优先按 `lastActivityAt ASC` 淘汰携带外置大文件（`Image` 及 `> 64 KB` 大文本/富文本）的普通 **Clip****，外置清空后主库仍超限再淘汰普通小条目。
- **收紧预估确认**：在设置页调低任一上限前异步估算将被立即淘汰的普通条数；若 `> 0` 弹确认框（取消则回退），确认后立即执行淘汰并刷新统计；为 `0` 静默生效。
- **三级清空与物理擦除分流**：
  - **快捷时间窗口清理**（最近 `15 分钟` / `1 小时` / `今天` 未置顶）、**清空普通历史**（保留 **Pinned Clip**）、**清空全部数据（含置顶）**（高危隔离在设置页存储区，双层警示确认）；
  - **手动删除单条或清空**：立即更新内存竞技场，在存储串行协调器内对引用计数归零的外置 CAS 文件与对应缩略图**同步立即 `unlink`**；清空后即刻执行 `FTS5 optimize` + `incremental_vacuum` + `wal_checkpoint(TRUNCATE)`；
  - **后台自动淘汰**：仅提交 DB 级联删除，外置孤儿文件交由低优先级任务按 **`10 分钟` 宽限期**批量 GC（兜底崩溃残留），并定期执行 `incremental_vacuum(500)`。

---

## 5. Quick Panel（变体 A）、Placement Anchor 与 Paste Action

### 5.1 窗口存在形态与 Placement Anchor 四级降级（[ADR-0003](../adr/0003-ephemeral-nonactivating-quick-panel-and-passive-caret-fallback.md)）

- **纯瞬时非激活 `NSPanel`（常驻暖池复用）**：
  - `LSUIElement = true`（`.accessory`）；面板样式 `.nonactivatingPanel`、`canBecomeKey = true`、`canBecomeMain = false`、`hidesOnDeactivate = false`、`animationBehavior = .none`、锁定窗口层级 **`.statusBar`**；
  - `collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .stationary, .ignoresCycle, .canJoinAllApplications]`（严禁与 `.canJoinAllSpaces` 混用）；
  - 失焦双保险收起：`resignKey()` + 可见期局部全局鼠标点击监听 + `didActivateApplication` / `activeSpaceDidChange` 通知（内部侧边预览切换时做保护）→ 严格 `orderOut(nil)` 并卸载监听；
  - 视图层 `acceptsFirstMouse(for:) -> true`，非激活态单击一次生效。
- **Placement Anchor 四级无侵入降级链**（设置页可覆盖为：光标优先 / 始终跟随鼠标 / 当前屏居中 / 菜单栏图标下方）：
  1. **L1 精确文本光标**（仅依赖 `AXIsProcessTrusted()`）：双路径 AX 查询（`AXSelectedTextMarkerRange` → `AXBoundsForRange` 零宽优先 + JetBrains/`NSSearchField`/文末换行校正 → `AXRangeForLine` 兜底），**严禁读取 `AXValue`**，单次硬超时 **`200 ms`**；
  2. **L2 紧凑单行输入控件**：仅当聚焦控件 `height <= 80 pt` 时锚定其下缘，**严禁**对大面积 `AXTextArea` 贴靠左上角；
  3. **L3 鼠标指针（主降级）**：`NSEvent.mouseLocation`（无权限、密码框 `AXSecureTextField` 或 `IsSecureEventInputEnabled()` 直接跳过 L1/L2 落到此级）；
  4. **L4 活动窗口 / 当前屏居中**：前台中景窗口居中或目标屏 `visibleFrame` 居中。
- **多屏几何与防裁剪**：统一以**主屏 Zero Screen（`frame.origin == .zero`）**翻转 AX 坐标（严禁用 `NSScreen.main`）；优先弹在锚点下方 `6 pt`，底部不足自动向上翻转；水平左缘对齐锚点并在目标屏 `visibleFrame` 内缩 `8 pt` 钳位；动态高度缩涨时**向下模式锁顶边、向上翻转模式锁底边**贴近锚点。

### 5.2 变体 A 视觉布局与按需侧边预览（原型定型）

- **主面板尺寸与材质**：默认宽 **`340 pt`**，高度随命中动态收缩（上限约 `10–11` 行可滚），原生 `.popover` 毛玻璃材质 + `12 pt` 连续圆角。
- **头部**：
  - 顶部无边框原生 **`NSTextField`**（**严禁使用 `NSSearchField`**，消除放大镜重影），配置非凭据自定义 `contentType` + 关闭 Field Editor 自动补全与 `inlinePredictionType = .no` 抑制 macOS 14/15 AutoFill 误弹；
  - 顶部采集异常条（仅在 **Capture Pause** 或 `accessDenied` 时出现，附一键「恢复记录 / 取消 / 前往恢复」）；
  - 单行紧凑 **Clip Filter** 胶囊条（`全部` / `文本` / `图片` / `文件` / `已置顶` + 右侧实时命中数）。
- **单行条目解剖（`28 pt` 行高）**：
  - 左侧：`Image` 为 `24×18` 缩略图、`FileList` 为文件/文件夹图标、`RichText` 为富文本图标、`PlainText` 为 **Clip Source** 应用图标；
  - 中间：标量清洗 + 纯空白可视化后的单行 `.truncationMode(.middle)` 摘要，按需附轻标（`RichText` 橙色 `RTF`、含失效文件黄色警告三角、搜索态命中通道）；
  - 右侧：常驻置顶图标与 `⌘1–9` 槽位角标（**空查询固定仅分配给普通未置顶历史**，搜索混排态顺排前 9 条）；悬停行替换为置顶/取消置顶与删除按钮。
  - 首屏打开保证顶部置顶首行完整对齐不半裁；键盘导航态锁定屏蔽静止鼠标被动 hover，仅在指针真实移动后交还悬停选择。
- **底栏**：精简操作提示（`↵ 粘贴`、`⇧↵ 纯文本`、`␣ 预览`、`⌥P 置顶` + 右侧来源名）；未授 **Accessibility Access**（含 `pendingRestart`）且处于默认自动粘贴模式时，在底栏上方显示可关闭授权条（按 `currentBuild` 抑制至下次版本升级）。
- **按需侧边预览（默认 `Space` + 悬停 `PointerAim`，设置页可切为仅 `Space`）**：
  - 独立非激活侧边面板（约 `348 pt` 宽），默认右侧展开，靠屏右缘自动向左翻转避让；
  - 悬停 `340 ms` 自动展开，内置 `PointerAim` 斜向安全三角防移入误切行；手动关闭后抑制自动展开直至切换选中项；
  - 预览内支持 TextKit 2 局部拖选 + `⌘C` 复制片段、`RichText` 富文本/纯文本切换、`FileList` 逐项实时失效删除线状态。

### 5.3 完整键盘交互与 IME 守卫契约

动作键统一经 `NSControlTextEditingDelegate.control(_:textView:doCommandBy:)` + `!textView.hasMarkedText()` + 系统 `CharacterPicker` 未显示三重守卫处理；**严禁**为弹层按钮绑定 SwiftUI `.keyboardShortcut(.return/.escape)`；修饰键快捷键一律按物理 `keyCode` + TIS 布局判定。

| 按键 / 手势 | 条件 | 行为契约 |
| :--- | :--- | :--- |
| 全局热键（默认 **`⇧⌘V`**） | 任意前台应用（Carbon `RegisterEventHotKey`，支持自定义与冲突检测） | 短按松开进入常规 **Toggle** 态（再按关闭）；若「两段式 Hold-to-Cycle」开启（默认开），按住修饰键不放连按主键进入 **Cycle** 态逐项下移，松开修饰键直接执行**原样粘贴**（显式忽略触发热键自身 `⇧`，绝不误变纯文本；松手前按 `Esc`/外部点击取消） |
| `↑` / `↓` / `⌃P` / `⌃N` | 非 IME 组合态 | 上下移动选中 **Clip** 并进入键盘导航态 |
| `⌘↑` / `⌘↓` / `Home` / `End` | 非 IME 组合态 | 跳到当前列表的第一条或最后一条 **Clip** 并进入键盘导航态 |
| `Tab` / `⇧Tab` | 非 IME 组合态 | 正/反向循环切换 **Clip Filter** |
| `Enter` / 鼠标单击 | 非 IME 组合态 | 默认自动粘贴模式执行**原样粘贴**；默认仅复制模式执行**原样仅复制** |
| `⇧Enter` | 非 IME 组合态 | 默认自动粘贴模式执行**去格式纯文本粘贴**；默认仅复制模式执行**纯文本仅复制** |
| `⌘Enter` | 默认仅复制模式下 | 单次临时触发**原样自动粘贴**（无权限退回仅复制 + HUD） |
| `⌘1–9` / `⇧⌘1–9` | 面板持焦（物理键码） | 按对应槽位执行原样 / 去格式主动作（空查询仅映射普通历史，搜索态映射前 9 条） |
| `⌘C` | 面板或预览持焦 | 若预览窗或搜索框存在非空文字选区，放行系统复制选区（该选区片段按正常用户复制入库）；否则对选中 **Clip** 执行**仅写回剪贴板** |
| `Space` | 搜索框为空且非 IME 组合态 | 短按切换锁定/关闭侧边预览；长按（`>= 260 ms`）临时窥视、松手即关（搜索框非空时正常输入空格用于多词 AND） |
| `⌥↑` / `⌥↓` / `PageUp` / `PageDown` | 侧边预览可见 | 滚动预览正文，不改变列表选中项 |
| `⌥P` | 选中有效 **Clip** | 切换置顶 / 取消置顶 |
| `⌥⌫` | 选中有效 **Clip** | **删除选中 **Clip****：普通 **Clip** 立即删除不弹窗（保持极速键盘流）；**Pinned Clip** 弹出轻量确认防误删；删除后选中停留在相邻下一条（删末条时回退前一条） |
| `Esc` | 递进 4 层退出 | ① 取消 IME 组词（系统消费）→ ② 关闭侧边预览 → ③ 清空非空搜索词 → ④ 关闭 **Quick Panel** 无感归还焦点 |
| `⌘,` | 面板持焦 | 收起面板并打开「设置」窗 |

### 5.4 Paste Action、失效 FileList 探活与底层 `⌘V` 注入（[ADR-0004](../adr/0004-paste-without-restore-and-plain-text-rewrite.md)）

- **三态统一契约**：原样粘贴 / 去格式纯文本粘贴（统一「仅写 `public.utf8-plain-text` + 标准 `⌘V`」，绝不发 `⌘⌥⇧V`）/ 仅写回剪贴板。`Image` 去格式无纯文本投影，优雅回退原样图片粘贴。
- **失效 `FileList` 粘贴瞬间实时探活**：
  - **全部有效**：原样写回 `fileURL` 列表（`⇧Enter` 写全部 POSIX 路径纯文本）；
  - **部分失效**：原样仅写回有效 `fileURL` 并轻量提示跳过失效数（`⇧Enter` 仍写全部原始路径）；
  - **全部失效**：阻断原样文件粘贴（不污染剪贴板、不发 `⌘V`），提示可按 `⇧↵` 粘贴原始路径。
- **底层 `⌘V` 注入与 macOS 15 生产铁律**：
  1. 实时校验 `AXIsProcessTrusted() && CGPreflightPostEventAccess()`；任一为 `false` 自动无阻断降级为「写剪贴板 + `orderOut(nil)` + 轻量非阻塞 HUD（`已复制，请按 ⌘V 粘贴`）」（若处于「默认仅复制」模式则不弹降级提示）；
  2. 在 **`@MainActor` 主线程前置调用** `TISCopyCurrentKeyboardLayoutInputSource()` 解析当前键盘布局（含 `Dvorak - QWERTY ⌘` 特例）的 `v` 键码 `CGKeyCode`（**严禁**在后台线程调用 TIS，防止 macOS 15 `dispatch_assert_queue` `SIGTRAP` 崩溃）；
  3. 写回规范 **Clip Payload**（双层防回环）→ `orderOut(nil)` → 仅将纯 `CGKeyCode` 传入后台队列：等待 `20–40 ms` 归还焦点 → 若由带 `⇧`/`⌥`/`⌃` 快捷键触发则短等物理干扰键释放（上限 `150–200 ms`，松手即发）→ 以 `CGEventSource(.privateState)` + `NX_DEVICELCMDKEYMASK (0x000008)` 向 `.cgSessionEventTap` 投递 `⌘V`；
  4. **不复原旧剪贴板**。

---

## 6. 顶部状态栏控制面、5 标签「设置」窗、欢迎窗与权限闭环

### 6.1 应用生命周期、单实例与自重启防竞态

- 标准 `/Applications/CaretClip.app` 可手动启动应用，保持 `LSUIElement = true`，**始终常驻顶部状态栏且不提供隐藏图标开关**。
- **单实例与 `reopen`**：启动时检查同 Bundle ID 运行实例；用户从 `/Applications`/Spotlight 再次启动时通过 `applicationShouldHandleReopen(_:hasVisibleWindows:)` 自动唤出「设置」窗。
- **`pendingRestart` 一键自重启握手（收口契约）**：触发「立即重启生效」时，通过 `NSWorkspace.OpenConfiguration`（`createsNewApplicationInstance = true`，传参 `--relaunched-from-pid <pid>`）拉起新进程后，旧进程优雅停止采集器、关闭 GRDB `DatabasePool`（排空 WAL）并退出；新进程检测到 `--relaunched-from-pid` 后轮询等待旧 PID 退出（超时上限 `3 s`）再初始化存储，且**静默驻留状态栏（不重弹首次欢迎窗、不误当普通 `reopen` 强弹设置窗）**。

### 6.2 顶部状态栏（`NSStatusItem`）交互与 `NSMenu` 分组

- 左键与右键统一弹出原生 `NSMenu`；**`⌥ + 左键`** 快捷手势在正常采集与任意 **Capture Pause** 态之间一键切换（暂停态点击即恢复）。
- 状态栏常驻图标**严格只反映 **Capture State****（不挂未授辅助功能或新版本红点）。
- **`NSMenu` 固定 5 分组**（采用 macOS 14+ 原生「设置…」术语）：
  1. *顶部按需状态区（正常态不占位，按优先级展示）*：`⚠️ 剪贴板访问已被系统拒绝 — 前往恢复…` > `🔄 重启以激活自动粘贴`（仅默认自动粘贴模式）> `⚠️ 自动粘贴与光标定位未开启 — 去授权…`（仅默认自动粘贴模式）> `✨ 发现新版本 vX.Y.Z — 查看更新…`；
  2. `显示剪贴板历史`（附主热键展示；按当前 **Placement Anchor** 策略弹出）；
  3. 采集控制区（`accessDenied` 时置灰禁用）：正常态提供 `暂停记录`、`定时暂停 ▸`（`5 分钟` / `15 分钟` / `1 小时`）、`仅忽略下一次复制`；任一暂停态折叠为单行 `恢复记录（状态/剩余分钟）`；
  4. 清理区：`清理最近历史 ▸`（`最近 15 分钟…` / `最近 1 小时…` / `今天…`）与 `清空历史…`（均仅清未置顶，均带命中条数轻量确认）；
  5. 应用区：`设置… (⌘,)`、`检查更新…`、`退出 CaretClip`。

### 6.3 5 标签原生「设置」窗与完整配置默认值表

窗口采用原生 Toolbar 5 标签（约 `540–580 pt` 宽），打开时 `NSApp.activate()` 置前并保持 `.accessory`，装配最小化 `NSApp.mainMenu`（含标准 `Edit`/`Window` 菜单保障输入框 `⌘C`/`⌘V`/`⌘A`/`⌘Z`/`⌘W`），进程存活期内记住上次标签页；全部偏好持久化于 `UserDefaults`（应用域）。

| 标签页 | 配置项 / 功能 | 默认值 | 交互与校验契约 |
| :--- | :--- | :--- | :--- |
| **1. 通用** | 登录时自动启动 | 关闭 | 自封装四态 `SMAppService.mainApp`（`.enabled` / `.notRegistered` / `.requiresApproval` 直达登录项设置 / `.notFound` 如从 DMG 运行则禁用并提示移入应用程序） |
| | **Accessibility Access** 四态卡片 | 运行期探测 | 见 6.4；窗口可见期 `1.0 s` 轮询 |
| | 系统剪贴板访问（macOS 15.4+） | 运行期探测 | macOS 14.0–15.3 自动隐藏；`.alwaysDeny` / `.ask` 给出直达指引 |
| **2. 行为与快捷键** | 主全局热键 | `⇧⌘V` | `KeyboardShortcuts.Recorder` + 冲突检测 |
| | 次级隐私热键（切换暂停 / 忽略下一次） | 均留空 | 可选配置 |
| | 两段式 Hold-to-Cycle | 开启 | 可关闭 |
| | **Placement Anchor** 定位策略 | 光标优先（四级降级） | 可选：光标优先 / 始终跟随鼠标 / 当前屏居中 / 菜单栏图标下方 |
| | 默认 **Paste Action** | 自动粘贴 | 可选：自动粘贴（无权限降级仅复制） / 仅复制（`⌘Enter` 单次粘贴） |
| | 复用移至顶部 | 开启 | 可关闭 |
| | 侧边预览触发方式 | `Space` + 悬停（`PointerAim`） | 可切回「仅 `Space` 触发」 |
| **3. 存储** | 条数上限 | `1,000` 条 | `200 / 500 / 1,000 / 5,000 / 10,000 / 无上限`（调低前异步预估并确认） |
| | 保留期限 | 永久 | `7 天 / 30 天 / 90 天 / 1 年 / 永久`（同上） |
| | 普通历史磁盘预算 | `1 GB` | `200 MB / 500 MB / 1 GB / 2 GB / 5 GB / 无上限`（同上） |
| | 异步分项存储统计与缓存清理 | 实时异步计算 | 分项显示普通历史（配进度条）、**Pinned Clip** 独占、缩略图缓存（一键清理）、排除 Time Machine 说明 +「在 Finder 中显示」 |
| | 清理按钮 | — | `清空普通历史…`（二次确认）与高危 `清空全部数据（含置顶）…`（双层警示强确认） |
| **4. 隐私** | **App Exclusion** 列表 | 预置 6 个密码应用 | 支持当前运行应用勾选、`NSOpenPanel` 选 `.app`、手动输入 Bundle ID；删预置给轻提示；「恢复默认密码应用预设」仅补全缺失预置项 |
| | 隐私标记与自定义忽略 UTI | 7 项强制只读；`AutoGeneratedType` 默认忽略 | 自定义 UTI 校验去空去重，硬禁 `org.nspasteboard.source` 与 4 类核心主类型 UTI |
| | OS 级盲区透明告知卡片 | 常驻展示 | 说明浏览器密码扩展、macOS 15 菜单栏密码弹窗与 macOS 14 系统设置密码面板边界 |
| **5. 关于与诊断** | 版本/构建/MIT/链接与更新检查 | 开启（启动 30s 延迟 + 24h `ETag`） | 支持手动检查；发现新版展示版本对比、Release Notes、DMG 下载、`brew upgrade` 复制与本地签名重授提示 |
| | 脱敏诊断导出 | — | 「导出近 24 小时脱敏诊断日志…」与「复制脱敏环境摘要」（基于 `OSLogStore(scope: .currentProcessIdentifier)`，实际覆盖当前进程生命周期内最多 24h + 当前策略快照；零明文/路径/搜索词） |

### 6.4 首次欢迎窗与双权限引导闭环

- **首次单页非阻断欢迎窗**：用 `keyAELaunchedAsLogInItem` 区分登录自启与手动启动，仅首次手动启动展示（约 `480 pt` 宽）：① 介绍 `⇧⌘V` 与状态栏图标；② 开机自启开关（默认关）；③ 可选 **Accessibility Access** 授权区。绝不自动弹系统 TCC 框，绝不静默注册开机自启，关闭即标记完成。
- **Accessibility Access 四态判定机**（全在 `CaretClipCore` 纯逻辑可测）：
  1. **`granted`**：`axTrusted && postEventAccess` → 绿灯就绪，持久化 `lastKnownAccessibilityGrantedBuild = currentBuild`。
  2. **`pendingRestart`**（macOS 15 进程缓存铁律）：`axTrusted && !postEventAccess` → 展示「立即重启生效」主按钮，走 6.1 自重启握手。
  3. **`staleGrantSuspected`**（阶段 1 ad-hoc 升级假授权主动识别）：`!axTrusted && lastKnownAccessibilityGrantedBuild != nil && lastKnownAccessibilityGrantedBuild != currentBuild` → 提示更新令本地签名旧授权失效，主按钮执行 `/usr/bin/tccutil reset Accessibility <bundleID>` 后打开 `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`（失败降级展示 `-` 移除再 `+` 添加两步指引）。
  4. **`notGranted`**：`!axTrusted` → 主按钮仅在用户点击时调用 `AXIsProcessTrustedWithOptions(prompt: true)` 并打开辅助功能深链，底部提供「已勾选仍未生效？重置授权记录」辅链。
  - 轮询仅在欢迎窗或「通用」页可见时以 `1.0 s` 运行（关窗即停），另于激活、唤起 **Quick Panel** 与粘贴前实时探测。

---

## 7. 视觉资产规范与 `zh-Hans`/`en` 双语基准文案

### 7.1 应用图标与 4 态顶部状态栏图标

- **App Icon（`AppIcon.appiconset`）**：
  - 遵循 macOS 14/15 HIG Squircle：`1024×1024 px` sRGB 透明底母版，主体 `824×824 px` 居中（约 `10%` 安全边距、顶部微内高光 + 底部柔投影）；
  - 视觉隐喻：深石板蓝灰垂直微渐变底板（`#2C3A4E` → `#1B2432`）+ 居中半透双层极简剪贴板卡片 + 高亮天青/系统强调蓝（`#38BDF8` / `#0A84FF`）垂直文本光标；
  - 仓库保存 SVG 矢量母版 + `1024×1024 px` PNG，由 `Scripts/generate-icons.sh` 导出全部 10 个 macOS 槽位（`16/32/128/256/512 pt` × `@1x/@2x`；`16/32 pt` 隐藏卡片内部辅助细线防糊），本地 `package-dev-app.sh` 经 `iconutil` 组装 `.icns`；
  - **`CaretClip-Dev.app` 变体**：在母版右下角叠加高对比琥珀橙 `DEV` 徽标，便于在 `/Applications` 与系统辅助功能列表中与正式版一眼区分。
- **顶部状态栏单色 Template 图标（4 态，严格仅映 **Capture State**）**：
  - 逻辑画布 `18×18 pt`（有效重心 `14×15 pt` 居中），线宽 `1.5 pt` 圆角端点（`round`），矢量 PDF/SVG 模板（配 `@1x`/`@2x` 兜底），全开 `isTemplate = true`。

| **Capture State** | 图形规范（全单色 Template） | VoiceOver `accessibilityDescription`（`zh-Hans` / `en`） |
| :--- | :--- | :--- |
| `active` | 实线极简圆角剪贴板外框（顶夹扣）+ 内部光标竖线与短内容线 | `CaretClip` / `CaretClip` |
| `paused(.manual / .timed)` | 实线剪贴板外框 + 45° 左上至右下穿透斜杠（带 `1.2 pt` 镂空间隙，隐去内部光标；不占宽显示倒计时） | `CaretClip（已暂停记录）` / `CaretClip (Capture Paused)` |
| `paused(.ignoreNextCopy)` | 虚线剪贴板外框 + 内部光标竖线 | `CaretClip（将忽略下一次复制）` / `CaretClip (Ignoring Next Copy)` |
| `accessDenied`（macOS 15.4+） | 实线剪贴板外框 + 右下角切出安全空白叠放单色 Template 镂空三角感叹号 | `CaretClip（剪贴板访问被拒绝）` / `CaretClip (Clipboard Access Denied)` |

### 7.2 中英文（`zh-Hans` / `en`）文案准则与 5 组基准文案

**语调与红线**：克制、诚实、Apple 原生工具口吻（短句动词开头、零营销感叹号）；用户界面文案**严禁暴露底层 API 名**（如 `AXIsProcessTrusted`、`CGPreflightPostEventAccess`、`NSPasteboard`、`tccutil`）；统一对齐 macOS 14+ 原生术语：**设置… / 系统设置 / 辅助功能 / 剪贴板 / 置顶 / 从其他App粘贴**（`Settings… / System Settings / Accessibility / Clipboard / Pinned / Paste from Other Apps`）。

1. **首次欢迎窗**：
   - 标题：`欢迎使用 CaretClip` / `Welcome to CaretClip`
   - 副标题：`在光标旁即时唤起你的剪贴板历史，全部数据仅存本地。` / `Instant clipboard history right at your cursor, stored locally only.`
   - 唤起说明：`按 ⇧⌘V 随时唤起剪贴板面板；可在屏幕顶部菜单栏点击图标随时调整状态或打开「设置…」。` / `Press ⇧⌘V anytime to open the history panel. Click the menu bar icon to pause capture or open Settings….`
   - 开机自启：`登录时自动启动 CaretClip（默认关闭，随时可在设置中更改）` / `Launch CaretClip at Login (off by default; change anytime in Settings)`
   - 辅助功能：`启用自动粘贴与光标跟随（可选）` — `即使不授权，CaretClip 仍可正常记录、搜索并复制历史条目；授予「辅助功能」权限后，可在文本光标旁弹出面板并一键自动粘贴。` / `Enable Auto-Paste & Cursor Positioning (Optional)` — `CaretClip records, searches, and copies history without this permission. Granting Accessibility enables cursor positioning and one-step auto-paste.`
   - 按钮：`授予辅助功能权限` / `开始使用 CaretClip`（`Grant Accessibility Access` / `Start Using CaretClip`）
2. **Quick Panel 空态、状态条与底栏/失效文件提示**：
   - 搜索占位：`搜索剪贴板历史（支持拼音）…` / `Search clipboard history…`
   - 空历史：`暂无剪贴板记录` + `复制任意文本、图片或文件后将自动出现在这里。` / `No clipboard history yet` + `Copy text, images, or files and they will appear here.`
   - 空搜索：`未找到匹配「%@」的记录（按 Esc 清除搜索）` / `No clips matching “%@” (press Esc to clear)`
   - 分类空态：`当前分类下暂无记录` / `No clips in this category`；已置顶空态：`暂无置顶记录（选中任意条目按 ⌥P 置顶）` / `No pinned clips yet (press ⌥P on any clip to pin)`
   - 顶部采集条：手动暂停 `已暂停记录剪贴板 · [恢复记录]`（`Capture paused · [Resume]`）；定时暂停 `已暂停记录（剩余 %d 分钟）· [恢复记录]`（`Capture paused (%d min left) · [Resume]`）；忽略下一次 `将忽略下一次复制 · [取消]`（`Ignoring next copy · [Cancel]`）；访问被拒 `系统已拒绝剪贴板访问 · [前往恢复]`（`Clipboard access denied by macOS · [Fix…]`）
   - 底栏授权条（可关）：未授权 `未开启辅助功能：当前仅复制到剪贴板 · [去开启] [×]`（`Accessibility off: items copy only · [Enable] [×]`）；待重启 `辅助功能已就绪，重启后激活自动粘贴 · [立即重启] [×]`（`Accessibility ready—restart to enable auto-paste · [Restart] [×]`）
   - 全失效 `FileList` 阻断：`原文件已移动或删除，无法粘贴文件；按 ⇧↵ 可粘贴原始路径。` / `Original files were moved or deleted. Press ⇧↵ to paste file paths instead.`
   - 无权限降级 HUD：`已复制，请按 ⌘V 粘贴` / `Copied — press ⌘V to paste`
3. **Accessibility Access 四态、菜单栏顶部行与阶段 1 更新提示**：
   - `granted`：`已授权 — 光标跟随与自动粘贴已就绪。` / `Granted — Cursor positioning and auto-paste are ready.`
   - `pendingRestart`：设置页 `已授权，需重启生效 — macOS 需要重启 CaretClip 后才能激活自动粘贴。[立即重启生效]`（`Granted — Restart Required — macOS requires restarting CaretClip to activate auto-paste. [Restart Now]`）；菜单行 `🔄 重启以激活自动粘贴`（`🔄 Restart to Activate Auto-Paste`）
   - `staleGrantSuspected`：`版本更新后旧授权已失效 — 本地签名版本升级会令旧的辅助功能授权失效，请重置后重新勾选 CaretClip。[重置授权并打开系统设置]` + 降级提示 `若自动重置失败：请在「系统设置 → 隐私与安全性 → 辅助功能」中先选中 CaretClip 点「−」移除，再点「+」重新添加。` / `Permission Expired After Update — Updating a locally signed build invalidates the prior Accessibility grant. Reset and re-enable CaretClip. [Reset & Open System Settings]` + fallback `If reset fails: open System Settings → Privacy & Security → Accessibility, remove CaretClip with “−”, then add it back with “+”.`
   - `notGranted`：设置页 `未授权 — 当前仅支持搜索并复制到剪贴板；授权后解锁光标定位与自动粘贴。[授予辅助功能权限]` + 辅链 `已勾选仍未生效？重置授权记录`（`Not Granted — Currently copies clips without auto-pasting. Grant access for cursor positioning and auto-paste. [Grant Accessibility Access]` + `Already enabled but not working? Reset permission`）；菜单行 `⚠️ 自动粘贴与光标定位未开启 — 去授权…`（`⚠️ Auto-Paste & Cursor Positioning Off — Enable…`）
   - 阶段 1 更新提示：`发现新版本 v%@ — 查看更新…` + 说明 `本地签名版本更新后，可能需要在系统设置中重新授予「辅助功能」权限。` / `Update Available: v%@ — View Release…` + `After updating a locally signed build, you may need to re-grant Accessibility access in System Settings.`
4. **macOS 15.4+ `AccessBehavior` 恢复指引**：
   - `.alwaysDeny`：菜单行 `⚠️ 剪贴板访问已被系统拒绝 — 前往恢复…`（`⚠️ Clipboard Access Denied — Fix in Settings…`）；设置页 `已被系统拒绝 — 无法记录新复制的内容（已有历史仍可正常检索与粘贴）。请前往「系统设置 → 隐私与安全性 → 从其他App粘贴」，将 CaretClip 设为允许（如系统提示需退出生效，请重启 CaretClip）。[打开系统设置]`（`Denied by macOS — New copies cannot be recorded (existing history remains searchable). Open System Settings → Privacy & Security → Paste from Other Apps and allow CaretClip (restart if prompted). [Open System Settings]`）
   - `.ask`：`每次询问 — 建议在「系统设置 → 隐私与安全性 → 从其他App粘贴」中将 CaretClip 设为允许，以减少重复弹窗。[打开系统设置]` / `Ask Each Time — Recommend allowing CaretClip in System Settings → Privacy & Security → Paste from Other Apps to avoid repeated prompts. [Open System Settings]`
5. **隐私页盲区卡片与高危/淘汰确认弹窗**：
   - 盲区卡片：`系统级过滤边界说明` — `受限于 macOS 机制，浏览器密码扩展、macOS 15 菜单栏「密码」弹窗及 macOS 14 系统设置内嵌密码面板在复制时可能不附带隐私标记或真实来源标识，应用层无法可靠拦截。建议优先使用系统自动填充，或在复制敏感口令前按 ⌥+点击 状态栏图标（或快捷热键）暂停记录 / 仅忽略下一次复制。` / `macOS Privacy Filtering Limits` — `Due to macOS limitations, browser password extensions, the macOS 15 menu bar Passwords popover, and macOS 14 System Settings password panels may copy without privacy markers or accurate source attribution. Prefer autofill, or use ⌥-Click on the menu bar icon (or your shortcut) to pause capture or ignore the next copy before copying secrets.`
   - 清空普通历史（含时间窗口）：`清空 %d 条历史记录？` — `将立即永久擦除选定范围内的普通历史记录（已置顶的条目会保留），此操作不可撤销。[清空历史] [取消]` / `Clear %d Clipboard Clips?` — `Permanently removes matching unpinned clips immediately (pinned clips are kept). This cannot be undone. [Clear History] [Cancel]`
   - 清空全部数据（含置顶）：`永久清空全部数据（含 %d 条置顶）？` — `将立即擦除全部历史记录、已置顶条目及关联图片文件，无法恢复。[永久清空全部] [取消]` / `Permanently Erase All Data (Including %d Pinned)?` — `Immediately erases all history, pinned clips, and stored image files. This cannot be undone. [Erase Everything] [Cancel]`
   - **Retention Policy** 收紧确认：`应用新上限将立即清理 %d 条历史记录` — `调低保留上限会立即淘汰超出配额的较早普通记录（已置顶条目不受影响）。[确认并清理] [保持原设置]` / `Applying New Limit Will Remove %d Clips Immediately` — `Lowering this limit immediately prunes the oldest unpinned clips exceeding the quota (pinned clips are unaffected). [Apply & Prune] [Keep Current]`

---

## 8. 依赖隔离边界、三层测试验证、性能硬预算与两阶段分发

### 8.1 `CaretClipCore` 9 条 OS 协议接缝与真实本地测试原则（[ADR-0009](../adr/0009-core-state-machine-seams-and-real-local-test-doubles.md)）

- **直测真实现**：GRDB v7（临时目录 WAL + 全套 PRAGMA + FTS5）、本地 CAS `FileManager` + `ImageIO` 缩略图（仅留单个 `package` 级崩溃故障注入点）、`CFStringTokenizer(zh_CN)`；严禁为数据库包假 Repository。
- **9 条显式 OS / 外部协议接缝**（协议在 `CaretClipCore`，生产实现在 `CaretClipApp`，单测注入确定性 Fake）：
  1. `PasteboardClient`（支持严格断言前置拦截时**零 payload 读取**）
  2. `WorkspaceMonitor`
  3. `AccessibilityProbe`（强制拆分 `axTrusted` 与 `postEventAccess` + `tccutil reset` 触发）
  4. `PasteDelivery`（强制拆分为 `@MainActor` `KeyboardLayoutKeyCodeResolver` 与非隔离 `PasteEventPoster` 仅传 `CGKeyCode`）
  5. `LoginItemClient`（`SMAppService` 四态 + `launchedAsLoginItem`）
  6. `Clock` / `Scheduler`（零 `sleep` 确定性验证所有超时/宽限期/定时器）
  7. `PowerActivityController`
  8. `HTTPClient`（支撑 `UpdateCheckingService` `ETag` / SemVer / 离线测试）
  9. `FileExistenceProbing`（支撑失效 `FileList` 三态无竞争测试）

### 8.2 三层质量验证与 5 条 CI SwiftLint 红线

1. **Layer 1：`CaretClipCoreTests`（PR CI 必跑必过，目标 `< 10 s`）**：覆盖五大子系统全部 P0 不变量、CAS 单点崩溃注入与 `< 2 s` Swift 6 `TaskGroup` WAL 并发交错压测（零 `SQLITE_BUSY`、零回环重复、竞技场与 DB 最终一致）。
2. **Layer 2：`CaretClipAppTests`（PR CI 必跑必过）**：私有命名 `NSPasteboard(name:)` 真实往返、`@MainActor` TIS `v` 键码真调不崩、`en.lproj` / `zh-Hans.lproj` 键与占位符 100% 对等校验，叠加 **5 条 SwiftLint 红线**：
   - 禁止 `import XCTest`；
   - 生产 target 禁止裸 `print` / `debugPrint`；
   - 禁止对剪贴板原文、文件路径、搜索词使用 `OSLog` `.public`（跨日志关联仅允许 `.private(mask: .hash)`）；
   - 禁止 **Quick Panel** 按钮使用 SwiftUI `.keyboardShortcut(.return/.escape)`；
   - 二次静态拦截非 `@MainActor` 上下文直接调用 `TISCopyCurrentKeyboardLayoutInputSource`。
3. **Layer 3：`docs/qa/release-checklist.md`（发版前人工 7 组真机冒烟，约 10–15 分钟）**：① 首次安装/Sequoia Gatekeeper 与欢迎窗；② 全屏 Space + Stage Manager + 负坐标副屏 Zero Screen 定位与贴底锁边；③ 拼音/Rime IME + CharacterPicker 零误触 + `Esc` 四层；④ 跨宿主自动粘贴 + `⇧Enter` 防串味 + 失效 `FileList` 三态；⑤ TCC 四态闭环（含 macOS 15 `pendingRestart` 与 ad-hoc `staleGrantSuspected` `tccutil reset`）；⑥ macOS 15.4+ `AccessBehavior` 拒权恢复与 **Capture Pause** 不补采；⑦ Activity Monitor / `powermetrics` 内存回落与 App Nap 能耗。

### 8.3 Apple Silicon Release 性能硬预算与可观测性

- **OSLog 8 分类**：`capture` / `privacy` / `storage` / `search` / `panel` / `paste` / `loginItem` / `update`；
- **`OSSignposter` 4 条热路径**（由 `CaretClipBench` 固定种子 `1k/10k/50k` 合成语料贯通采集，PR CI 仅跑宽算法护栏如 50k 检索 `< 100 ms` 防 `O(n²)`/`LIKE` 退化，Apple Silicon 本机 Release 执行硬预算验收）：

| 维度 | Apple Silicon Release 硬预算 | 对应 `OSSignposter` 区间 |
| :--- | :--- | :--- |
| 冷启动 | 状态栏就绪 + 首屏 50 条 `<= 300 ms`；SQLite 首屏查询 `<= 2 ms`（后台热身 `1k <= 15 ms`、`50k <= 100 ms`） | `cold_launch_and_warmup` |
| **Quick Panel** 唤起首帧（P95） | L3 降级 `<= 25 ms`；L1/L2 AX 常态 `<= 50 ms`（AX 单次硬超时 `200 ms`） | `panel_open_and_anchor` |
| Tier 1 内存检索（P95） | `1k <= 1 ms`；`10k <= 4 ms`；`50k <= 10 ms` | `search_tier1_and_tier2` |
| Tier 2 FTS5 冷回退（P95） | 长正文/多文件（`>= 3` 字）后台 `<= 30 ms` | `search_tier1_and_tier2` |
| 后台采集与缩略图（P95） | 文本/富文本归一化+拼音+提交 `<= 15 ms`；5K PNG 缩略图 `<= 100 ms` 且内存增量 `<= 10 MB` | `capture_normalize_and_thumb` |
| **Paste Action** 端到端（P95） | 常态 `<= 60 ms`（含 `20–40 ms` 焦点归还，应用自身开销 `<= 20 ms`） | — |
| 常驻内存（`phys_footprint`） | `1k` 空闲 `<= 45 MB`；`50k` 热身后空闲 `<= 80 MB`；关预览/面板全图缓存归 `0` 且回落至基线 `+ 15 MB` 内 | — |
| 空闲 CPU 与 App Nap | 亮屏监听平均 CPU `<= 0.5%`、Idle Wakeups `<= 3 次/秒`；暂停/息屏/低电量 Wakeups 趋近 `0` | — |

### 8.4 两阶段签名、分发与自动更新演进（[ADR-0008](../adr/0008-two-stage-signing-distribution-and-update-evolution.md)）

- **阶段 1（v1.0.0 首发 / 无 Developer ID）**：GitHub Actions `macos-15`（Xcode 16.4）XcodeGen Universal（`arm64 + x86_64`）构建 → `SIGNING_MODE=adhoc` 由内向外 ad-hoc 签名（严禁 `codesign --deep`）→ 原生 `hdiutil`（`UDZO` 含 `/Applications` 软链）DMG + `ditto -c -k --sequesterRsrc --keepParent` ZIP + `SHA256SUMS.txt` 发往 GitHub Releases → 自动更新 `superhuangzy/homebrew-tap`（`Casks/caretclip.rb`，含 `depends_on macos: :sonoma`、Sequoia 放行 `caveats`、`uninstall quit:`、`zap trash:`）→ 应用内 `UpdateCheckingService` 协议隔离的轻量 GitHub Releases API 检查器（30s 延迟 + 24h `ETag`）。
- **阶段 2（购入 Developer ID 后，零业务重构）**：切 `SIGNING_MODE=identity`（`Developer ID Application` + Hardened Runtime + `notarytool` + `stapler` + `spctl`）、将 `UpdateCheckingService` 替换为 Sparkle 2（EdDSA + `appcast.xml` + 剔除非沙盒 XPC），达标后提交官方 `Homebrew/homebrew-cask`。

---

## 9. v1.0.0 可执行实现任务拆解（Milestone [`v1.0.0`](https://github.com/superhuangzy/caretclip/milestone/1)）

全部 13 项可执行任务均已归入 GitHub Milestone [`v1.0.0`](https://github.com/superhuangzy/caretclip/milestone/1)，携带标准 triage 标签（11 项 `ready-for-agent` + 2 项 `ready-for-human`）与原生 `blocked_by` 依赖边。其中 [搭建 CaretClip SwiftPM + XcodeGen 双模工程骨架、单一标识配置源与 PR CI](https://github.com/superhuangzy/caretclip/issues/17) 与 [将 GitHub 仓库更名为 superhuangzy/caretclip 并同步仓库与本地配置](https://github.com/superhuangzy/caretclip/issues/16) **无前置阻塞，即刻可并行开工**。

| 垂直切片 | 任务名称与链接 | 执行方标签 | 原生前置依赖（`blocked_by`） |
| :--- | :--- | :--- | :--- |
| **仓库准备** | [将 GitHub 仓库更名为 superhuangzy/caretclip 并同步仓库与本地配置](https://github.com/superhuangzy/caretclip/issues/16) | `ready-for-human` | 无（不阻塞开发，仅阻塞阶段 1 Release CI） |
| **工程底座** | [搭建 CaretClip SwiftPM + XcodeGen 双模工程骨架、单一标识配置源与 PR CI](https://github.com/superhuangzy/caretclip/issues/17) | `ready-for-agent` | 无（Agent 首个可领任务） |
| **核心采集与隐私** | [实现 CaretClipCore 领域模型、9 条 OS 协议接缝与采集归一化/隐私过滤管线](https://github.com/superhuangzy/caretclip/issues/18) | `ready-for-agent` | [搭建 CaretClip SwiftPM + XcodeGen 双模工程骨架、单一标识配置源与 PR CI](https://github.com/superhuangzy/caretclip/issues/17) |
| **存储与生命周期** | [实现 GRDB v7 SQLite 持久化、图片全外置 CAS 存储、ImageIO 缩略图与 RetentionPolicy 生命周期](https://github.com/superhuangzy/caretclip/issues/19) | `ready-for-agent` | [实现 CaretClipCore 领域模型、9 条 OS 协议接缝与采集归一化/隐私过滤管线](https://github.com/superhuangzy/caretclip/issues/18) |
| **检索与拼音** | [实现 Tier 1 内存 UTF-8 竞技场、CFStringTokenizer 零词库拼音索引与 Tier 2 FTS5 冷回退](https://github.com/superhuangzy/caretclip/issues/20) | `ready-for-agent` | [实现 GRDB v7 SQLite 持久化、图片全外置 CAS 存储、ImageIO 缩略图与 RetentionPolicy 生命周期](https://github.com/superhuangzy/caretclip/issues/19) |
| **核心交互与控制面状态机** | [实现 CaretClipCore 弹层交互状态机、四级 Placement Anchor 几何、Paste Action 编排与控制面状态机](https://github.com/superhuangzy/caretclip/issues/21) | `ready-for-agent` | [实现 CaretClipCore 领域模型、9 条 OS 协议接缝与采集归一化/隐私过滤管线](https://github.com/superhuangzy/caretclip/issues/18)、[实现 Tier 1 内存 UTF-8 竞技场、CFStringTokenizer 零词库拼音索引与 Tier 2 FTS5 冷回退](https://github.com/superhuangzy/caretclip/issues/20) |
| **macOS 适配器与契约测试** | [实现 CaretClipApp macOS 系统桥接适配器与无头 CaretClipAppTests 契约测试](https://github.com/superhuangzy/caretclip/issues/22) | `ready-for-agent` | [实现 CaretClipCore 领域模型、9 条 OS 协议接缝与采集归一化/隐私过滤管线](https://github.com/superhuangzy/caretclip/issues/18)、[实现 CaretClipCore 弹层交互状态机、四级 Placement Anchor 几何、Paste Action 编排与控制面状态机](https://github.com/superhuangzy/caretclip/issues/21) |
| **图标与双语资产（可并行）** | [制作 CaretClip 应用图标、4 态顶部状态栏 Template 图标与 zh-Hans/en 双语本地化资源](https://github.com/superhuangzy/caretclip/issues/23) | `ready-for-agent` | [搭建 CaretClip SwiftPM + XcodeGen 双模工程骨架、单一标识配置源与 PR CI](https://github.com/superhuangzy/caretclip/issues/17) |
| **Quick Panel 垂直切片** | [实现 Quick Panel 变体 A 非激活浮层、原生 NSTextField 中文 IME 搜索框与按需侧边预览](https://github.com/superhuangzy/caretclip/issues/24) | `ready-for-agent` | [实现 CaretClipApp macOS 系统桥接适配器与无头 CaretClipAppTests 契约测试](https://github.com/superhuangzy/caretclip/issues/22)、[制作 CaretClip 应用图标、4 态顶部状态栏 Template 图标与 zh-Hans/en 双语本地化资源](https://github.com/superhuangzy/caretclip/issues/23) |
| **菜单栏与设置控制面（可并行）** | [实现常驻顶部状态栏 NSMenu、5 标签原生「设置」窗、单页首次欢迎窗与双权限引导闭环](https://github.com/superhuangzy/caretclip/issues/25) | `ready-for-agent` | [实现 CaretClipApp macOS 系统桥接适配器与无头 CaretClipAppTests 契约测试](https://github.com/superhuangzy/caretclip/issues/22)、[制作 CaretClip 应用图标、4 态顶部状态栏 Template 图标与 zh-Hans/en 双语本地化资源](https://github.com/superhuangzy/caretclip/issues/23) |
| **基准测试与护栏（可并行）** | [实现 CaretClipBench 离线合成性能基准工具与 PR 宽护栏测试](https://github.com/superhuangzy/caretclip/issues/26) | `ready-for-agent` | [实现 GRDB v7 SQLite 持久化、图片全外置 CAS 存储、ImageIO 缩略图与 RetentionPolicy 生命周期](https://github.com/superhuangzy/caretclip/issues/19)、[实现 Tier 1 内存 UTF-8 竞技场、CFStringTokenizer 零词库拼音索引与 Tier 2 FTS5 冷回退](https://github.com/superhuangzy/caretclip/issues/20)、[实现 CaretClipCore 弹层交互状态机、四级 Placement Anchor 几何、Paste Action 编排与控制面状态机](https://github.com/superhuangzy/caretclip/issues/21) |
| **阶段 1 发版流水线** | [搭建阶段 1 Release CI（Universal 构建、ad-hoc 签名、DMG/ZIP、Tap 脚本）、发布验收清单与 README](https://github.com/superhuangzy/caretclip/issues/27) | `ready-for-agent` | [将 GitHub 仓库更名为 superhuangzy/caretclip 并同步仓库与本地配置](https://github.com/superhuangzy/caretclip/issues/16)、[实现 Quick Panel 变体 A 非激活浮层、原生 NSTextField 中文 IME 搜索框与按需侧边预览](https://github.com/superhuangzy/caretclip/issues/24)、[实现常驻顶部状态栏 NSMenu、5 标签原生「设置」窗、单页首次欢迎窗与双权限引导闭环](https://github.com/superhuangzy/caretclip/issues/25)、[实现 CaretClipBench 离线合成性能基准工具与 PR 宽护栏测试](https://github.com/superhuangzy/caretclip/issues/26) |
| **真机硬验收与正式发布** | [执行 Apple Silicon Release 硬预算验收、7 组真机冒烟、图标终审并发布 CaretClip v1.0.0](https://github.com/superhuangzy/caretclip/issues/28) | `ready-for-human` | [搭建阶段 1 Release CI（Universal 构建、ad-hoc 签名、DMG/ZIP、Tap 脚本）、发布验收清单与 README](https://github.com/superhuangzy/caretclip/issues/27) |
