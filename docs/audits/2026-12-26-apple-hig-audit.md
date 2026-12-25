# Serein Apple HIG（2026 版）检查与整改报告

- **检查日期**：2026-12-26
- **检查范围**：`Sources/MenuPanel.swift`、`Sources/MotionViews.swift`、`Sources/PermissionGuidePanel.swift`、`Sources/AppMain.swift`、`Sources/StatusGlyph.swift` 及 `Info.plist`
- **目标版本**：`0.2.0`（`CFBundleVersion` = `2`，最低系统要求 macOS 13.0，编译 SDK macOS 27.2）
- **运行环境**：macOS 27.2.1（26B131），Swift 6.4.2

## 一、检查发现与整改明细

| 严重度 | 模块 / 位置 | 问题说明 | 整改措施 |
| --- | --- | --- | --- |
| 高 | `MenuPanel.swift`、`PermissionGuidePanel.swift`、`MotionViews.swift` | 弹窗与授权浮窗在 `.thickMaterial` 上叠加了 75%–88% 不透明底色，导致界面发闷、缺少原生通透层次，且未响应「减少透明度」和「增强对比度」 | 抽取共享 `SereinSurfaceBackground`，使用 `.regularMaterial` + `0.62`（浅色）/ `0.56`（深色）轻 tint，在保持文字可读性的同时呈现柔和通透感；响应 `accessibilityReduceTransparency` 自动切换实色底；在 `Color.sereinSecondary`、`GlassCardModifier`、`AccentSwitchToggleStyle`、`SubtlePillButtonStyle` 中适配增强对比度 |
| 高 | `MenuPanel.swift`（`menuBarResultBanner`） | 「状态栏隐藏」页结果横幅和页脚同时出现两个 `ProminentFillButtonStyle` 蓝色主按钮，违背「同屏仅一个主按钮」原则 | 未选中其它项时页脚承担唯一主按钮「重启生效 (N)」；存在其它勾选项时，横幅内按钮降级为 `SubtlePillButtonStyle` |
| 高 | `PermissionGuidePanel.swift` | 浮窗采用透明标题栏与 `.closable`，但顶部仅留 `14 pt` 内边距，标题靠近红绿灯关闭按钮；窗口宽 `304 pt` 导致底部「等待拖入… / 访达显示 / 打开授权页」拥挤且按钮高度不一致（`24 pt` vs `29 pt`）；缺少 `Esc` 关闭与拖拽图标无障碍说明 | 调整浮窗为 `336×392 pt`，顶部留白增至 `28 pt` 避开关闭按钮；状态指示独立成行，底部按钮统一为 `29 pt` 高度；新增 `EscapeClosablePanel` 与 `.cancelAction` 支持；为 `DraggableBundleNSView` 补充无障碍角色、标签与操作提示 |
| 中 | `MenuPanel.swift`、`MotionViews.swift` | `CategoryHeaderView`（「推荐」）、`CandidateRowView`（「永久删除」「需管理员」）、`MenuBarHideRowView` 状态徽章使用 `9.5 pt` 字号，低于 macOS HIG 建议最小可读字号 `10 pt` | 统一提升至 `10 pt`；将 `24×24` / `40×40` 应用图标连续圆角统一到 macOS ~22.5% 比例（`5.5 pt` / `9 pt`，`style: .continuous`） |
| 中 | `MenuPanel.swift`（`menuBarPanel`、`overview`、`footer`） | 「状态栏隐藏」搜索栏左侧输入框高 `29 pt`，右侧刷新与「系统设置」按钮为 `24 pt` 偏矮；新增第 4 个入口行后首页高度仍为 `470 pt` 偏紧；页脚固定 `height: 56` 在两行文案时偏局促 | 搜索栏工具按钮统一为 `29 pt` 高度；首页默认高度微调至 `478 pt`（提示态 `514 pt`），菜单栏页调整至 `528 pt`；页脚改为 `minHeight: 56` + 纵向内边距；所有主列表 `ScrollView` 增加 macOS 26+ `.scrollEdgeEffectStyle(.soft, for: .all)`（低版本自动降级） |
| 中 | `MenuPanel.swift`、`MotionViews.swift` | 多处装饰图标未标记 `.accessibilityHidden(true)`；「状态栏隐藏」搜索清除按钮和结果横幅关闭按钮缺失无障碍标签；`StorageBreakdownBar` 分段点击未暴露 `.isButton` 与 `.accessibilityAction`；列表行 `.onTapGesture` 缺少无障碍操作；菜单栏隐藏列表缺少右键菜单与路径提示 | 逐项补齐 `.accessibilityHidden(true)`、`.accessibilityLabel`、`.help`、`.accessibilityAddTraits(.isButton)` 与 `.accessibilityAction`；为 `MenuBarHideRowView` 与沙盒应用行补齐「在访达中显示」「拷贝 Bundle ID」右键菜单；顶栏 `ellipsis.circle` 弃用 `.foregroundColor` 改用 `.foregroundStyle` |

## 二、验证结果

- **核心逻辑检查**：执行 `./scripts/check.sh`，退出码 `0`，输出 `通过：卸载归属、符号链接、目录替换、重复安装包、诊断日志、逐项移动、语义命名、流式扫描、可退出应用过滤、菜单栏原生隐藏规则、对比度和监控数据。`
- **本地构建与稳定签名**：执行 `./scripts/build.sh`，退出码 `0`，使用钥匙串 `Apple Development` 证书并开启 `--options runtime` 签名，`codesign --verify --strict --deep` 通过。
- **本机替换安装与实景截图验收**：停止旧进程、替换 `/Users/xtt/Applications/Serein.app`（`0.2.0`）并后台启动；通过辅助功能触发打开真实 `NSPopover`（macOS 27.2.1，窗号 `15236`），使用 `screencapture` 实拍核验首页浅色通透度、4 行菜单排布与底部留白，检查后正常收起弹窗。
- **未覆盖项**：由于 macOS `NSPopover` 不出现在 `AXWindows` 列表中，本次未通过后台自动化直接点进子页面实拍深色模式与授权浮窗运行态；这些页面已通过静态代码审查与完整编译签名确认。
