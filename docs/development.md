# 菜单栏 App 使用与开发说明

点击菜单栏的锤子图标查看构建，把指针停在图标按钮上可查看说明。退出监控不会取消构建。面板使用系统材质：macOS 26 及以上为 Liquid Glass，macOS 14–15 为毛玻璃。

## 运行

需要 macOS 14+、含 Swift 6 的完整 Xcode（推荐 Xcode 16 或更新版本）。基础进程监控在本机运行，不需要额外依赖；需要可靠进度及失败详情的构建，请走下方的可追踪入口。

打开 `XcodeBuildMonitor.xcodeproj`，选择 **XcodeBuildMonitor → My Mac**，按 ⌘R。也可以直接运行：

```sh
make test
make run
```

`make build` 产出本地签名的 `.build/Xcode/Build/Products/Release/XcodeBuildMonitor.app`。可以将它复制到「应用程序」。工具仅在菜单栏常驻，不显示 Dock 图标。生成好的工程已提交，只有修改工程结构时才需要用 XcodeGen 更新 `project.yml` 并执行 `xcodegen generate`。

App 图标的矢量绘制源码在 `scripts/generate-app-icon.swift`。改图后从仓库根目录运行 `swift scripts/generate-app-icon.swift`，更新 AppIcon 资产；不影响菜单栏图标。

## 让 Agent 运行可追踪构建

无需发布到 npm。从源码检出中运行（需要 Node.js 20+ 和本机 Xcode）：

```sh
node /path/to/XcodeBuildMonitor/CLI/bin/xbm.mjs build \
  --project-id my-ios-app --project-name "My iOS App" \
  --variant "Simulator QA" -- \
  -project MyApp.xcodeproj -scheme MyApp -destination "generic/platform=iOS Simulator" build
```

- 同一个项目在正式目录、Git 工作树或临时 QA 副本中都使用同一 `--project-id`。`--variant` 只区分构建用途，不会创建新项目。不同项目使用不同 ID。
- 入口启动自己的 `xcodebuild` 并转发原始终端输出和退出结果。面板显示实时观测到的阶段、最近源文件和任务数；失败后可复制或导出已保存的诊断。对 `test` 建议为每次运行传入新的 `-resultBundlePath`，便于区分编译错误和测试失败。即使菜单栏未打开，完成记录也可在下次打开时读入。
- XcodeBuildMCP 的现有构建按钮不会自动经过该入口。要可靠观测，Agent 用上述入口执行 build/test，MCP 仍可负责模拟器安装、启动和界面验证。没接入的构建仍按原有方式探测，不会写入虚构进度。
- 既有记录保留原项目归属；有已追踪记录后，可切换到「其他构建」查看。不会按 scheme 或目录名猜测合并。会话只保存本机的有限进度及筛过的诊断，不保存原始 stdout/stderr。复制或导出前请检查是否有敏感路径或业务信息。

## 如何理解进度

- 每秒扫描当前用户正在运行的 `xcodebuild`，显示 scheme、配置、工程目录、PID 和耗时。把鼠标停在标题上可核对工程路径、目标和 Derived Data。忽略查询版本、构建设置等非构建操作。
- 对 XcodeBuildMCP 的标准构建日志，按父进程打开的文件、时间、构建参数、设备号和 inode 关联。显示**最近观察到的阶段**和 target。日志的编译记录能确认源文件时，显示最近一条记录的文件名（不显示完整路径）和观察到的编译任务数；Swift 批量编译每条可识别记录计一次。它们不代表此刻唯一正在编译的文件、已完成文件数或总体百分比。多 target 构建中，链接之后仍可能继续编译其他 target。
- 菜单栏 App 也能读取直接重定向的新日志，例如 `xcodebuild … > 新日志文件 2>&1`。只跟踪构建进程本身独占写入、且开头命令与当前构建匹配的普通文件。不扫描目录，不读管道、追加文件或共享日志；这些场景继续用 `xbm build` 获取进度。
- 日志明确指向本次 Xcode 构建计划且格式可识别时，显示 Clang 已观察任务数 / 计划任务数，Swift 批次单独显示。不显示百分比；增量构建可能无需运行计划中的全部任务。目标设备显示 Xcode 参数或本机设备清单能证实的名称；通用目标只显示平台。
- 为避免大工程占用过多内存，每轮读取最多 1 MiB 新日志；从中途加入或日志激增时只统计实际看到的完整记录。无日志、匹配不唯一、非标准目录或版本格式变更时，只显示任务和耗时。
- 仅覆盖本机可识别的命令行构建进程，并非所有 Xcode 图形界面内部构建。持续时间比轮询间隔短的进程可能不会显示。

## 停止与隐私

点击任务右侧的红色停止图标后，App 会复核当前用户、PID、进程启动时间（微秒）及实际可执行路径，向这一个 `xcodebuild` 发送一次 `SIGINT`，等价于请求 Ctrl-C。不向进程组、MCP 服务或共享编译服务发信号。发出中断不等于已退出；如果 8 秒后仍在运行，可手动重试，工具不会自动强制杀进程。列表移除表示不再检测到该任务，不代表构建成功。

App 不依赖管理员权限，不上传构建信息。它读取本机进程元数据、与构建匹配的 XcodeBuildMCP 日志或构建进程直接重定向的日志；为访问这些信息，应用未开启 App Sandbox。

## 构建历史

App 将监控期间观察到的完成记录保存到 `~/.xbm/`，不保存原始日志。普通构建可用系统报告的退出结果判定成败；失败详情只来自明确匹配的日志。拿不到可靠结果时显示「未知」。

同一 Git 仓库的多个工作树，如果指向仓内同一路径的 Xcode 工程，会合并成一个历史项目；同名但无法确认归属的目录仍分开。历史页可删单条记录，左下角可清理当前项目或全部现有记录。清理不停止正在运行的构建，确认后新产生的记录不受影响。CLI 的 `status` 和 MCP 查询工具不写入历史；显式执行 `xbm build` 才会记录它启动的构建。

## 诊断日志

诊断日志默认开启，可在「设置 → 诊断日志」关闭或在访达查看。日志只存于本机 `~/.xbm/diagnostics/`，最多两份、每份 128 KiB，只记录功能事件和状态，不包含编译命令、项目路径、编译输出或帐号信息。关闭后停止记录，不删除已有日志，也不会自动上传日志。

## 版本更新与语言

菜单栏面板右上角的「设置」可查看当前版本、最近一次检查、最新公开版本和 GitHub Releases。自动检查默认开启，用匿名 HEAD 读取 GitHub 最新公开 Release 的重定向，不访问 REST API 或读取页面内容，在启动和定时检查时按 24 小时间隔限制请求；安装了不同版本后，旧版本的检查结果不再沿用，开启自动检查时会重新查询。也可关闭自动检查或手动点击「立即检查」。关闭自动检查不影响构建监控。对于私人仓库或未发布正式 Release 的仓库，界面会报告未找到公开版本，不会判断本机已是最新。检查失败时会保留上次确认的公开版本，同时显示本次失败和时间。从支持应用内更新的版本开始，可点击下载图标，用 Sparkle 检查已签名的更新目录并下载更新；安装及重启需要确认，不会停止正在执行的 Xcode 构建。0.3.0 及更早版本仍需从 GitHub 下载并手动替换一次。

发布正式 GitHub Release 时，需用和打包版本一致的标签。例如 `MARKETING_VERSION=0.1.0`（打包后为 `CFBundleShortVersionString`）对应标签 `v0.1.0`。草稿和预发行版本不会作为可用更新提示。检查行为见 [GitHub 最新 Release 链接](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases)。

「设置 → 语言」可选择跟随系统、简体中文或 English，立即生效，不修改 macOS 的语言偏好。跟随系统时，未支持的语言默认使用英语。欢迎参考 [本地化贡献指南](../CONTRIBUTING.md) 添加翻译。

GitHub 更新目录为 `updates/appcast.xml`。每次发布时应先签名并公证 DMG，再用 Sparkle 产品专用钥匙串密钥签名 DMG 和更新目录。更新目录中的构建号须与 `CFBundleVersion` 一致并递增；更新目录本身不得在签名后手动修改。签名私钥由本机发布工具在专用钥匙串项中创建和使用，从不写入仓库；应用仅包含验证公钥。

## 许可证

[MIT](../LICENSE)。
