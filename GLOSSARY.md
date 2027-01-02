# CaretClip

macOS 原生轻量剪贴板历史工具的核心领域词汇表，统一产品设计、架构规格与 Swift 代码中的领域概念。

## 核心条目与内容

**Clip**:
一条被采集并保存的剪贴板历史记录，由唯一的 **Clip Kind**、规范化的 **Clip Payload**、**Clip Source** 与 **Content Fingerprint** 构成。
_Avoid_: Item, Record, Entry, HistoryItem

**Clip Kind**:
一条 **Clip** 的唯一规范主类型，分为 `PlainText`、`RichText`、`Image` 与 `FileList` 四类。
_Avoid_: Type, Format, Category

**Clip Payload**:
一条 **Clip** 所持有的规范化内容载体，包含主内容表示、供检索与去格式粘贴使用的纯文本投影以及轻量展示摘要。
_Avoid_: Content, Data, PasteboardData

**File Snapshot**:
**Clip Kind** 为 `FileList` 时，为单个文件或文件夹在采集瞬间记录的不可变路径与类型元信息；不包含文件实体内容，也不持久化实时存在状态。
_Avoid_: FileRecord, FileCopy, Attachment

**Clip Source**:
一条 **Clip** 首次入库时的来源，分为已知本地应用或未知来源。重复复制合并时保留首次归属。
_Avoid_: Origin, App, Sender

**Pinned Clip**:
带有置顶标记的 **Clip**，与普通历史分区呈现，且免疫自动淘汰与常规清空历史操作。
_Avoid_: Favorite, Starred, Bookmark

**Content Fingerprint**:
由一条 **Clip** 的 **Clip Kind** 与规范化 **Clip Payload** 唯一导出的内容标识，用于识别重复复制并合并为同一条 **Clip**。
_Avoid_: Hash, Digest, Checksum

## 采集与隐私边界

**Capture State**:
剪贴板采集器的运行状态，严格区分为正常采集、用户主动触发的 **Capture Pause** 以及系统权限阻断态。
_Avoid_: MonitorStatus, RecordingFlag

**Capture Pause**:
由用户主动触发的临时中止采集状态，包含手动暂停、定时自动恢复与仅忽略下一次复制三种形态。
_Avoid_: Privacy Mode, Mute, Disabled

**App Exclusion**:
由默认预设或用户维护的本地应用忽略规则，命中该规则的应用产生的复制不会被采集为 **Clip**。
_Avoid_: Blacklist, Blocked App, Ignored App

## 弹层与粘贴链路

**Quick Panel**:
在文本光标或降级锚点处瞬时唤起的非激活剪贴板历史面板，用于检索、预览并选定 **Clip**，失焦或完成操作后即刻收起。
_Avoid_: Popup, Popover, Overlay, FloatingWindow, QuickMenu

**Placement Anchor**:
决定 **Quick Panel** 唤起位置的确定性屏幕几何参照，按精确文本光标、紧凑单行输入控件、鼠标指针与活动窗口或屏幕中心四级降级解析。
_Avoid_: PopupPosition, CaretPoint, AnchorPoint, WindowOrigin

**Paste Action**:
用户在 **Quick Panel** 中选定一条 **Clip** 后触发的输出语义，区分为原样粘贴、去格式纯文本粘贴与仅写回剪贴板三种。
_Avoid_: Action, Mode, PasteMode, OutputMode

**Accessibility Access**:
系统授予本应用的辅助功能与事件投递能力状态，仅决定 **Quick Panel** 的文本光标定位与自动粘贴是否可用，与 **Capture State** 相互独立。
_Avoid_: PermissionFlag, AutomationPermission, CaptureAccess

## 检索与生命周期

**Clip Filter**:
**Quick Panel** 中与 **Source Filter** 及关键词检索正交组合的候选收窄条件，按面向用户的归并内容类别（全部、文本、图片、文件）或 **Pinned Clip** 状态筛选 **Clip**，面板关闭时自动复位。
_Avoid_: CategoryTab, KindTab, SearchFilter, Scope

**Source Filter**:
**Quick Panel** 中按 **Clip Source** 收窄候选 **Clip** 的条件，可与 **Clip Filter** 和关键词检索组合，面板关闭时自动复位。同一时间只生效一个来源条件，点选时限定一个来源，输入来源关键词时可匹配多个来源。
_Avoid_: AppFilter, OriginFilter, SourceScope, SourceToken

**Retention Policy**:
定义普通未置顶 **Clip** 自动淘汰边界的规则组合，由条数上限、保留期限与存储空间预算构成，**Pinned Clip** 严格免疫。
_Avoid_: CleanupRule, ExpiryConfig, HistoryLimit, GCConfig
