# 菜单栏 App 使用与开发说明

点击菜单栏的锤子图标查看构建，把指针停在图标按钮上可查看说明。退出监控不会取消构建。面板使用系统材质：macOS 26 及以上为 Liquid Glass，macOS 14–15 为毛玻璃。

## 运行

需要 macOS 14+、含 Swift 6 的完整 Xcode（推荐 Xcode 16 或更新版本）。构建监控在本机运行，不需要额外依赖或修改 Agent 配置。

打开 `XcodeBuildMonitor.xcodeproj`，选择 **XcodeBuildMonitor → My Mac**，按 ⌘R。也可以直接运行：

```sh
make test
make run
```

`make build` 产出本地签名的 `.build/Xcode/Build/Products/Release/XcodeBuildMonitor.app`。可以将它复制到「应用程序」。工具仅在菜单栏常驻，不显示 Dock 图标。生成好的工程已提交，只有修改工程结构时才需要用 XcodeGen 更新 `project.yml` 并执行 `xcodegen generate`。

App 图标的矢量绘制源码在 `scripts/generate-app-icon.swift`。改图后从仓库根目录运行 `swift scripts/generate-app-icon.swift`，更新 AppIcon 资产；不影响菜单栏图标。

## 如何理解进度

- 每秒扫描当前用户正在运行的 `xcodebuild`，显示 scheme、配置、工程目录、PID 和耗时。把鼠标停在标题上可核对工程路径、目标和 Derived Data。忽略查询版本、构建设置等非构建操作。
- 对 XcodeBuildMCP 的标准构建日志，按父进程打开的文件、时间、构建参数、设备号和 inode 关联。显示**最近观察到的阶段**和 target。日志的编译记录能确认源文件时，显示最近一条记录的文件名（不显示完整路径）和观察到的编译任务数；Swift 批量编译每条可识别记录计一次。它们不代表此刻唯一正在编译的文件、已完成文件数或总体百分比。多 target 构建中，链接之后仍可能继续编译其他 target。
- 为避免大工程占用过多内存，每轮读取最多 1 MiB 新日志；从中途加入或日志激增时只统计实际看到的完整记录。无日志、匹配不唯一、非标准目录或版本格式变更时，只显示任务和耗时。
- 仅覆盖本机可识别的命令行构建进程，并非所有 Xcode 图形界面内部构建。持续时间比轮询间隔短的进程可能不会显示。

## 停止与隐私

点击任务右侧的红色停止图标后，App 会复核当前用户、PID、进程启动时间（微秒）及实际可执行路径，向这一个 `xcodebuild` 发送一次 `SIGINT`，等价于请求 Ctrl-C。不向进程组、MCP 服务或共享编译服务发信号。发出中断不等于已退出；如果 8 秒后仍在运行，可手动重试，工具不会自动强制杀进程。列表移除表示不再检测到该任务，不代表构建成功。

App 不依赖管理员权限，不上传构建信息。它读取本机进程元数据和与构建匹配的 XcodeBuildMCP 日志；为访问这些信息，应用未开启 App Sandbox。

## 构建历史

App 将监控期间观察到的完成记录保存到 `~/.xbm/`，不保存原始日志。普通构建可用系统报告的退出结果判定成败；失败详情只来自明确匹配的日志。拿不到可靠结果时显示「未知」。

同一 Git 仓库的多个工作树，如果指向仓内同一路径的 Xcode 工程，会合并成一个历史项目；同名但无法确认归属的目录仍分开。历史页可删单条记录，左下角可清理当前项目或全部现有记录。清理不停止正在运行的构建，确认后新产生的记录不受影响。CLI 与 MCP 查询工具不写入历史。

## 版本更新与语言

菜单栏面板右上角的「设置」可查看当前版本、最近一次检查、最新公开版本和 GitHub Releases。自动检查默认开启，用匿名 HEAD 读取 GitHub 最新公开 Release 的重定向，不访问 REST API 或读取页面内容，在启动和定时检查时按 24 小时间隔限制请求；也可关闭自动检查或手动点击「立即检查」。关闭自动检查不影响构建监控。对于私人仓库或未发布正式 Release 的仓库，界面会报告未找到公开版本，不会判断本机已是最新。检查失败时会保留上次确认的公开版本，同时显示本次失败和时间。监控工具不会下载、替换或安装更新。

发布正式 GitHub Release 时，需用和打包版本一致的标签。例如 `MARKETING_VERSION=0.1.0`（打包后为 `CFBundleShortVersionString`）对应标签 `v0.1.0`。草稿和预发行版本不会作为可用更新提示。检查行为见 [GitHub 最新 Release 链接](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases)。

「设置 → 语言」可选择跟随系统、简体中文或 English，立即生效，不修改 macOS 的语言偏好。跟随系统时，未支持的语言默认使用英语。欢迎参考 [本地化贡献指南](../CONTRIBUTING.md) 添加翻译。

## 许可证

[MIT](../LICENSE)。
