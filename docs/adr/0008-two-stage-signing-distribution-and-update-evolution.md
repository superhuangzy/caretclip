# 两阶段签名公证、开源直装分发与自动更新演进路线

`cvs` v1 以 **MIT License** 开源直装分发，并在架构与 CI 脚本层自第一天起解耦**签名公证模式（`SIGNING_MODE=adhoc|identity`）**与**更新检查服务（`UpdateCheckingService` 协议）**，按两阶段零返工演进。**阶段 1（首发 / 无付费 Apple Developer 账号）**采用由内向外 ad-hoc 签名（严禁 `codesign --deep`）、原生 `hdiutil`（`UDZO` 含 `/Applications` 软链）DMG + `ditto` ZIP + `SHA256SUMS.txt` 发布至 GitHub Releases，配套个人第三方 Homebrew Tap 自动发版（含 macOS 15 Sequoia 首次打开 `caveats` 与 `zap` 清理），应用内使用零依赖轻量 GitHub Releases API 检查器（启动延迟 30s、每 24h 带 `ETag` 后台静默检查、非抢焦菜单/设置提示并提供下载与 `brew upgrade` 指引，同时显式告知 ad-hoc 更新后须重授 **Accessibility Access**）。**阶段 2（购入 Developer ID 后）**直接切换 `Developer ID Application` + Hardened Runtime + `notarytool` + `stapler` + `spctl` 公证，无缝将 `UpdateCheckingService` 实现替换为 **Sparkle 2**（EdDSA `SUPublicEDKey` + `appcast.xml` + 剔除非沙盒 XPC），并在达到官方知名度门槛后提交至 `Homebrew/homebrew-cask`。

## Considered Options

- **阶段 1（ad-hoc 签名期）直接接入 Sparkle 2 实现静默自动更新**：放弃。尽管 Sparkle 2 源码在配置 EdDSA 时允许 ad-hoc 签名更新，但根据 Apple TN3127，ad-hoc 签名的 Designated Requirement 绑定于单次构建的二进制 CDHash，静默替换重启必然导致 TCC **Accessibility Access** 静默失效（系统设置仍显示已勾选而 `AXIsProcessTrusted()` 返回 `false`），同时失去 `gktool` 同 Team ID 预热校验并徒增打包重签复杂度，反而让用户误判为更新故障。
- **阶段 1 直接向官方 `Homebrew/homebrew-cask` 提交 Cask**：放弃。2026 年官方 `homebrew/cask` 已强制要求所有可评估应用通过默认 Gatekeeper 公证检查（未公证即触达 `:fails_gatekeeper_check` 弃用/移除机制，严禁借 `--no-quarantine` 绕过），且作者自提需满足 ≥ 225 stars（第三方 ≥ 75 stars）与 30 天仓库龄门槛。
- **阶段 1 在 CI 引入 `create-dmg` 渲染自定义背景窗口，或使用普通 `zip` / `codesign --deep`**：放弃。`create-dmg` 依赖 Finder AppleScript 在无头 CI 存在偶发挂起风险且品牌素材尚未定稿，原生 `hdiutil` 零依赖最稳妥；普通 `zip` 会破坏框架符号链接而 `codesign --deep` 会错误传播 entitlements 或漏签内嵌组件。

## Consequences

- 阶段 1 保持零第三方更新框架开销与诚实可控的用户预期：明确指引 macOS 15 Sequoia 用户通过「系统设置 → 隐私与安全性 → 仍要打开」或 `xattr -dr com.apple.quarantine` 放行，并在更新提示中前置告知重授 **Accessibility Access**，避免静默失效。
- 未来接入 Apple Developer ID（$99/年）时无需重构业务模块或打包架构，仅需补充 CI 证书/ASC API Key Secrets 并切换实现即可获得公证免拦截、跨版本保留 TCC **Accessibility Access** 与 Sparkle 2 一键无痛更新。
