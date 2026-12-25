<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/icon-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/icon.png">
  <img alt="Serein 应用图标" src="docs/assets/icon.png" width="112" height="112">
</picture>

# Serein

原生 SwiftUI + AppKit 打造的轻量级 macOS 菜单栏工具  
启动盘与内存实时监控 · 清理内存 · 强力卸载 · 垃圾清理

<p>
  <a href="https://github.com/bloodkilory/Serein/releases/latest">
    <img alt="最新版本" src="https://img.shields.io/github/v/release/bloodkilory/Serein?style=flat-square&color=1757B8&label=Release">
  </a>
  <img alt="系统要求" src="https://img.shields.io/badge/macOS-13.0%2B-333333?style=flat-square&logo=apple&logoColor=white">
  <img alt="架构支持" src="https://img.shields.io/badge/Arch-arm64%20%7C%20x86__64-D9541F?style=flat-square">
  <img alt="技术栈" src="https://img.shields.io/badge/SwiftUI%20%2B%20AppKit-原生构建-24292F?style=flat-square">
</p>

<p>
  <a href="#界面预览">界面预览</a> ·
  <a href="#核心功能">核心功能</a> ·
  <a href="#安全与准确性">安全与准确性</a> ·
  <a href="#下载与安装">下载与安装</a> ·
  <a href="#本地检查与构建">本地检查与构建</a>
</p>

</div>

<p align="center">
  <img alt="Serein 总览横幅" src="docs/assets/banner.png" width="100%">
</p>

> 以上界面截图均使用示例数据渲染，不包含真实本机路径与隐私信息。

## 菜单栏实时状态

在 49 点宽的菜单栏空间内，使用 AppKit 自绘紧凑图形：**左侧圆环**显示启动盘已用容量，**右侧十格进度条**显示物理内存占用，中央嵌入自绘矢量百分比数字。

- **外观自适应**：自动切换浅色与深色系统外观，支持高对比度与「减少动态效果」设置。
- **容量颜色分级**：启动盘占用低于 85% 为蓝色，85%–91% 为橙色，92% 及以上为红色，空间吃紧时无需点开面板即可察觉。

<p align="center">
  <img alt="菜单栏双外观与三档颜色预览" src="docs/assets/menubar-preview.png" width="100%">
</p>

## 界面预览

### 首页总览（浅色 / 深色外观）

<table>
  <tr>
    <td align="center" width="50%">
      <img alt="Serein 首页总览（浅色）" src="docs/assets/overview-light.png" width="380"><br>
      <sub>浅色外观 · 磁盘可用空间与内存压力一目了然</sub>
    </td>
    <td align="center" width="50%">
      <img alt="Serein 首页总览（深色）" src="docs/assets/overview-dark.png" width="380"><br>
      <sub>深色外观 · 自动跟随系统配色与材质</sub>
    </td>
  </tr>
</table>

### 三大核心面板

<table>
  <tr>
    <td align="center" width="33%">
      <img alt="清理内存面板" src="docs/assets/memory.png" width="260"><br>
      <strong>清理内存</strong><br>
      <sub>实时波动曲线 + 进程内存排行</sub>
    </td>
    <td align="center" width="33%">
      <img alt="垃圾清理面板" src="docs/assets/junk.png" width="260"><br>
      <strong>垃圾清理</strong><br>
      <sub>分类占比条 + 「推荐」安全项默认勾选</sub>
    </td>
    <td align="center" width="33%">
      <img alt="强力卸载面板" src="docs/assets/uninstall.png" width="260"><br>
      <strong>强力卸载</strong><br>
      <sub>应用本体与关联残留统一勾选</sub>
    </td>
  </tr>
</table>

## 核心功能

| 模块 | 主要能力 |
| --- | --- |
| **状态栏隐藏** | 扫描非沙盒第三方菜单栏图标（无需权限读取偏好；授辅助功能可补充实时折叠区扫描），按 macOS 原生 `VisibleCC` 偏好写入隐藏或恢复，支持一键重启应用立即生效，并在退出时守护避免应用清空偏好；沙盒应用提供系统设置入口 |
| **菜单栏实时状态** | 49 pt 紧凑启动盘容量环与十格内存占用条，每 2 秒低开销采样，平时保持安静，数值明显变化时以 150 ms 短缓动过渡 |
| **清理内存** | 经管理员授权低优先级调用 macOS 自带 `purge` 回收文件缓存；按主进程与子进程树汇总内存占用，列出可退出的顶层用户应用，退出时由应用自行提示保存 |
| **强力卸载** | 支持列表挑选或直接拖入 `.app`；自动识别应用包及归属明确的残留文件（缓存、偏好设置、应用数据、容器、App Group、跨厂商子目录、用户/系统启动项等），跳过共享更新器与其他应用数据；系统级启动项仅作只读提示 |
| **垃圾清理** | 后台流式扫描并支持随时取消，覆盖网页与浏览器缓存、开发工具缓存、Xcode 构建中间文件与真机调试符号、模拟器设备、过期诊断报告、轮转日志、逐字节校验的重复安装包及已知空残留等；默认仅勾选安全可重建项并标示「推荐」 |

## 安全与准确性

- **按实际占用字节统计**：基于磁盘分配块计算大小，避免稀疏文件虚报可释放空间。
- **默认移到废纸篓**：垃圾清理与强力卸载均默认移到废纸篓，可撤销恢复；需要立刻腾出空间时，可手动切换为直接永久删除。
- **执行前二次复核**：清理或卸载前重新核对文件身份、修改时间、目录权限与进程占用，防止误删刚变化或正在使用的文件。
- **受保护目录安全跳过**：遇到无权访问的目录不会报错中断，而是在页脚提供「未检查」路径列表，方便查看与拷贝。

## 下载与安装

1. 前往 [Releases](https://github.com/bloodkilory/Serein/releases/latest) 下载 `Serein-0.2.0-macOS-universal.dmg`（支持 Apple Silicon 与 Intel 通用架构，要求 macOS 13.0 及以上）。
2. 打开 `.dmg`，将 `Serein.app` 拖入「应用程序」文件夹。
3. 可选：如需校验安装包完整性，可对照同版本下的 `SHA256SUMS.txt`。

> 当前公开版本使用 `Developer ID Application` 证书（Hardened Runtime）签名，但未经 Apple 公证。首次打开若被系统拦截，请在「访达」中右键应用选择「打开」，或在终端执行：
>
> ```sh
> xattr -dr com.apple.quarantine /Applications/Serein.app
> ```

可按需在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中授予权限，以便扫描更多受保护目录。

## 本地检查与构建

```sh
# 运行核心逻辑检查
./scripts/check.sh

# 构建当前架构的 build/Serein.app（最低系统版本 macOS 13.0）
./scripts/build.sh
```

## 目录结构

- `Sources/`：SwiftUI 面板、AppKit 状态栏绘图、文件扫描/卸载与系统监控实现
- `Tests/`：`CoreChecks.swift` 核心逻辑校验脚本
- `Resources/`：应用图标资源（`AppIcon.icon` 分层图标与 `AppIcon.icns`）
- `scripts/`：检查、构建与图标生成脚本（`generate_icon.swift`）
- `docs/`：设计记录与 README 视觉素材（`docs/assets/`）
