# GRDB.swift 持久化、图片全外置 CAS 与大载荷优先紧预算淘汰

`cvs` v1 选用 `GRDB.swift` v7（`DatabasePool` + WAL + 系统 `libsqlite3` + `DatabaseMigrator`）作为本地持久化引擎：首次建库前显式配置 `page_size = 4096` 与 `auto_vacuum = INCREMENTAL`，每连接启用 `foreign_keys = ON`、`synchronous = NORMAL`、`busy_timeout = 5000`、`temp_store = MEMORY` 及 `secure_delete = ON`。存储采用明确分层——SQLite 主表仅存紧凑热元数据、展示摘要、拼音索引与 **File Snapshot** 路径元信息；仅 `<= 64 KB` 的 `PlainText` / `RichText` 载荷存入带 `ON DELETE CASCADE` 外键的独立子表；**全部 `Image` 原图（无视体积大小，100% 绝不入库）**与 `> 64 KB` 的大文本/富文本均以 `SHA-256` 内容寻址外置为本地文件（`blobs/<2hex>/<sha256>.<ext>`），数据库仅存相对路径及格式/尺寸/体积元信息，写入严格遵循「先原子写临时文件再 `rename` → 后提交 DB 事务」单向崩溃不变量；列表缩略图经 `ImageIO` 后台即时降采样（`<= 320 px`）写入可重建缓存目录（`thumbs/`），且主数据目录与缓存目录默认均标记 `isExcludedFromBackup = true`。**Retention Policy** 默认采用三维联合保护（`1,000` 条、默认不按天过期、普通历史独立计量 `1 GB` 磁盘预算，全部豁免 **Pinned Clip** 并以 `lastActivityAt` 统一排序与淘汰基准）；触发磁盘预算超限时优先按最旧顺序淘汰携带外置大文件的普通 **Clip** 且保底最新 1 条；手动删除单条或清空历史在存储串行协调器内同步立即删除引用归零的外置文件与缩略图（清空后即刻 `FTS5 optimize` + `incremental_vacuum` + `wal_checkpoint(TRUNCATE)`），后台自动淘汰则交由 10 分钟宽限期孤儿 GC 与分批 `incremental_vacuum(500)` 平滑回收。

## Considered Options

- **macOS 14 原生 `SwiftData`**：放弃。macOS 14 缺少 `#Index`、`#Unique` 与 `ModelContext.deleteHistory(_:)`，`ModelConfiguration` 无法配置 SQLite `auto_vacuum` / `secure_delete` / `WAL` 维护参数，且开源剪贴板标杆 `Maccy` 生产环境已暴露出级联淘汰产生 1.89 GB 孤儿行、470 万条无界 `ACHANGE` 历史表、2.16 GiB 不可回收空闲页与 macOS 15.8.x 断言静默闪退。
- **将小图片或全部二进制载荷内联存入 SQLite（或全量外置散文件、不建 SQLite 子表）**：放弃。图片二进制写入 SQLite 会引发 WAL 双写放大、溢出页污染缓存并令主库持续膨胀，因此全部 `Image` 强制外置、库内仅存路径；而 `<= 64 KB` 文本/富文本落在 SQLite 官方 4 KB 页基准优于 POSIX 散文件的 50–100 KB 甜蜜区（快 1.17×–2.26×、省 20% 空间），拆分独立子表兼顾读写效率与热主表紧凑度。
- **允许主数据目录纳入 Time Machine 备份，或磁盘超限时无差别 FIFO 淘汰全部普通 Clip**：放弃。本地明文存储下进 Time Machine 会导致用户手动删除的敏感 **Clip** 长期残留在外部备份快照中并引发高频 WAL 备份抖动；无差别 FIFO 则会在连续截图触达磁盘配额时把大量仅占不足 1 MB 的历史文本一并清空。

## Consequences

- SQLite 主库长期保持极小体积与亚毫秒级首屏索引查询，外置 CAS 写入单向不变量杜绝数据库悬挂路径指针（异常崩溃至多留下可被宽限期 GC 回收的孤儿文件）。
- 凭借 `secure_delete = ON`、手动删除/清空即时 unlink 与 WAL 截断及默认排除 Time Machine，已删除的敏感明文不会在本地活跃磁盘页或外部备份快照中滞留。
- 默认排除 Time Machine 意味着更换 Mac 时不会自动迁移 **Pinned Clip** 与历史数据；若后续版本需要跨机迁移，需通过显式导入/导出能力单独承接。
