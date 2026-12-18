<img src="assets/icon.svg" width="64" height="64" alt="">

# Resize Finder

轻量级原生 Swift macOS 应用：引导完成一次设置后，**无菜单栏图标、无程序坞常驻、静默在后台运行并开机自启**，在任意入口新打开 Finder 浏览器窗口时自动调整到你的理想尺寸与位置。

## 特性

- **极简 App 体验，无菜单栏打扰**：
  - 首次打开显示引导页（Onboarding）：一键主动申请辅助功能权限、设定默认尺寸、开启开机自启，点击「完成并转入后台运行」后即隐藏到后台静默工作。
  - 关闭窗口后自动退出程序坞（Dock），后台持续监听；随时从「应用程序」或 Spotlight 重新打开 `Resize Finder` 即可调出设置界面。
- **原生开机自启**：使用 macOS 13+ 原生 `SMAppService.mainApp`，直接在「系统设置 → 通用 → 登录项」管理，开机后静默启动不弹窗。
- **100% 入口覆盖**：无论是 `Cmd+N`、点 Dock、双击桌面目录、挂载 DMG/U 盘，还是其他 App 的「在访达中显示」，新创建的 Finder 浏览器窗口都会在弹出瞬间自动调整。
- **只调整新窗口**：等待窗口布局稳定后，只修改有偏差的尺寸或位置。若 Finder 在打开时恢复了旧尺寸，程序会短暂复核并按需纠正。开始手动拖动后立即停止调整。
- **精准过滤非浏览器窗口**：结合 `AXStandardWindow`、`isSizeSettable`、`AXSplitGroup` 结构特征与标题/标识黑名单，不误伤「显示简介（Get Info）」、「访达设置」、「拷贝进度」、「连接服务器」、全屏窗口等。
- **多屏自适应与多种布局**：
  - 尺寸模式：固定像素（实时列出已打开的 Finder 窗口一键应用，支持一键重置为 `1280×820`）或屏幕比例。
  - 打开「包括文件选择窗口」后，各应用的打开和存储窗口会跟随 Finder 的尺寸设置。
  - 窗口位置：默认开启「总是居中 Finder 窗口」，关闭后保留系统默认位置。
- **零第三方依赖**：纯 Swift + SwiftUI + AppKit + Accessibility API。

## 项目结构

```text
.
├── Package.swift                                   # SwiftPM 工程定义（macOS 13+）
├── Vendor/MacSupport/                              # 随仓库提供的生命周期、登录项、设置界面与辅助功能模块
├── Sources/
│   ├── ResizeFinderCore/
│   │   ├── Config.swift                            # JSON 配置模型、默认值、校验与持久化
│   │   ├── Geometry.swift                          # AppKit↔Quartz 坐标转换、多屏选择与居中/位置计算
│   │   ├── WindowResize.swift                      # 窗口属性写入顺序与偏差校验
│   │   └── WindowClassifier.swift                  # Finder 浏览器窗口识别与非主窗过滤
│   └── resize-finder/
│       ├── AccessibilityHelper.swift               # AXUIElement 属性读写与窗口快照
│       ├── WindowResizePipeline.swift              # 新窗口事件去重、布局稳定性检查与尺寸校验
│       ├── FinderWindowMonitor.swift               # AXObserver + NSWorkspace 监听与自愈
│       ├── AppState.swift                          # 配置热更新、SMAppService 登录项与状态管理
│       ├── MainAppView.swift                       # SwiftUI 引导页（Onboarding）与设置界面
│       ├── AppDelegate.swift                       # 无菜单栏静默后台切换、Dock 隐藏与重开唤醒
│       ├── CLI.swift                               # 命令行参数（兼容无界面/Dry-Run 调试）
│       ├── Logger.swift                            # 时间戳日志输出
│       └── main.swift                              # 应用与 CLI 入口
├── Tests/
│   ├── ResizeFinderCoreTests/                      # 配置、几何布局、窗口分类与调整策略测试
│   └── ResizeFinderAppTests/                       # 模拟窗口事件与辅助功能读写的流程测试
├── config/
│   └── config.example.json                         # 示例配置文件
├── install.sh                                      # 一键安装脚本（默认下载最新版，支持 SOURCE=1 从源码构建）
└── scripts/
    ├── swift-app.sh                                # 组装应用包、合并架构并生成 AppIcon.icns
    ├── macos-sign.sh                               # 解析本地签名证书并签名应用包
    ├── generate-icon.swift                         # 将 SVG 渲染为各尺寸的 PNG 图标
    ├── build-app.sh                                # 在 dist/ 下编译打包 Resize Finder.app
    └── uninstall.sh                                # 卸载应用与清理残留
```

## 构建与测试

```bash
# 运行单元测试
swift test

# 仅在当前仓库 dist/ 目录编译打包 Resize Finder.app（不安装到本机）
bash scripts/build-app.sh
```

> **签名与辅助功能权限保留**：`build-app.sh` 会自动优先使用钥匙串中已有的 `Developer ID Application` / `Apple Development` / `Resize Finder Local Signing` 证书签名（也支持通过 `CODESIGN_IDENTITY="..."` 指定）。使用稳定证书签名后，重复编译覆盖安装时 macOS 会自动保留已授予的辅助功能权限，无需删除重加。若无证书回退为 ad-hoc 签名，`install.sh` 也会自动清理旧的失效 TCC 条目。

## 安装与使用

一键安装最新发布版到 `/Applications`（自动校验 SHA-256，无需安装 Xcode）：

```bash
curl -fsSL https://raw.githubusercontent.com/notCorwin/Resize-Finder/main/install.sh | bash
```

从源码构建安装（需 Xcode Command Line Tools）：

```bash
curl -fsSL https://raw.githubusercontent.com/notCorwin/Resize-Finder/main/install.sh | SOURCE=1 bash
```

首次打开后的引导流程：
1. 点击 **「立即授权」**，系统会主动弹窗并将 `Resize Finder` 自动加入 **隐私与安全性 → 辅助功能** 列表，开启开关即可（无需手动查找 `.app`）。
2. 选择默认窗口尺寸（可点预设、手填，或直接点 **「读取当前 Finder 尺寸」**）。
3. 勾选 **「开机自动在后台运行」**，点击 **「完成并转入后台运行」**。

之后：
- 应用会静默留在后台，不占菜单栏图标、不占 Dock 图标。
- 授予辅助功能权限后，应用运行期间会自动调整新打开的 Finder 窗口。
- 想改尺寸或退出时，从 `/Applications` 或聚焦搜索（Spotlight）打开 **Resize Finder** 即可重新呼出设置窗口。

### 卸载

退出应用并删除 `/Applications/Resize Finder.app` 即可；本地仓库也可运行 `sh scripts/uninstall.sh` 清理应用与残留配置。

## 命令行调试选项（可选）

配置文件默认存储在 `~/.config/resize-finder/config.json`，界面中的所有修改都会自动同步写入该文件。如需排查问题，也可以直接调用二进制：

```bash
# 终端前台 Dry-Run（仅打印日志，不实际改动窗口）
"./dist/Resize Finder.app/Contents/MacOS/resize-finder" --dry-run --verbose

# 重新体验首次引导页
"./dist/Resize Finder.app/Contents/MacOS/resize-finder" --reset-onboarding
```
