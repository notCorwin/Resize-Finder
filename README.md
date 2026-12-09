<img src="assets/icon.svg" width="64" height="64" alt="">

# Resize Finder

轻量级原生 Swift macOS 后台代理（LaunchAgent），通过 Accessibility API (`AXObserver` + `kAXWindowCreatedNotification`) 监听 `com.apple.finder` 新窗口创建事件，在任意入口打开新的 Finder 浏览器窗口时自动将其调整为期望尺寸与位置。

## 特性

- **100% 入口覆盖**：无论是 `Cmd+N`、点击 Dock、双击桌面目录、挂载 DMG/U 盘，还是其他 App 的「在访达中显示」，新创建的 Finder 浏览器窗口都会在弹出瞬间自动调整。
- **只管创建瞬间**：窗口创建完成后不再干涉，你可以随时手动拖拽改变大小或位置，不会被强行拉回。
- **精准过滤非浏览器窗口**：结合 `AXStandardWindow`、`isSizeSettable`、`AXSplitGroup` 结构特征与标题/标识黑名单，避免误伤「显示简介（Get Info）」、「访达设置」、「拷贝进度」、「连接服务器」、全屏窗口等。
- **多屏自适应与坐标转换**：自动识别窗口所在显示器（支持多屏任意排列），按 AppKit → Quartz 全局坐标精确换算，避开菜单栏与程序坞（Dock）。
- **多种尺寸与定位策略**：
  - 尺寸模式：`fixed`（固定像素，小屏自动按边距收敛）或 `ratio`（按屏幕可用区域比例）。
  - 定位模式：`cascade`（多窗口错位防重叠）、`center`（居中）或 `keepOrigin`（保持原起点并做边界约束）。
- **Finder 重启自愈 & 权限热等待**：自动监听 `com.apple.finder` 退出/重启（如 `killall Finder`）并重新挂载 `AXObserver`；未授予辅助功能权限时自动轮询，授权后无需重启代理即可生效。
- **零第三方依赖**：纯 Swift + 系统框架（`AppKit` / `ApplicationServices` / `CoreGraphics`）。

## 项目结构

```text
.
├── Package.swift                                   # SwiftPM 工程定义（macOS 13+）
├── Sources/
│   ├── ResizeFinderCore/
│   │   ├── Config.swift                            # JSON 配置模型、默认值与校验
│   │   ├── Geometry.swift                          # AppKit↔Quartz 坐标转换、多屏选择与错位布局计算
│   │   └── WindowClassifier.swift                  # Finder 浏览器窗口识别与非主窗过滤
│   └── resize-finder/
│       ├── AccessibilityHelper.swift               # AXUIElement 读写与防钳制多屏 Frame 应用
│       ├── FinderWindowMonitor.swift               # AXObserver + NSWorkspace 监听与重试调度
│       ├── CLI.swift                               # 命令行参数解析
│       ├── Logger.swift                            # 时间戳日志输出
│       └── main.swift                              # 进程入口与 SIGINT/SIGTERM 优雅退出
├── Tests/
│   └── ResizeFinderCoreTests/
│       └── ResizeFinderCoreTests.swift             # 配置、几何布局与窗口分类单元测试
├── config/
│   └── config.example.json                         # 示例配置文件
├── launchagent/
│   └── com.resizefinder.agent.plist.template       # LaunchAgent 模板
└── scripts/
    ├── build-app.sh                                # 编译并打包 dist/ResizeFinder.app（仅在仓库内）
    ├── install.sh                                  # 安装到本机并注册 LaunchAgent（手动执行）
    └── uninstall.sh                                # 从本机卸载并清理 LaunchAgent
```

## 构建与测试（不影响本机环境）

```bash
# 运行单元测试
swift test

# 仅在当前仓库 dist/ 目录编译并打包 ResizeFinder.app（不改动本机系统配置）
./scripts/build-app.sh

# 校验示例配置
.build/release/resize-finder --validate-config --config config/config.example.json

# 查看命令行帮助
.build/release/resize-finder --help
```

## 配置说明

默认配置文件路径为 `~/.config/resize-finder/config.json`（参见 [config/config.example.json](config/config.example.json)），所有字段均为可选，未填写项自动继承默认值：

```json
{
  "sizing": {
    "mode": "fixed",
    "width": 1280,
    "height": 820,
    "widthRatio": 0.75,
    "heightRatio": 0.8,
    "minWidth": 640,
    "minHeight": 420
  },
  "placement": {
    "mode": "cascade",
    "screenMargin": 24,
    "cascadeOffsetX": 28,
    "cascadeOffsetY": 28
  },
  "timing": {
    "settleDelayMs": 25,
    "retryCount": 2,
    "retryIntervalMs": 40,
    "permissionPollIntervalSec": 3.0
  },
  "filtering": {
    "requireSplitGroup": true,
    "excludedTitleSuffixes": ["简介", "Info", "设置", "Settings", "偏好设置", "Preferences", "显示选项", "Show View Options"],
    "excludedExactTitles": ["拷贝", "Copy", "正在拷贝", "Copying", "连接服务器", "Connect to Server", "关于访达", "About Finder", "活动", "Activity"]
  },
  "logging": {
    "verbose": false
  }
}
```

| 字段 | 说明 |
| :--- | :--- |
| `sizing.mode` | `"fixed"` 使用 `width × height`；`"ratio"` 按当前屏 `visibleFrame` 的 `widthRatio × heightRatio` 计算 |
| `placement.mode` | `"cascade"`（推荐，自动错位防重叠）、`"center"`（屏幕居中）或 `"keepOrigin"`（保持原起点） |
| `placement.screenMargin` | 窗口距屏幕可用边界的最小边距（pt） |
| `timing.settleDelayMs` | 收到 `kAXWindowCreatedNotification` 后的短暂等待时间（默认 25ms），避免与 Finder 自身初始化竞争 |
| `filtering.requireSplitGroup` | 是否要求窗口包含 `AXSplitGroup` 结构（Finder 浏览器主窗特征，可精准排除设置/简介/进度条弹窗） |

## 试运行与部署到本机（等你准备好再执行）

### 1. 前台 Dry-Run 试运行（只打印日志，不实际改窗口）

```bash
./dist/ResizeFinder.app/Contents/MacOS/resize-finder --config config/config.example.json --dry-run --verbose
```

### 2. 安装为开机自启 LaunchAgent

```bash
./scripts/install.sh
```

安装脚本会完成以下操作：
1. 编译并复制 `ResizeFinder.app` 到 `~/Library/Application Support/ResizeFinder/ResizeFinder.app`
2. 如不存在则初始化配置文件 `~/.config/resize-finder/config.json`
3. 生成并加载 `~/Library/LaunchAgents/com.resizefinder.agent.plist`

随后只需一次性授权：
- 代理启动时会自动向 macOS 主动申请辅助功能权限，系统会弹出提示并自动把 `ResizeFinder` 加入列表
- 直接点击弹窗里的 **「打开系统设置」**，在 **隐私与安全性 → 辅助功能** 中将 `ResizeFinder` 开关打开即可（无需手动找 `.app` 文件，开启后几秒内自动生效）

日志位置：
- `~/Library/Logs/ResizeFinder/resize-finder.log`
- `~/Library/Logs/ResizeFinder/resize-finder.err.log`

### 3. 卸载

```bash
# 卸载服务与 App，保留 ~/.config/resize-finder/config.json
./scripts/uninstall.sh

# 如需连同配置文件一起清理
./scripts/uninstall.sh --purge-config
```
