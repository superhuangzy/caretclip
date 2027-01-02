import AppKit
import CaretClipCore
import SwiftUI

// MARK: - Visually Distinct Floating Prototype Switcher & Telemetry Control Deck

struct PrototypeDeckView: View {
    unowned let controller: PrototypeController

    private var store: PrototypeStore { controller.store }
    private var tel: PrototypeTelemetry { store.telemetry }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Primary Variant Switcher (◀ Thumbnail Variant ▶) + Highlight Variant + Theme + Accent
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Text("PROTOTYPE")
                        .font(.system(size: 9, weight: .heavy, design: .monospaced))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.yellow, in: Capsule())

                    Button {
                        store.thumbnailVariant = store.thumbnailVariant.previous()
                        store.updatePanelMetrics()
                        tel.log("切换缩略图方案 → \(store.thumbnailVariant.shortName)")
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 20, height: 22)
                            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                    }

                    Text(store.thumbnailVariant.shortName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(minWidth: 168)
                        .padding(.horizontal, 6)
                        .frame(height: 22)
                        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))

                    Button {
                        store.thumbnailVariant = store.thumbnailVariant.next()
                        store.updatePanelMetrics()
                        tel.log("切换缩略图方案 → \(store.thumbnailVariant.shortName)")
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 20, height: 22)
                            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                    }
                }

                Divider().frame(height: 16).overlay(Color.white.opacity(0.2))

                // Highlight Selected-Row Contrast Switcher
                HStack(spacing: 4) {
                    Text("选中高亮:").font(.system(size: 10)).foregroundStyle(.white.opacity(0.65))
                    ForEach(HighlightVariant.allCases) { v in
                        let on = store.highlightVariant == v
                        Button {
                            store.highlightVariant = v
                            tel.log("选中行高亮 → \(v.shortName)")
                        } label: {
                            Text(v == .antiPattern ? "❌25%" : v.rawValue)
                                .font(.system(size: 10, weight: on ? .bold : .medium, design: .monospaced))
                                .padding(.horizontal, 6)
                                .frame(height: 20)
                                .background(on ? Color.yellow : Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                                .foregroundStyle(on ? .black : .white)
                        }
                    }
                }

                Divider().frame(height: 16).overlay(Color.white.opacity(0.2))

                // Appearance Switcher
                HStack(spacing: 3) {
                    ForEach(AppearanceMode.allCases) { mode in
                        let on = store.appearanceMode == mode
                        Button {
                            store.appearanceMode = mode
                            controller.applyAppearance()
                        } label: {
                            Text(mode.label)
                                .font(.system(size: 10, weight: on ? .semibold : .regular))
                                .padding(.horizontal, 6)
                                .frame(height: 20)
                                .background(on ? Color.white : Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                                .foregroundStyle(on ? .black : .white)
                        }
                    }
                }

                Spacer(minLength: 4)

                Button {
                    controller.quitApp()
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 22, height: 22)
                        .background(Color.red.opacity(0.45), in: Circle())
                }
                .help("退出原型程序")
            }

            // Row 2: Variant Description + Accent Color Dots + Fine Toggles + Mode Switch
            HStack(spacing: 8) {
                Text(store.thumbnailVariant.detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)

                Spacer(minLength: 4)

                // 8 Accent Color Simulator Dots
                HStack(spacing: 4) {
                    Text("强调色:").font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.6))
                    ForEach(AccentPreset.allCases) { preset in
                        let on = store.accentPreset == preset
                        Button {
                            store.accentPreset = preset
                            tel.log("模拟系统强调色 → \(preset.label)")
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(preset == .system ? Color.accentColor : preset.color)
                                    .frame(width: 13, height: 13)
                                if on {
                                    Circle().strokeBorder(Color.white, lineWidth: 1.5).frame(width: 17, height: 17)
                                }
                            }
                        }
                        .help(preset.label)
                    }
                }

                Divider().frame(height: 14).overlay(Color.white.opacity(0.2))

                deckToggle(store.extremeAspectCrop.label, active: store.extremeAspectCrop == .topFill) {
                    store.extremeAspectCrop = store.extremeAspectCrop == .fit ? .topFill : .fit
                }
                deckToggle("描边+棋盘", active: store.showThumbnailChrome) {
                    store.showThumbnailChrome.toggle()
                }
                deckToggle("高对比下划线", active: store.increasedContrast) {
                    store.increasedContrast.toggle()
                }
                deckToggle("捏合Local转发", active: store.forwardMagnifyViaLocalMonitor) {
                    store.forwardMagnifyViaLocalMonitor.toggle()
                    tel.log("LocalMonitor .magnify 转发 = \(store.forwardMagnifyViaLocalMonitor)")
                }
                deckToggle(store.ephemeralMode ? "真实失焦态 (⌥⇧P唤起)" : "常驻对比态", active: store.ephemeralMode, highlightColor: .orange) {
                    controller.toggleEphemeralMode()
                }
            }

            // Row 3: 1-Click Scenario Presets
            HStack(spacing: 5) {
                Text("快捷场景:").font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.65))
                presetButton("🖼 缩略图全景") { controller.applyPreset(.thumbnailOverview) }
                presetButton("🖼 图片筛选态") { controller.applyPreset(.imagesFilter) }
                presetButton("📜 1200×12000 长图") { controller.applyPreset(.longScreenshot) }
                presetButton("📱 9:16 竖图") { controller.applyPreset(.mobilePortrait) }
                presetButton("🧪 透明PNG") { controller.applyPreset(.transparentPNG) }
                presetButton("🔍 拼音 zsyh") { controller.applyPreset(.pinyinZSYH) }
                presetButton("📄 深层长文+⌘G") { controller.applyPreset(.deepDocCentering) }
                presetButton("🎨 富文本RTF") { controller.applyPreset(.richTextPreview) }
                presetButton("⚡ 1000+压测") { controller.applyPreset(.thousandStress) }
                presetButton("🏷 来源筛选") { controller.applyPreset(.sourceFilterDemo) }
                presetButton("🧩 路径/来源/Unicode") { controller.applyPreset(.unicodeAndPath) }
            }

            Divider().overlay(Color.white.opacity(0.16))

            // Row 4: Live Hardware Telemetry Strip
            HStack(spacing: 12) {
                telemetryBadge("NSApp.isActive", value: tel.appIsActive ? "true" : "false (非激活✓)", good: !tel.appIsActive)
                telemetryBadge("宿主", value: tel.frontmostHostName)
                telemetryBadge("Key窗", value: tel.keyWindowName)
                telemetryBadge("面板高/可见", value: "\(Int(tel.panelHeight))pt · \(tel.visibleRowsEstimate)")
                telemetryBadge("预览态", value: ".\(tel.previewMode.rawValue)\(tel.isInteracting ? " 🔒交互锁" : "")")
                telemetryBadge("缩放", value: "\(tel.zoomScalePercent)% · \(tel.zoomFramingMode)")
            }

            HStack(spacing: 12) {
                telemetryBadge("触控板捏合路由", value: "\(tel.lastMagnifyRoute) (直:\(tel.magnifyEventsDirect) 转:\(tel.magnifyEventsForwarded) 仅宿主:\(tel.magnifyEventsGlobalOnly) 智能:\(tel.smartMagnifyCount))", good: tel.magnifyEventsGlobalOnly == 0)
                telemetryBadge("惯性拦截", value: "\(tel.blockedMomentumCount)")
                telemetryBadge("Esc层", value: tel.lastEscLayer)
                telemetryBadge("TK2居中", value: tel.lastScrollCenterError)
                telemetryBadge("解码", value: tel.lastDecodeSummary)
            }

            if !tel.events.isEmpty {
                HStack(spacing: 8) {
                    Text("实时日志:").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.yellow.opacity(0.9))
                    Text(tel.events.prefix(2).joined(separator: "   |   "))
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(red: 0.09, green: 0.10, blue: 0.13).opacity(0.94), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.yellow.opacity(0.45), lineWidth: 1))
        .foregroundStyle(.white)
        .buttonStyle(.plain)
    }

    private func deckToggle(_ title: String, active: Bool, highlightColor: Color = .cyan, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: active ? .semibold : .regular))
                .padding(.horizontal, 6)
                .frame(height: 19)
                .background(active ? highlightColor.opacity(0.28) : Color.white.opacity(0.10), in: Capsule())
                .overlay(Capsule().strokeBorder(active ? highlightColor.opacity(0.8) : .clear, lineWidth: 0.75))
                .foregroundStyle(active ? .white : .white.opacity(0.72))
        }
    }

    private func presetButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: .medium))
                .padding(.horizontal, 6)
                .frame(height: 20)
                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(.white.opacity(0.92))
        }
    }

    private func telemetryBadge(_ label: String, value: String, good: Bool? = nil) -> some View {
        HStack(spacing: 3) {
            Text(label + ":")
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.55))
            Text(value)
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(good == true ? Color.green : good == false ? Color.orange : Color.white.opacity(0.92))
                .lineLimit(1)
        }
    }
}
