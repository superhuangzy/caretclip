# 状态机下沉 CvsCore、真本地存储测试与本机 Release 性能门禁

`cvs` v1 的质量验证采用「高内聚核心 + 最小 OS 接缝 + 本地真实现 + 本机基准硬门禁」四项架构约束：将全部无 UI 交互状态机与几何计算（**Quick Panel** 键盘/`Esc` 四层/Hold-to-Cycle/**Clip Filter**/`⌘1–9` 槽位/`PointerAim` 与 `Space` 预览、**Placement Anchor** 四级降级与 Zero Screen 坐标翻转/边锁、**Accessibility Access** 四态机与按 `currentBuild` 抑制、**Retention Policy** 收紧预估与隐私校验）全部下沉至零 UI 依赖的 `CvsCore`，令 `CvsCoreTests`（Swift Testing）无头覆盖约 90% 核心逻辑。持久化与系统本地能力（`GRDB.swift` v7 临时目录真实 WAL + PRAGMA + `FTS5 trigram`、本地 CAS `FileManager` + `ImageIO` 缩略图与 `CFStringTokenizer(zh_CN)`）一律直接测试真实实现，仅保留单个 `package` 级内部故障注入点覆盖 CAS 崩溃一致性，严禁为数据库包一层假 Repository；仅对 9 类真实 OS/外部能力定义协议接缝（`PasteboardClient`、`WorkspaceMonitor`、`AccessibilityProbe`、`PasteDelivery`、`LoginItemClient`、`Clock`/`Scheduler`、`PowerActivityController`、`HTTPClient`、`FileExistenceProbing`），其中 `AccessibilityProbe` 强制拆分 `axTrusted` 与 `postEventAccess`，`PasteDelivery` 强制拆为 `@MainActor` `KeyboardLayoutKeyCodeResolver` 与非隔离后台 `PasteEventPoster`（仅传 `CGKeyCode`），在 Swift 6 编译期根绝 macOS 15 后台调 TIS 崩溃。自动化验证限定为 `CvsCoreTests` 与极薄无头 `CvsAppTests`（私有 `NSPasteboard(name:)`、`@MainActor` TIS 真调、`.lproj` 键对等与 5 条 SwiftLint 红线），v1 明确不引入 XCUITest，将全屏 Space、中文 IME、多屏定位、跨宿主粘贴、TCC 重启自救与 App Nap 收口至 `docs/qa/release-checklist.md`；性能预算由独立 `-c release` CLI 工具 `CvsBench`（种子合成语料 + 生产 `OSSignposter` 四条热路径）在本机 Apple Silicon 硬验收，PR 共享 CI 仅保留防 `O(n²)`/`LIKE` 退化的宽护栏。

## Considered Options

- **为 GRDB / 文件系统抽象 Repository Mock 并将 Quick Panel 交互逻辑留在 SwiftUI View / AppKit 控制器内**：放弃。Mock 数据库会掩盖真实 SQLite PRAGMA、`ON DELETE CASCADE`、`FTS5 trigram`、WAL 并发锁与 `secure_delete` 缺陷，而留在 UI 层的状态机无法在无头 `swift test` 中确定性验证 `Esc` 四层、Hold-to-Cycle 与负坐标副屏几何。
- **在 PR CI 中引入 XCUITest 自动化与精确毫秒级性能硬门禁（如 `< 10 ms` 断言）**：放弃。非沙盒辅助功能 TCC、`NSPanel` 全屏叠加与中文 IME 候选窗在无头 Runner 中无法稳定复现，XCUITest 维护成本极高且极易误报；共享 GitHub Actions 虚拟机存在 2×–5× CPU 抖动，精确毫秒断言会频繁误杀正常 PR。
- **向 Git 提交大体积测试数据库或高分辨率截图样本**：放弃。会永久膨胀仓库体积；极小静态边界样本（`< 200 KB`）配合固定种子生成器即可 100% 复现 `1k/10k/50k` 规模与 30 MB / 16,385 px 超限场景。

## Consequences

- `CvsCoreTests` 与 `CvsAppTests` 在本机 CLT 与 PR CI 均保持数秒级零抖动运行，直接以真实 SQLite WAL、真实拼音分词与真实 `ImageIO` 锁住核心不变量，并借助 Swift 6 类型隔离与 SwiftLint 红线在编译与静态阶段堵死 macOS 15 已知崩溃与隐私日志泄漏。
- 明确要求所有发版与涉及存储/检索的改动须在 Apple Silicon 真机执行 `swift run -c release CvsBench` 核对量化预算，并在正式发版前人工走完约 10–15 分钟的 `docs/qa/release-checklist.md`。
