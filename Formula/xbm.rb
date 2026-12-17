require "json"

class Xbm < Formula
  desc "Read-only xcodebuild status and local MCP server for macOS"
  homepage "https://github.com/apricityjin/XcodeBuildMonitor"
  url "https://github.com/apricityjin/XcodeBuildMonitor/releases/download/v0.1.0/apricityjin-xbm-0.1.0.tgz"
  sha256 "08340dcd3c9dfdc228cfa5bef155ad5ef77f847b6129899d108e075865dbd278"
  license "MIT"

  depends_on macos: :sonoma
  depends_on "node"

  def install
    libexec.install Dir["*"]
    (bin/"xbm").write <<~SH
      #!/bin/sh
      exec "#{Formula["node"].opt_bin}/node" "#{libexec}/bin/xbm.mjs" "$@"
    SH
    (bin/"xbm").chmod(0755)
  end

  test do
    command = (bin/"xbm").to_s.shellescape
    assert_equal version.to_s, shell_output("#{command} --version").strip
    result = JSON.parse(shell_output("#{command} status --json --workspace #{testpath.to_s.shellescape}"))
    assert_equal({ "schema_version" => 1, "state" => "ok", "builds" => [] }, result)
  end
end
