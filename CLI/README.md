# xbm: local CLI and MCP for Xcode builds

xbm reads the current user's active macOS `xcodebuild` processes. It reports a
recent stage only when it can uniquely match a live XcodeBuildMCP log. It never
starts or stops a build, and it does not need the menu bar app to be open.

## Install

Requires macOS 14 or later (Apple silicon or Intel) and Node.js 20 or later.
A packaged install does not need Xcode's compiler.

After this version is published:

```sh
npm install --global @apricityjin/xbm
xbm --version
xbm status --json --workspace /absolute/path/to/your/checkout
```

## Connect an MCP client

Configure a **local stdio** server using the installed executable's absolute path
(find it with `command -v xbm`). Exact settings formats vary by client.

```json
{
  "mcpServers": {
    "xbm": {
      "command": "/absolute/path/to/xbm",
      "args": ["mcp", "--workspace", "/absolute/path/to/your/checkout"]
    }
  }
}
```

If an npm-installed launcher cannot find Node in the MCP client’s PATH, set
`command` to the absolute Node executable and prepend the installed
`@apricityjin/xbm/bin/xbm.mjs` path to `args`.

- `list_builds(workspace?)` lists active builds and their opaque IDs.
- `get_build_status(id, workspace?)` looks up an exact active instance, not just a PID.
- The optional launch scope limits visibility to that directory and its descendants.
  Tool arguments can narrow the scope, but not widen it. For a scoped request,
  builds with no provable workspace are omitted and their logs are not read.
- Results contain IDs, PIDs, titles, project basenames, configurations, actions,
  elapsed times, and observed or unknown stages. They exclude raw logs, full
  project or log paths, argv, environment, destinations, and progress estimates.
  A missing build does not imply success, failure, or that somebody stopped it.
- No network listener is created. GUI-only Xcode builds without an `xcodebuild`
  process and jobs with unmatched or ambiguous logs do not report a live stage.

## Build and test

Use Xcode 16 or later with Swift 6 to build the native helper. The helper is a
universal macOS 14 binary built from the menu bar app's shared scanner with the
signal path removed at compile time.

```sh
cd CLI
npm ci --ignore-scripts --registry=https://registry.npmjs.org/
npm run build:native
npm test
```

See the [release checklist](../packaging/README.md) for the reproducible npm and
Homebrew packages. Runtime dependencies and their original notices are included
with the release archive. See [third-party notices](THIRD_PARTY_NOTICES.md).
