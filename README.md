<div align="center">

<img src="assets/icon.png" width="112" alt="HyperFloat" />

<h1><strong>HyperFloat</strong></h1>

<p><sub>在 iPhone 上实现 HyperOS 同款小窗</sub></p>

<p>
  <img src="https://img.shields.io/github/v/release/LF-Repo/HyperFloat?label=Version&color=2563EB&style=flat-square" alt="Version" />
  <img src="https://img.shields.io/badge/License-GPL--3.0--or--later-16A34A?style=flat-square" alt="License" />
  <img src="https://img.shields.io/badge/iOS-15.0%2B-4B5563?style=flat-square" alt="iOS 15.0+" />
  <img src="https://img.shields.io/badge/RootHide-arm64e-059669?style=flat-square" alt="RootHide" />
  <img src="https://img.shields.io/badge/Rootless-arm64-0284C7?style=flat-square" alt="Rootless" />
</p>

</div>

---

## 简介

**HyperFloat** 是一款面向 iOS 越狱设备的悬浮窗插件，完整还原小米澎湃 OS（HyperOS）的自由小窗交互逻辑。无论是临时回复消息、边看视频边刷应用，还是后台挂机，都能通过自然连贯的手势在同一屏幕上流畅完成。

## 核心功能

### 三种窗口形态，无缝流转
- **正常小窗**：完整的应用悬浮视图，支持任意拖拽位置、底角缩放、底部上拉关闭与全屏展开。
- **迷你小窗**：轻巧紧凑的小尺寸悬浮形态，减少屏幕遮挡，适合挂机、监控进度或轻度浏览。
- **小图标挂起**：向屏幕边缘轻拖即可贴边收纳为悬浮小图标，不打断当前主应用操作，轻点即可原位恢复。

### 多任务与横竖屏体验
- **多窗口并行**：支持同时开启并管理多个悬浮窗（1 至 8 个可调），超出上限自动回收最早窗口；同时提供单小窗兼容模式。
- **横屏与自由比例**：完整适配横屏浮窗与窗内横竖屏切换；开启「自由小窗」后可通过双底角自由拖拽调整宽高比例。
- **锁屏自适应**：锁屏时自动隐藏浮窗，解锁后平滑恢复原位置与状态。

### 多种呼出方式
按使用习惯自由开启，支持多入口同时生效：
- **底部上滑手势**：在应用内通过底部手势直接拉出小窗。
- **多任务后台长按**：在应用切换器卡片上长按唤出浮窗菜单。
- **桌面图标长按菜单**：在主屏幕应用快捷菜单中直接点击 `Float` 以小窗打开。

### 高度可定制的界面与手感
- **顶部小药丸编辑**：支持分别自定义「默认窗口」与「较小窗口」顶部小药丸的按钮组合及排列顺序。
- **触控热区微调**：独立调节小药丸（内高/外延/宽度）、顶部拖动条（内高/外延，左右两段自适应当前小窗宽度无重叠）、底部及底角触控热区范围，内置 1:1 红框可视化测试开关，方便按手感精调。
- **外观参数实时生效**：自定义浮窗圆角（0 至 40 pt）、迷你窗宽度（60 至 200 pt）与模糊背景。

### 日常使用兼容
- **输入法适配**：默认调用全屏大键盘并保留键盘触感反馈，也可按需切换为「输入法在小窗内显示」。
- **相机后台兼容**：允许浮窗内应用在后台正常调用相机。
- **前台保活与场景托管**：支持强制前台保持与自定义 Scene 托管，降低系统回收或黑屏概率。

## 设置项概览

安装后前往系统 **设置 -> HyperFloat**，所有选项按用途分为四大类，大部分开关修改后即时生效：

| 分类 | 包含内容 |
| :--- | :--- |
| **窗口与手势** | 单小窗兼容模式、最大浮窗数、自由小窗、侧边吸附、禁用底部横条快速上滑关闭小窗、点击小药丸左右空白处缩小窗口、小药丸轻拖到左右上角缩小窗口、底部上滑手势、多任务长按唤醒、桌面图标长按菜单 |
| **外观与定制** | 浮窗圆角、迷你窗宽度、模糊背景、输入法显示模式、触控热区调节、顶部小药丸编辑 |
| **兼容与调试** | 相机后台兼容、强制前台保持、自定义 Scene 托管、调试日志开关与日志一键复制/清理 |
| **关于** | 当前版本信息、开发者主页与项目仓库 |

## 支持环境与安装

### 环境要求
- **系统版本**：iOS 15.0 及以上
- **越狱环境**：支持 **RootHide**（`iphoneos-arm64e`）与 **Rootless**（`iphoneos-arm64`）
- **基础依赖**：`mobilesubstrate`、`preferenceloader`

### 安装步骤
1. 前往 [Releases](https://github.com/LF-Repo/HyperFloat/releases) 页面，根据越狱环境下载对应的 `.deb` 安装包。
2. 通过 Sileo 或 Zebra 导入并安装。
3. 安装完成后注销（Respring）即可生效。

> **冲突提示**：HyperFloat 与其他同类型小窗插件（如 Stheno、O2Pro、AppCardLite）存在冲突，安装前请先卸载同类插件。

## 问题反馈（Issue）

如遇到闪退、进入安全模式或其他异常，请按以下步骤收集信息并提交 [Issue](https://github.com/LF-Repo/HyperFloat/issues)：

1. **开启调试日志**：前往系统 **设置 -> HyperFloat -> 兼容与调试**，开启 **启用调试日志**。
2. **清理旧日志**：每次复现问题前，先点击 **清理日志**，避免混入无关记录。
3. **复现一次问题**：按平时操作触发一次异常或崩溃。
4. **导出插件日志**：重新进入 **兼容与调试**，点击 **复制日志内容**，粘贴到 Issue 中。
5. **附带系统崩溃报告（`.ips`）**：如有 SpringBoard 崩溃 / 安全模式，请一并上传对应时间点的 `SpringBoard-YYYY-MM-DD-HHmmss.ips` 文件（`年-月-日-时分秒`）。可在 **系统设置 -> 隐私与安全性 -> 分析与改进 -> 分析数据** 中找到并分享。
   - **时间对应关系**：`.ips` 文件名时间为**当前北京时间 - 8 小时**（例如北京时间 `2027-01-02 23:14:52` 崩溃，对应查找 `SpringBoard-2027-01-02-151452.ips`）。

> **补充建议**：提交 Issue 时可一并注明 **iOS 版本、越狱类型（RootHide / Rootless）、HyperFloat 版本号** 以及简单的复现步骤，便于更快定位问题。

## 开发者

- **原作者**：[LF](http://www.coolapk.com/u/23347323)（初始插件开发）
- **二次开发**：[GodDancing](http://www.coolapk.com/u/3092723)

## 开源协议

本项目采用 **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)** 协议开源，完整条款请参阅 [LICENSE](LICENSE)。
