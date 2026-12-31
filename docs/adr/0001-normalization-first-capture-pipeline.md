# 采集端零读取前置过滤与四级单主类型归一化

剪贴板采集器在读取任何 `NSPasteboard` 内容字节前，强制先完成 **Capture State**、顶层 `pasteboard.types` 标记与 **App Exclusion** 检查；通过后再按 `FileList > RichText > Image > PlainText` 固定优先级将原始多类型剪贴板折叠为单一规范 **Clip Kind** 与 **Clip Payload**。具体包括：仅采集已落盘的 `public.file-url`（绝不兑现 `NSFilePromiseReceiver`）、`RichText` 保留存在的 `public.rtf` 与 `public.html` 及纯文本投影（缺失 `.string` 时用本地无网络剥离器提取 HTML 文本，绝不后台调用 WebKit，且屏蔽 `com.apple.webarchive` / `com.apple.flat-rtfd` / Word `ObjectLink`）、`Image` 按 `PNG > HEIC > JPEG > WebP > TIFF` 仅存单一规范表示（仅 TIFF 转 PNG）、单条超限（文本/富文本 10 MB、图片 30 MB 或单边 16,384 px、文件引用 1,000 个）直接跳过不截断，并无条件忽略 `com.apple.is-remote-clipboard`。

## Considered Options

- **原样持久化全部剪贴板类型（如 Maccy 模式）**：放弃。盲目读取和保存全部 UTI 会触发 Adobe InDesign / Excel 惰性 Promise 崩溃或卡顿、同时存储 PNG 与 30–60 MB 未压缩 TIFF 导致存储膨胀，且迫使去重逻辑维护不断膨胀的易变元数据黑名单。
- **后台兑现 `NSFilePromiseReceiver` 以支持 Photos / Mail 文件**：放弃。主动兑现会在用户未实际粘贴时触发 GB 级导出或 iCloud 下载，且读取 `com.apple.pasteboard.promised-suggested-file-name` 存在进程无限挂起风险。
- **超限内容截断入库**：放弃。截断会直接破坏 RTF/HTML/图片二进制结构，对纯文本也会造成用户误以为完整粘贴实则丢失后半段的静默数据损坏。

## Consequences

- 彻底规避惰性 Promise 阻塞/崩溃、WebKit 主线程死锁与外链追踪像素请求、截图双份存储膨胀，并使 **Content Fingerprint** 天然免疫应用动态元数据、支持稳定 `O(1)` 去重。
- 明确舍弃了应用专有非标准剪贴板格式（如 Keynote 幻灯片节点、Figma 矢量对象内部类型）的无损回贴能力，以及跨设备 Universal Clipboard 采集能力。
