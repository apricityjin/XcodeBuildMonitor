# Xcode Build Monitor

在 macOS 菜单栏查看 Agent、XcodeBuildMCP 或终端启动的本机 `xcodebuild` 任务，也可以单独请求停止某次构建。

## 下载

[下载 v0.4.0（Apple 芯片 DMG）](https://github.com/apricityjin/XcodeBuildMonitor/releases/download/v0.4.0/XcodeBuildMonitor-0.4.0-macos-arm64.dmg) · [SHA-256 校验文件](https://github.com/apricityjin/XcodeBuildMonitor/releases/download/v0.4.0/XcodeBuildMonitor-0.4.0-macos-arm64.dmg.sha256) · [发布说明](https://github.com/apricityjin/XcodeBuildMonitor/releases/tag/v0.4.0)

需要 Apple 芯片和 macOS 14 或更新版本。打开 DMG，将 App 拖到镜像里的「应用程序」。安装和运行无需 Xcode。

点击菜单栏的锤子图标查看构建。匹配到 XcodeBuildMCP 日志时，面板会显示最近观察到的编译文件和编译任务数。设置支持跟随系统、简体中文和英语。 诊断日志默认为本机开启，可在设置里查看或关闭。

历史按项目显示监控期间观察到的构建，可复制命令、查看用时和错误，并管理本地记录。历史仅保存在本机 `~/.xbm/`；没有可核实的结果时显示「未知」。

## CLI 与 MCP

`xbm` 只查询构建状态，也可以作为 Agent 的本地 MCP 服务，无需打开 App。

```sh
brew tap apricityjin/xcodebuildmonitor https://github.com/apricityjin/XcodeBuildMonitor.git
brew install apricityjin/xcodebuildmonitor/xbm
xbm status --json
```

从源码运行 App：安装 Xcode 16+，在仓库根目录执行 `make run`。

[接入 MCP](CLI/README.md#connect-an-mcp-client) · [使用与开发说明](docs/development.md) · [MIT 许可证](LICENSE)
