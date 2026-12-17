# Prepare xbm for npm and Homebrew

These steps build and inspect local artifacts. They do not publish to npm, create
a GitHub release, or write to a Homebrew tap. The menu bar app's cask is not part
of this release.

## Build and package

From the repository root on a Mac with Xcode 16+ and Node.js 20+:

```sh
ROOT="$PWD"
VERSION="$(node -p 'require("./CLI/package.json").version')"
mkdir -p "$ROOT/.build/release"
cd CLI
npm ci --ignore-scripts --registry=https://registry.npmjs.org/
npm run build:native
npm test
npm pack --ignore-scripts --pack-destination "$ROOT/.build/release"
TARBALL="$ROOT/.build/release/apricityjin-xbm-$VERSION.tgz"
npm publish "$TARBALL" --dry-run --ignore-scripts --registry=https://registry.npmjs.org/
```

Confirm both helper architectures and `minos 14.0`, and validate its ad hoc
signature. Inspect the archive's executable code, production dependencies,
MIT license and upstream notices. Do not package client settings, build logs,
signing material or local source paths.

Verify the exact tarball installs with no network or pre-existing cache:

```sh
SCRATCH="$(mktemp -d)"
npm install --offline --ignore-scripts --no-audit --no-fund \
  --cache "$SCRATCH/cache" --prefix "$SCRATCH/local" "$TARBALL"
XBM_TEST_BIN="$SCRATCH/local/node_modules/.bin/xbm" npm test
```

The release owner must verify the npm account with
`npm whoami --registry=https://registry.npmjs.org/` and confirm scope ownership
before publishing the exact tarball with public scoped access.

## Homebrew formula

Render the tap formula with the same npm tarball:

```sh
ruby "$ROOT/packaging/homebrew/render.rb" "$TARBALL" "$ROOT/.build/release/tap"
ruby -c "$ROOT/.build/release/tap/Formula/xbm.rb"
```

Check the archive URL and SHA-256 before updating `Formula/xbm.rb` in this
repository. For 0.1.0, the formula downloads the verified npm tarball from
GitHub Releases. No separate tap repository is needed.

```sh
brew tap apricityjin/xcodebuildmonitor https://github.com/apricityjin/XcodeBuildMonitor.git
brew install apricityjin/xcodebuildmonitor/xbm
brew test apricityjin/xcodebuildmonitor/xbm
```
