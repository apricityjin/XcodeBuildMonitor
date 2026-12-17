#!/usr/bin/env ruby
# Render the Homebrew formula from the exact npm archive to be distributed.
require "digest"
require "fileutils"
require "json"
require "open3"

abort "Usage: ruby #{File.basename(__FILE__)} NPM_TARBALL OUTPUT_DIRECTORY" unless ARGV.length == 2
archive, output = ARGV.map { |arg| File.expand_path(arg) }
abort "The npm archive must exist." unless File.file?(archive)

manifest, _, status = Open3.capture3("/usr/bin/tar", "-xOf", archive, "package/package.json")
abort "Could not read the npm manifest." unless status.success?
package = JSON.parse(manifest)
scope = package.fetch("name")[/\A@([a-z0-9][a-z0-9_-]*)\/xbm\z/, 1]
version = package.fetch("version")
abort "Expected a scoped xbm package with a stable release version." unless scope && /\A\d+\.\d+\.\d+\z/.match?(version)

template = File.join(__dir__, "xbm.rb.in")
formula = File.read(template).gsub("@VERSION@", version).gsub("@NPM_SCOPE@", "@#{scope}")
              .gsub("@SHA256@", Digest::SHA256.file(archive).hexdigest)
target = File.join(output, "Formula", "xbm.rb")
FileUtils.mkdir_p(File.dirname(target))
File.write(target, formula)
puts "Rendered Formula/xbm.rb for #{version}"
