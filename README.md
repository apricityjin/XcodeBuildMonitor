# Xcode Build Monitor

在 macOS 菜单栏查看 Agent、XcodeBuildMCP 或终端启动的本机 `xcodebuild` 任务。

## 菜单栏 App

在 macOS 14+ 上安装 Xcode 16+，然后在仓库根目录运行 `make run`。

点击菜单栏的锤子图标，查看各项构建的耗时。匹配到 XcodeBuildMCP 日志时，还能看到最近的构建阶段和目标。点击红色停止图标，只会向对应的构建发送中断请求。

## xbm CLI 与 MCP

`xbm` 只能查询构建状态，不需要打开菜单栏 App。需要 macOS 14+ 和 Node.js 20+。0.1.0 发布后，任选一种方式安装 CLI：

```sh
brew tap apricityjin/xcodebuildmonitor https://github.com/apricityjin/XcodeBuildMonitor.git
brew install apricityjin/xcodebuildmonitor/xbm
# 或
npm install -g @apricityjin/xbm
```

用 `xbm status --json` 查看构建，或将 `xbm mcp` 配置为 Agent 的本地 MCP 服务。

[接入 MCP](CLI/README.md) · [使用与开发说明](docs/development.md)
