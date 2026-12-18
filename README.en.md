# XcodeBuildMonitor

[简体中文](README.md) · English

A macOS menu bar app for local `xcodebuild` jobs started by agents, XcodeBuildMCP, or your terminal. See what’s building without switching back to Xcode, and stop an individual build when you need to.

## Features

- **Live build monitoring:** See active builds, schemes, configurations, projects, PIDs, and elapsed time. When a matching XcodeBuildMCP log is available, see the last observed stage, target, source file, and compilation task count. The count is not a completion percentage.
- **Stop one build:** Request an interruption for the selected build without stopping other jobs or the agent that launched it.
- **Build history:** Browse results, durations, and available compiler errors by project, or copy a build command. Delete a single record, clear a project, or clear all history. Unverified outcomes are shown as unknown.
- **Menu bar panel:** Switch between Builds, History, and Settings. Click outside to dismiss the panel; reopen it to return to Builds. Use English, Simplified Chinese, or follow your system language.
- **Updates and diagnostics:** Check manually or automatically and install signed updates from the app. Build history and diagnostic logs stay on your Mac in `~/.xbm/` and are not uploaded automatically. View or disable diagnostic logging in Settings.

## Install

Requires an **Apple silicon Mac** running **macOS 14 or later**. Download the DMG under **Assets** on [GitHub Releases](https://github.com/apricityjin/XcodeBuildMonitor/releases/latest), then drag the app into Applications. Open it and click the hammer icon in the menu bar. You don’t need Xcode to install or run the monitor itself.

## CLI and MCP

The repository also includes `xbm`, a separate, read-only CLI and local MCP server. It can query active builds without the menu bar app running. It does not start or stop builds or write to history. See the [CLI and MCP setup](CLI/README.md#connect-an-mcp-client) and [CLI source build instructions](CLI/README.md#build-and-test).

## Development

To run the app from source, use Xcode 16 or later and run `make run` from the repository root. Run tests with `make test`. See the [development notes](docs/development.md) and [contributing guide](CONTRIBUTING.md).

[MIT license](LICENSE)
