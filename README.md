<img src="assets/icon.svg" width="64" height="64" alt="">

# Resize Finder

轻量级原生 Swift macOS 应用：引导完成一次设置后，**无菜单栏图标、无程序坞常驻、静默在后台运行并开机自启**，在任意入口新打开 Finder 浏览器窗口时自动调整到你的理想尺寸与位置。

## 特性

- **极简 App 体验，无菜单栏打扰**：
  - 首次打开显示引导页（Onboarding）：一键主动申请辅助功能权限、设定默认尺寸、开启开机自启，点击「完成并转入后台运行」后即隐藏到后台静默工作。
  - 关闭窗口后自动退出程序坞（Dock），后台持续监听；随时从「应用程序」或 Spotlight 重新打开 `Resize Finder` 即可调出设置界面。
- **原生开机自启**：使用 macOS 13+ 原生 `SMAppService.mainApp`，直接在「系统设置 → 通用 → 登录项」管理，开机后静默启动不弹窗。
- **100% 入口覆盖**：无论是 `Cmd+N`、点 Dock、双击桌面目录、挂载 DMG/U 盘，还是其他 App 的「在访达中显示」，新创建的 Finder 浏览器窗口都会在弹出瞬间自动调整。
- **只管创建瞬间**：窗口创建完成后不再干涉，随时可以自由手动拖拽大小与位置。
- **精准过滤非浏览器窗口**：结合 `AXStandardWindow`、`isSizeSettable`、`AXSplitGroup` 结构特征与标题/标识黑名单，不误伤「显示简介（Get Info）」、「访达设置」、「拷贝进度」、「连接服务器」、全屏窗口等。
- **多屏自适应与多种布局**：
  - 尺寸模式：固定像素（含常用预设与**「读取当前 Finder 窗口尺寸」**一键捕获）或屏幕比例（实时预览像素）。
  - 定位模式：多窗口错位（`cascade`）、屏幕居中（`center`）或保持原位置（`keepOrigin`）。
- **零第三方依赖**：纯 Swift + SwiftUI + AppKit + Accessibility API。

## 项目结构

```text
.
├── Package.swift                                   # SwiftPM 工程定义（macOS 13+）
├── Sources/
│   ├── ResizeFinderCore/
│   │   ├── Config.swift                            # JSON 配置模型、默认值、校验与持久化
│   │   ├── Geometry.swift                          # AppKit↔Quartz 坐标转换、多屏选择与错位布局计算
│   │   └── WindowClassifier.swift                  # Finder 浏览器窗口识别与非主窗过滤
│   └── resize-finder/
│       ├── AccessibilityHelper.swift               # AXUIElement 读写与防钳制多屏 Frame 应用
│       ├── FinderWindowMonitor.swift               # AXObserver + NSWorkspace 监听与自愈
│       ├── AppState.swift                          # 配置热更新、SMAppService 登录项与状态管理
│       ├── MainAppView.swift                       # SwiftUI 引导页（Onboarding）与设置界面
│       ├── AppDelegate.swift                       # 无菜单栏静默后台切换、Dock 隐藏与重开唤醒
│       ├── CLI.swift                               # 命令行参数（兼容无界面/Dry-Run 调试）
│       ├── Logger.swift                            # 时间戳日志输出
│       └── main.swift                              # 应用与 CLI 入口
├── Tests/
│   └── ResizeFinderCoreTests/
│       └── ResizeFinderCoreTests.swift             # 配置、几何布局与窗口分类单元测试
├── config/
│   └── config.example.json                         # 示例配置文件
├── install.sh                                      # 一键安装/卸载脚本（默认下载预编译包，支持 --from-source）
└── scripts/
    ├── generate-icon.swift                         # 生成 macOS AppIcon.icns
    ├── build-app.sh                                # 在 dist/ 下编译打包 ResizeFinder.app
    └── uninstall.sh                                # 卸载应用与清理残留
```

## 构建与测试

```bash
# 运行单元测试
swift test

# 仅在当前仓库 dist/ 目录编译打包 ResizeFinder.app（不安装到本机）
sh scripts/build-app.sh
```

> **签名与辅助功能权限保留**：`build-app.sh` 会自动优先使用钥匙串中已有的 `Developer ID Application` / `Apple Development` / `ResizeFinder Local Signing` 证书签名（也支持通过 `CODESIGN_IDENTITY="..."` 指定）。使用稳定证书签名后，重复编译覆盖安装时 macOS 会自动保留已授予的辅助功能权限，无需删除重加。若无证书回退为 ad-hoc 签名，`install.sh` 也会自动清理旧的失效 TCC 条目。

## 安装与使用

一键安装到 `/Applications`（自动下载对应预编译包并校验 SHA-256，无需安装 Xcode 或其他开发工具）：

```bash
curl -fsSL https://raw.githubusercontent.com/notCorwin/Resize-Finder/main/install.sh | bash
```

如需指定版本、更换安装目录、从源码本地编译（`--from-source`）或静默安装，可运行 `curl -fsSL https://raw.githubusercontent.com/notCorwin/Resize-Finder/main/install.sh | bash -s -- --help` 查看全部选项。

首次打开后的引导流程：
1. 点击 **「立即授权」**，系统会主动弹窗并将 `Resize Finder` 自动加入 **隐私与安全性 → 辅助功能** 列表，开启开关即可（无需手动查找 `.app`）。
2. 选择默认窗口尺寸（可点预设、手填，或直接点 **「读取当前 Finder 尺寸」**）。
3. 勾选 **「开机自动在后台运行」**，点击 **「完成并转入后台运行」**。

之后：
- 应用会静默留在后台，不占菜单栏图标、不占 Dock 图标。
- 想改尺寸、暂停或退出时，从 `/Applications` 或聚焦搜索（Spotlight）打开 **Resize Finder** 即可重新呼出设置窗口。

### 卸载

```bash
# 通过安装脚本卸载应用（保留 ~/.config/resize-finder/config.json）
curl -fsSL https://raw.githubusercontent.com/notCorwin/Resize-Finder/main/install.sh | bash -s -- --uninstall

# 连同配置文件与偏好设置一并清理
curl -fsSL https://raw.githubusercontent.com/notCorwin/Resize-Finder/main/install.sh | bash -s -- --uninstall --purge-config
```

本地仓库也可直接运行 `./install.sh --uninstall` 或 `sh scripts/uninstall.sh`。

## 命令行调试选项（可选）

配置文件默认存储在 `~/.config/resize-finder/config.json`，界面中的所有修改都会自动同步写入该文件。如需排查问题，也可以直接调用二进制：

```bash
# 终端前台 Dry-Run（仅打印日志，不实际改动窗口）
./dist/ResizeFinder.app/Contents/MacOS/resize-finder --dry-run --verbose

# 重新体验首次引导页
./dist/ResizeFinder.app/Contents/MacOS/resize-finder --reset-onboarding
```
