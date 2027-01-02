# CaretClip

[English](README.md)

CaretClip 是常驻菜单栏的 macOS 剪贴板历史工具。按 **⇧⌘V** 在文字光标旁打开 Quick Panel，按正文、来源应用或拼音搜索，直接粘贴回原来的应用。支持 **macOS 14 Sonoma 及以上版本**，适用于 Apple 芯片和 Intel Mac。

<p align="center">
  <img src="docs/screenshots/quick-panel-zh-cn.png" width="748" alt="Quick Panel 计数旁有来源筛选按钮，左侧置顶周末出游计划，右侧以 61% 的比例预览帆船插画">
</p>

可记录纯文本、富文本、图片和文件列表。输入 `zsyh` 或 `zhaoshangyinhang` 即可找到「招商银行」。用空格分隔多个词，可按任意顺序组合搜索。

<details>
  <summary>查看拼音首字母搜索示例</summary>
  <p align="center">
    <img src="docs/screenshots/pinyin-zh-cn.png" width="392" alt="输入拼音首字母 zsyh 后，四条记录中的「招商银行」均已高亮，底栏提示按 ⌘Y 预览">
  </p>
</details>

| 按键 | 操作 |
| --- | --- |
| ↑ / ↓ 或 ⌃P / ⌃N | 选择上一条或下一条记录 |
| ⌘↑ / ⌘↓ 或 Home / End | 跳到第一条或最后一条记录 |
| Tab / ⇧Tab | 在「全部、文本、图片、文件、已置顶」之间正向或反向切换 |
| ⌥A | 只看打开面板前正在使用的应用，再按一次取消 |
| ⌘Y | 开关侧边预览，搜索时也可用 |
| 搜索框为空时按空格 | 短按开关预览，长按临时查看 |
| ⌘G / ⇧⌘G | 在文本或文件预览中跳到下一处或上一处命中 |
| ⌥↑ / ⌥↓ 或 Page Up / Page Down | 在预览中逐步滚动或翻页 |
| ⌘= 或 ⇧⌘= / ⌘- / ⌘0 | 在图片预览中放大、缩小或切换适配与细节视图 |
| Enter / ⇧Enter | 原样粘贴或以纯文本粘贴。选中文件时，⇧Enter 输出原始路径 |
| ⌘1–9 / ⇧⌘1–9 | 按编号原样复用记录或输出纯文本 |
| ⌘Enter | 默认操作为「仅复制」时单次粘贴 |
| ⌘C | 优先复制搜索框或预览中的文字选区，否则复制当前记录 |
| ⌥P / ⌥⌫ | 切换置顶或删除当前记录（删除置顶记录前会先确认） |
| ⌘, | 打开设置 |
| 搜索框为空时按 ⌫ | 移除来源胶囊 |
| Esc | 每次退出一层，依次取消组词或关闭字符选择器、撤销删除确认、关闭预览、清空文字、移除来源胶囊、收起面板 |

## 按应用筛选

试试 `app:safari 发票`、`app:"Visual Studio Code" error` 或 `app:未知`。名称、全拼、首字母或应用标识符片段可同时匹配多个应用，多个 `app:` 以最后一个为准。要限定一个应用，可打开结果计数旁的「按来源筛选」菜单，点击底栏的应用名，或按 **⌥A**。重复复制同一条记录会保留首次来源。

点选来源会替换输入框内的 `app:` 条件，保留其他搜索词。输入新的非空 `app:` 值会替换来源胶囊。选择「全部来源」可清除来源条件。来源可以与分类组合，关窗即清空搜索、来源和分类。

使用默认快捷键时，按住 **⇧⌘** 并重复按 **V** 可连续切换记录，松手即粘贴。切换过程中更改搜索词或筛选条件，会取消本次松手粘贴。

## 预览命中位置与截图

列表会高亮正文、拼音对应的汉字、文件路径和应用名。长文本显示命中附近的内容。按 **⌘Y** 打开锁定预览并定位首处命中，预览会跟随选中项。按 **⌘G** 或 **⇧⌘G** 在前 1,000 处命中间循环跳转。搜索框有文字时，即使只有 `app:`，按空格也会输入空格。要关闭悬停预览，可选择「设置 → 行为与快捷键 → 侧边预览 → 仅键盘（空格 / ⌘Y）」。

切到「图片」可查看更宽的缩略图。长截图按宽度适配，从顶部展开。滚动或拖动可平移。使用顶栏按钮、键盘或按住 **⌘** 转动滚轮或双指滚动，最高可放大到 400%。双击、点击百分比或按 **⌘0** 可在适配与 100% 间切换，适配已接近 100% 时切至 200%。触控板捏合与智能缩放手势仍由前台应用处理。

## 安装

**DMG** — 下载同一版本的 `CaretClip-<version>-universal.dmg` 和 `SHA256SUMS.txt`。用 `shasum -a 256` 计算 DMG 的校验和，与文件中的对应行核对。打开映像，将 CaretClip 拖入「应用程序」，推出映像后启动安装好的应用。[GitHub Releases](https://github.com/superhuangzy/caretclip/releases/latest)

**Homebrew** — 通过项目的 [Tap](https://github.com/superhuangzy/homebrew-tap) 安装。

```sh
brew install --cask superhuangzy/tap/caretclip
```

### macOS 15 Sequoia 首次打开

CaretClip 采用本地 ad-hoc 签名，尚未经过 Apple 公证。若首次尝试打开时被系统拦截，请先确认下载来源可信，再进入「系统设置 → 隐私与安全性」，找到 CaretClip，点击「仍要打开」并确认「打开」。[Apple 官方指引](https://support.apple.com/zh-cn/102445)

### 从 v1.0.x 升级

升级会保留历史、置顶和已有全局快捷键，主动清空的键仍为空。原有全局键可能优先占用 **⌥A**、**⌘Y** 或 **⌘G**，可在「设置 → 行为与快捷键」中改绑。在「面板内快捷键」中可录制、清空或恢复「仅看当前前台应用」的默认键，该快捷键仅在面板打开时生效。设置或恢复默认时才检查冲突，冲突时保留原值。[v1.1.0 发布说明](docs/releases/v1.1.0.md)

升级时用新版 DMG 替换应用，或运行 `brew upgrade --cask superhuangzy/tap/caretclip`。本地签名变化可能让原有辅助功能授权失效。若自动粘贴失效，在 CaretClip「设置 → 通用」里选择「重置授权并打开系统设置」，在「辅助功能」中重新勾选 CaretClip。若提示需要重启，点击「立即重启生效」。

## 权限与隐私

- **辅助功能按需开启。** 授权后可跟随文字光标并自动粘贴。跳过授权也可采集、搜索和复制，热键会在鼠标附近唤起面板。选定记录后在目标应用按 ⌘V 即可粘贴。复用的记录会成为当前剪贴板内容。
- **剪贴板访问单独控制。** 在 macOS 15.4 及以上版本遇到拒权时，可到「系统设置 → 隐私与安全性 → 从其他 App 粘贴」允许 CaretClip。旧历史仍可检索，恢复后会跳过拒权或暂停期间的复制。
- **历史以明文保存在本机。** 应用在 App Sandbox 外运行。正文、图片和文件路径保存在 `~/Library/Application Support/io.github.superhuangzy.caretclip/`，缩略图位于 `~/Library/Caches/io.github.superhuangzy.caretclip/`。两个目录均排除在时间机器备份之外。文件记录保存路径引用，粘贴原文件需要原路径仍有效。
- **控制采集范围。** CaretClip 跳过带保密、临时或远程标记的内容，默认忽略常见密码管理应用，可在「设置 → 隐私」调整。浏览器密码扩展、macOS 15 菜单栏「密码」弹窗和 macOS 14 系统设置的密码面板可能缺少隐私标记或准确来源。建议优先使用自动填充，或在复制敏感内容前按住 ⌥ 点菜单栏图标暂停记录，也可选择「仅忽略下一次复制」。
- **普通历史**默认上限为 1,000 条和 1 GB，默认永久保留。置顶记录免于自动淘汰和常规清空。在「设置 → 存储」中可调整上限或清空含置顶在内的全部记录。
- **更新检查**最早在启动 30 秒后访问 GitHub Releases，之后每天检查。请求包含版本号，剪贴板内容留在本机。可在「设置 → 关于与诊断」关闭自动检查。

<p align="center">
  <img src="docs/screenshots/storage-zh-cn.png" width="628" alt="存储设置显示普通历史上限为 1,000 条、永久保留、磁盘预算为 1 GB，置顶记录单独统计">
</p>

## 无 Xcode 的本机开发

在 Apple 芯片 Mac 上安装带 Swift 6.1.2 的 Command Line Tools（CLT），从仓库根目录运行。CLT 构建从 SwiftPM 默认的 `.build/checkouts` 读取锁定版本的 KeyboardShortcuts 源码并使用其 AppKit 录制控件。请保持默认 `.build` 路径，运行开发版期间保留该目录，供 SwiftPM 回退查找资源包。

```sh
swift build
swift test
./Scripts/package-dev-app.sh
open .build/CaretClip-Dev.app
swift run -c release CaretClipBench
```

CaretClip Dev 使用独立的 `.dev` Bundle ID、数据目录和权限记录。安装 Xcode 16.4 和 XcodeGen 后，可用 `SIGNING_MODE=adhoc ./Scripts/release-archive.sh .build/release` 本地验证 Universal 安装包。手动运行 Release 工作流可得到已校验的安装包、Cask 和基准报告。[发版清单](docs/qa/release-checklist.md) · [MIT 许可证](LICENSE)
