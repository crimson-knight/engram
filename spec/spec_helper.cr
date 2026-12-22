require "spec"
require "file_utils"
require "../src/engram/version"
require "../src/engram/memory_file"
require "../src/engram/store"

# The specs run real git commands and install real git hooks. A developer whose
# global git config sets `core.hooksPath` would otherwise get those hooks written
# into their own shared hooks directory, so every git process started by the specs
# ignores the global and system config files.
ENV["GIT_CONFIG_GLOBAL"] = File::NULL
ENV["GIT_CONFIG_SYSTEM"] = File::NULL

module SpecHelper
  # Creates a fresh temp directory for a spec example and yields its path; always cleans up after.
  def self.with_tempdir(&)
    path = File.tempname("engram-spec")
    Dir.mkdir_p(path)
    begin
      yield path
    ensure
      FileUtils.rm_rf(path)
    end
  end

  # Writes *content* to *dir*/*filename* and returns the full path.
  def self.write_file(dir : String, filename : String, content : String) : String
    path = File.join(dir, filename)
    File.write(path, content)
    path
  end
end
