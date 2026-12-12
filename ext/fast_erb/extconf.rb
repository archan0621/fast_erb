# frozen_string_literal: true

# RubyGems still invokes make, even when this build skips the extension.
def skip_extension
  File.write("Makefile", "all install clean distclean:\n\t@:\n")
  exit 0
end

skip_extension unless RUBY_ENGINE == "ruby" && ENV["FAST_ERB_DISABLE_NATIVE"] != "1"

require "rbconfig"
skip_extension unless File.file?(File.join(RbConfig::CONFIG.fetch("rubyhdrdir", ""), "ruby/ruby.h"))

begin
  require "mkmf"
  supported = try_compile("#include <ruby.h>\n#include <ruby/encoding.h>\nint main(void) { return 0; }")
rescue LoadError, RuntimeError
  supported = false
end
skip_extension unless supported

create_makefile("fast_erb/native")
