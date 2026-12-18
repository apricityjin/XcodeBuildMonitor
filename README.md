# XcodeBuildMonitor

简体中文 · [English](README.en.md)

在 macOS 菜单栏查看 Agent、XcodeBuildMCP 或终端启动的本机 `xcodebuild` 任务。不用切回 Xcode 就能了解构建状态，也可以单独停止某次构建。

## 功能

- **实时监控**：查看运行中的构建、Scheme、配置、项目、PID 和用时。匹配到 XcodeBuildMCP 日志时，还会显示最近观察到的阶段、目标和编译文件，以及观察到的编译任务数。这不是总体完成百分比。
- **单独停止**：向选中的构建发出中断请求，不停止其他构建或启动它的 Agent。
- **构建历史**：按项目查看状态、用时和可获取的编译错误，复制构建命令。可删除单条、清理当前项目或清理全部；无法确认的结果显示为「未知」。
- **菜单栏面板**：在构建、历史和设置间切换。点击面板外自动收起，再次打开回到构建主页。支持跟随系统、简体中文和英语。
- **更新与诊断**：支持手动和自动检查，并在 App 内安装签名更新。构建历史和诊断日志保存在本机 `~/.xbm/`，不会自动上传；诊断日志可在设置中查看或关闭。

## 安装

需要 **Apple 芯片**和 **macOS 14 或更新版本**。到 [GitHub Releases](https://github.com/apricityjin/XcodeBuildMonitor/releases/latest) 的 **Assets** 下载 DMG，打开后把 App 拖进「应用程序」。运行后点击菜单栏的锤子图标。安装和使用监控工具本身不需要 Xcode。

## CLI 与 MCP

仓库另有只读工具 `xbm`。它能查询活动构建，也可作为 Agent 的本地 MCP 服务，不需要打开菜单栏 App。它不会启动或停止构建，也不会写入历史。参见 [CLI 与 MCP 配置](CLI/README.md#connect-an-mcp-client)和[从源码构建 CLI](CLI/README.md#build-and-test)。

## 开发

从源码运行 App 需要 Xcode 16 或更新版本。在仓库根目录运行 `make run`，用 `make test` 运行测试。更多信息见[开发说明](docs/development.md)和[贡献指南](CONTRIBUTING.md)。

[MIT 许可证](LICENSE)
