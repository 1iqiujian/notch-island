<p align="center">
  <img src="docs/assets/icon.png" width="112" height="112" alt="Notch Island App Icon" />
</p>

<h1 align="center">Notch Island（刘海灵动岛）</h1>

<p align="center">
  围绕 MacBook 物理刘海生长的原生 macOS 液态灵动岛、零录屏状态栏收纳、文件暂存架与 AI / 终端任务胶囊
</p>

<p align="center">
  <strong>简体中文</strong> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26%2B%20Apple%20Silicon-000000?style=flat-square&logo=apple" alt="macOS 26+ Apple Silicon" />
  <img src="https://img.shields.io/badge/Swift-6.2%20Zero%20Deps-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6.2 Zero Dependencies" />
  <img src="https://img.shields.io/badge/Footprint-~27%20MB-2EA043?style=flat-square" alt="Footprint ~27 MB" />
  <img src="https://img.shields.io/badge/License-MITNC--1.0%20(NO%20CLAUDE)-blue?style=flat-square" alt="License MITNC-1.0 (MIT + NO CLAUDE)" />
</p>

---

## 核心特性

### 1. 120Hz 液态灵动岛与下方灵动泡泡
- **果冻悬停，点击才展**：鼠标靠近物理刘海时给出随光标微拉的果冻弹性反馈，不自动弹窗打扰；点击刘海或拖入文件时，以 120Hz ProMotion 弹簧物理从刘海自上而下连贯展开。
- **C² 液态距离场（SDF）融合与倒放吐出**：所有灵动泡泡（未读通知、系统 HUD、AI / 终端任务）均从物理刘海**正下方**滴落悬浮，完全不挤占右侧状态栏；基于零分配 C² `sminCubic` 有向距离场等值线求解器（单帧约 `0.05 ms`），展开时液滴平滑拉颈并融合进灵动岛，收起时以精确时间倒放重新鼓珠、拉颈、断颈吐出。
- **外接屏自适应**：在带物理刘海的内建屏上贴合硬件凹槽；切换到外接无刘海显示器时，自动以贴顶居中纯黑药丸呈现。

### 2. 零录屏、零色差的原生状态栏收纳
- **无录屏权限、无紫点**：通过原生 `NSStatusItem` 隐身收纳隔板将多余的第三方菜单栏图标收进刘海左侧，完全不链接 `ScreenCaptureKit`，彻底告别常驻系统录屏状态点与壁纸色差。
- **「常驻右栏」可视化拖拽与草稿批量确认**：在托盘页签顶部直接拖拽安排要留在系统右栏的图标与实时监控条（如 Stats），拖动时相邻图标实时弹性让位；调整完毕后点击「应用」统一按加权 LIS 最小移动规划一次归位，避免每拖一下就闪烁重排。
- **原地镜像菜单**：收进灵动岛的应用图标点击即可在其正下方触发原菜单或切换窗口，无需临时把图标放回系统菜单栏。

### 3. 文件暂存架（File Shelf）
- **拖到刘海即展开**：在 Finder 或任意应用中将文件/图片拖向刘海区域，灵动岛自动展开并切到「暂存架」。
- **零磁盘冗余**：仅记录文件路径引用，不复制原文件；自动收录最新系统截图，支持再次拖出到其他应用、一键隔空投送（AirDrop），默认重启自动清空，重要条目可单条钉住保留。

### 4. AI 与终端任务胶囊（Task Capsule）
- **原生接入 Antigravity / Codex 与任意终端命令**：应用内自带 `notch-ctl` 轻量 CLI（热启动 ~6 ms）与本地 `0600` 权限 Unix Socket，支持在「任务」页签一键安装/卸载 Antigravity 与 Codex Hooks。
- **静默运行、关键节点常驻冒泡**：任务运行中仅在列表内静默显示，不打扰视线；出现**待确认（Attention）**、**失败（Failed）**或**已完成（Completed）**时在刘海正下方持续冒泡，直至手动处理。
- **直达与快捷消除**：左键点击任务泡泡直接跳回原窗口或会话线程；鼠标悬停泡泡右侧点击 `×` 或直接右键即可快速消除。

### 5. 极致轻量与零第三方依赖
- 纯原生 Swift 6.2 + AppKit + QuartzCore + SwiftUI，**零外部 SwiftPM 依赖**。
- 稳态物理内存约 **27 MB**，空闲 CPU 占用 **~0%**（静止自动暂停 `CADisplayLink`，休眠自动暂停未读轮询）。

---

## 环境要求

- **操作系统**：macOS 26.0（Tahoe）及以上
- **芯片架构**：Apple Silicon（`arm64`）
- **构建工具**：Xcode / Swift 6.2+ 命令行工具

---

## 快速开始

### 1. 克隆仓库并运行单元测试

```bash
git clone https://github.com/1iqiujian/notch-island.git
cd notch-island
swift run NotchIslandSpecs
```

### 2. 编译、签名并安装到 `~/Applications`

```bash
zsh scripts/build-app.sh
open ~/Applications/NotchIsland.app
```

> **构建脚本选项**：
> - `zsh scripts/build-app.sh --no-install`：仅构建并打包到 `dist/NotchIsland.app`，不复制到 `~/Applications`。
> - `NOTCHISLAND_SIGN_IDENTITY="Developer ID Application: ..."`：指定自定义签名证书（默认使用本地 ad-hoc 签名 `-`）。

### 3. 首次启动权限引导（仅需辅助功能）

Notch Island **不需要**「屏幕录制」权限，仅需「**辅助功能（Accessibility）**」权限以读取并编排菜单栏状态项：

1. 首次启动若未授权，会自动弹出独立的权限引导浮窗。
2. 点击「前往设置」打开「系统设置 → 隐私与安全性 → 辅助功能」，引导窗会自动吸附停靠在系统设置窗口正下方。
3. 直接把引导窗里的 `NotchIsland.app` 图标拖入上方的系统设置列表并勾选，权限生效后引导窗自动关闭。

---

## 使用教程

### 基本手势与窗口控制

| 操作 | 效果 |
| --- | --- |
| 鼠标悬停刘海 | 果冻微胀反馈（不自动展开） |
| 左键点击刘海 | 展开 / 收起灵动岛抽屉 |
| 按 `Esc` 或点击岛外区域 | 收起灵动岛（未钉住时） |
| 抽屉右上角图钉按钮 | 钉住抽屉保持展开，防止失焦自动收起 |
| 拖拽文件到刘海 | 自动展开并切换至「暂存架」接住文件 |

### 管理状态栏图标与「常驻右栏」

1. 点击刘海展开抽屉，默认处于「**托盘**」页签：
   - 上方区域为 **常驻右栏**：当前保留在 macOS 原生右侧状态栏中的图标或实时条（如微信、飞书、Stats）。
   - 下方网格为 **灵动岛收纳区**：已被隐身隔板收起的状态栏应用图标。
2. **调整显示位置与顺序**：
   - 将图标拖入或拖出「常驻右栏」，或在「常驻右栏」内左右拖动调整先后顺序（相邻图标会自动平滑让位）。
   - 所有改动先以草稿暂存，不会中途打断系统栏；确认排布无误后点击「**应用**」一次提交生效（或点「**取消**」放弃本次编排）。
3. **触发菜单与隐藏项**：
   - 单击灵动岛内的应用图标即可触发该状态栏项或弹出镜像菜单；右键图标可隐藏不需要关注的常驻图标，或在设置中一键恢复。

### 操作刘海下方的灵动泡泡

- **未读通知泡泡**（自动过滤已常驻在右栏显示的应用，只提示收在刘海里的未读应用）：
  - 单个未读应用：点击直达该应用主窗口。
  - 多个未读应用：点击原地展开未读清单选择切换。
- **系统 HUD 泡泡**（音量 / 亮度 / 键盘背光）：
  - 调节系统快捷键时自动从刘海下方液态滑出，音量泡泡点击可快速静音/取消静音。
- **AI / 终端任务泡泡**：
  - 左键点击：直接跳回对应的 Antigravity / Codex 会话或终端应用窗口。
  - 悬停 `×` 或右键点击：直接消除当前任务泡泡（任务记录仍保留在「任务」页签中）。

### 使用文件暂存架

1. 直接将本地文件、文件夹或图片拖到刘海上松手，即可收入「**暂存架**」。
2. 系统新产生的截屏会自动出现在暂存架中，方便立刻转发。
3. 支持直接从暂存架拖出到微信、飞书、浏览器或邮件，也可点击操作按钮触发系统 **AirDrop（隔空投送）**、钉住保留（重启不清空）或一键清理。

### 接入 AI 代理与终端长耗时任务

#### 方式一：一键接入 Antigravity / Codex（推荐）

1. 打开灵动岛 → 切换到「**任务**」页签。
2. 按需打开来源开关（`Antigravity`、`Codex`、`终端命令` 均支持独立开关）。
3. 点击对应来源的「安装 Hook」，程序会安全地向 `~/.gemini/config/hooks.json` 或 `~/.codex/hooks.json` 追加非侵入式回调条目（自动保留你原有的其他 Hook 与配置），也可随时一键卸载。

#### 方式二：在任意终端脚本中使用 `notch-ctl`

安装后的 CLI 位于 `~/Applications/NotchIsland.app/Contents/MacOS/notch-ctl`（建议软链到 `~/.local/bin/notch-ctl`）：

```bash
ln -sf ~/Applications/NotchIsland.app/Contents/MacOS/notch-ctl ~/.local/bin/notch-ctl
```

基本命令格式：

```bash
# 1. 上报任务开始（运行态静默，仅在任务列表可见）
notch-ctl start --id build-1 --source terminal --title "Release 构建" --detail "swift build"

# 2. 需要人工确认时弹出橙色待确认泡泡
notch-ctl attention --id build-1 --source terminal --title "等待确认" --detail "是否推送生产镜像"

# 3. 任务完成时弹出绿色常驻泡泡（直至手动消除）
notch-ctl done --id build-1 --source terminal --title "Release 构建完成" --detail "耗时 18s"

# 4. 任务失败时弹出红色失败泡泡
notch-ctl fail --id build-1 --source terminal --title "Release 构建失败" --detail "Exit code 1"
```

可用参数：
- `--id <id>`（必填）：任务唯一标识，同一 `id` 会就地更新状态。
- `--source antigravity|codex|terminal`：任务来源（默认 `terminal`）。
- `--title <text>` / `--detail <text>`：气泡与列表展示的标题与详情。
- `--cwd <path>`：工作目录（默认当前目录）。
- `--url <deepLink>` / `--bundle <bundleID>` / `--pid <pid>`：点击任务泡泡时用于跳回原窗口或深链的定位信息。
- `--socket <path>`：自定义 Unix Socket 路径（默认 `~/Library/Application Support/NotchIsland/task.sock`）。

> 提示：使用 `terminal` 来源前，请确认在灵动岛「任务」页签中已打开「终端命令」来源开关。

---

## 项目结构

```text
notch-island/
├── Package.swift                      # Swift 6.2 多目标包定义（零外部依赖）
├── CONTEXT.md                         # 领域语言与术语约定
├── scripts/build-app.sh               # arm64 Release 编译、strip、签名与原子安装脚本
├── Resources/                         # Info.plist 与对称液滴 AppIcon.icns
├── docs/adr/                          # 架构决策记录（ADR-0001 ~ ADR-0007）
├── Sources/
│   ├── NotchIslandDomain/             # 纯 Swift 领域模型、120Hz 弹簧物理、C² SDF 求解器、LIS 排布规划与 Hook 编辑
│   ├── NotchIslandApp/                # AppKit 面板、120Hz 液态画布、原生隔板、托盘/暂存架/任务 UI 与本地 Socket 服务
│   └── NotchCtlCLI/                   # 极速无依赖命令行工具 notch-ctl（支持 Hook 解析与任务上报）
└── Tests/
    └── NotchIslandSpecs/              # 领域模型、物理引擎、SDF 拓扑、LIS 规划与 Hook 配置单元测试
```

---

## 协议（License）

本项目采用 **[MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)**（`SPDX-License-Identifier: LicenseRef-MITNC-1.0`）。完整条款请参阅 [LICENSE](LICENSE)。
