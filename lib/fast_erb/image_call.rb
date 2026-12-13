# frozen_string_literal: true

module FastErb
  # Only precompute attributes of a complete bare helper call. Keep the
  # original argument tokens on the fallback path for application overrides.
  module ImageCall
    SOURCE = /@?#{IDENT}(?:\[:#{IDENT}\]|\.#{IDENT})?/
    CALL = /\A\s*image_tag(?:\s*\(\s*(?<wrapped>)|\s+)(?<source>#{SOURCE})\s*,\s*
            (?<options>[^()]+?)(?(<wrapped>)\))\s*\z/x
    STRING = /"[^"\\#\r\n]*"|'[^'\\\r\n]*'/
    PAIR = /(#{IDENT}):\s*(#{STRING}|0|[1-9][0-9]{0,8})/
    OPTIONS = /\A#{PAIR}(?:\s*,\s*#{PAIR})*\s*,?\s*\z/

    def self.expression(code)
      call = CALL.match(code)
      return unless call && OPTIONS.match?(call[:options])
      # Reject Ruby keywords, invalid token sequences and non-call parse
      # shapes. The expression is never evaluated at compile time.
      return if ActiveSupport::Delegation::RUBY_RESERVED_KEYWORDS.include?(call[:source].split(/[.\[]/, 2).first)
      return unless Ripper.sexp(code)
      options = {}
      call[:options].scan(PAIR) do |key, value|
        return if options.key?(key.to_sym)
        options[key.to_sym] = value.start_with?('"', "'") ? value[1...-1] : value.to_i
      end
      prefix = Images.prefix(options)
      return unless prefix
      # The source may be a method, so evaluate it once even on fallback.
      "(::FastErb::Images.render(self, #{call[:source]}, #{prefix.dump}.freeze) { " \
        "|__fast_erb_image_value| image_tag(__fast_erb_image_value, #{call[:options]}) })"
    end
  end
end
