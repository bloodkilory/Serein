# Serein v0.2.0 推广与发布物料包

- **官方主页（中文）**：`https://bloodkilory.github.io/Serein/`
- **官方主页（English）**：`https://bloodkilory.github.io/Serein/en/`
- **GitHub 仓库**：`https://github.com/bloodkilory/Serein`
- **下载直链**：`https://github.com/bloodkilory/Serein/releases/download/v0.2.0/Serein-0.2.0-macOS-universal.dmg`
- **社交分享预览图**：`docs/assets/og-preview.png`（1200×630 PNG）

## 前置检查提示

- [ ] 若计划提交 **Awesome Mac** 或开源社区列表，请先确认并补充仓库根目录的 `LICENSE` 文件（目前仓库未声明开源协议）。
- [ ] 当前 `v0.2.0` 已用 `Developer ID Application`（Hardened Runtime + 时间戳）签名，尚未经过 Apple 公证；配置 `notarytool` 凭证后完成公证可进一步降低首次打开拦截率。
- [ ] 若要接入 Google Search Console，请在验证站点后将对应 `google-site-verification` meta 标签填入 `docs/index.html` 与 `docs/en/index.html` 并提交 `sitemap.xml`。

---

## 1. Awesome Mac PR 草稿（参考 `ScrCtl` PR #6183 格式）

> **前置条件**：补充 `LICENSE` 后提交至 `jaywcjlove/awesome-mac` 的 **System Maintenance** / **Menu Bar** 分类（按字母序插在 `README.md`、`README-zh.md` 等对应文件）。

**Title**:
`Add Serein to Menu Bar / System Utilities`

**Body**:
```markdown
Adds [Serein](https://bloodkilory.github.io/Serein/en/) ([GitHub](https://github.com/bloodkilory/Serein)) to the utilities list in alphabetical order.

Serein is a free, lightweight native SwiftUI + AppKit menu bar utility for macOS 13+ (Apple Silicon & Intel Universal binary, ~8.4 MB DMG, local-only, no telemetry):
- 49 pt live startup disk ring & 10-segment memory gauge in the menu bar
- Memory reclaim via authorized `purge` plus process-tree memory ranking
- Drag-and-drop smart app uninstaller with precise residue matching and shared-updater protection
- Streaming junk cleaner using actual allocated disk blocks and safe Trash-first defaults
- Native `VisibleCC` menu bar icon hider with one-click relaunch and termination guard

I'm the author.
```

---

## 2. 中文社区首发（V2EX / 少数派 / 即刻 / X）

**标题建议**：
`做了个安静的原生 macOS 菜单栏工具 Serein：磁盘内存仪表、清理内存、强力卸载、垃圾清理和原生隐藏状态栏图标`

**正文**：
```text
最近把自用的 macOS 菜单栏工具 Serein 更新到了 v0.2.0，顺手按 Apple HIG（2026）重新打磨了一遍界面和无障碍细节。

它只有 8.4 MB，纯 SwiftUI + AppKit 原生构建（兼容 macOS 13+，Apple Silicon / Intel 通用），无 Electron、无遥测，弹窗收起后会主动释放视图和图标缓存。

主要功能：
1. 49 pt 菜单栏实时仪表：左环看启动盘容量（85% 橙、92% 红），右十格看物理内存，居中矢量百分比。
2. 清理内存：经管理员授权低优先级跑系统 purge，下面按主进程 + 子进程树汇总内存排行，方便安全退出大户应用。
3. 强力卸载：直接拖入 .app 就能识别缓存、偏好、容器、App Group、启动项等残留，同时跳过共享更新器避免误删。
4. 垃圾清理：后台流式扫描浏览器/开发工具缓存、Xcode DerivedData 与真机调试符号、模拟器设备、轮转日志和逐字节校验的重复安装包；按实际磁盘分配块统计（避免稀疏文件虚报），默认只勾选安全「推荐」项并移到废纸篓。
5. 状态栏隐藏（v0.2.0 新增）：通过 macOS 原生 NSStatusItem VisibleCC 偏好隐藏非沙盒第三方图标，无需注入进程或关 SIP，支持一键重启生效，退出时也会自动守护防止应用清空偏好；沙盒应用会直达系统设置开关。

项目主页：https://bloodkilory.github.io/Serein/
GitHub / 下载：https://github.com/bloodkilory/Serein/releases/latest
（注：已用 Developer ID Application 证书签名，暂未公证；界面目前为简体中文。）

欢迎提建议或报 Bug！
```

---

## 3. 英文社区首发（Reddit `r/macapps` / Hacker News `Show HN`）

**Title (`Show HN` / `r/macapps`)**:
`Show HN: Serein – A lightweight native macOS menu bar monitor, cleaner, uninstaller, and icon hider`

**Body**:
```text
I built Serein, a small native SwiftUI + AppKit menu bar utility for macOS 13+ (Apple Silicon & Intel Universal, 8.4 MB DMG, local-only, no Electron, no telemetry).

What it combines in one quiet popover (which tears down its view controller and icon cache when closed):
- 49 pt live menu bar gauge: startup disk ring + 10-segment physical memory meter
- Memory reclaim via authorized `purge` plus process-tree memory ranking
- Drop-in smart app uninstaller with precise residue matching while skipping shared updaters
- Streaming junk cleaner counting actual allocated disk blocks (no sparse-file inflation) and defaulting to Trash + safe recommended items
- Native `VisibleCC` menu bar icon hider (no injection, no SIP changes) with one-click relaunch and a termination guard so Electron/Qt apps don't wipe the flag on quit

Note: the app UI is currently in Simplified Chinese, and v0.2.0 is Developer ID signed (Hardened Runtime + timestamp) though not yet notarized.

Website: https://bloodkilory.github.io/Serein/en/
GitHub & Releases: https://github.com/bloodkilory/Serein/releases/latest

Feedback and bug reports are welcome!
```
