# frozen_string_literal: true

module FastErb
  module Buffer
    WRITES = %i[append= << concat safe_expr_append=].freeze

    def self.install!
      return true if native?
      return false unless RUBY_ENGINE == "ruby" && ENV["FAST_ERB_DISABLE_NATIVE"] != "1"
      return false unless stock_methods?

      begin
        require "fast_erb/native"
      rescue LoadError
        require_relative "../../ext/fast_erb/native"
      end
      ActionView::OutputBuffer.prepend(NativeBuffer)
      true
    rescue LoadError
      false
    end

    def self.native?
      FastErb.const_defined?(:NativeBuffer, false) &&
        ActionView::OutputBuffer.ancestors.include?(NativeBuffer)
    end

    # Avoid bypassing applications' custom escaping or append hooks.
    def self.stock_methods?
      buffer = ActionView::OutputBuffer
      return false unless WRITES.all? do |name|
        method = buffer.instance_method(name)
        method.owner == buffer && method.source_location&.first&.end_with?("/action_view/buffers.rb")
      end

      safe = ActiveSupport::SafeBuffer
      probe = safe.new("<html>")
      return false unless probe.html_safe? && probe.instance_variable_get(:@html_unsafe).nil?
      probe.upcase!
      return false if probe.html_safe? || probe.instance_variable_get(:@html_unsafe).nil?

      builtin = [String.instance_method(:to_s), Integer.instance_method(:to_s), String.instance_method(:<<),
                 Integer.instance_method(:nil?), String.instance_method(:nil?), NilClass.instance_method(:nil?),
                 safe.instance_method(:nil?)]
      safety = [String.instance_method(:html_safe?), safe.instance_method(:html_safe?), safe.instance_method(:to_s)]
      escape = ERB::Util.method(:unwrapped_html_escape)
      builtin.all? { |m| m.source_location.nil? } &&
        safety.all? { |m| m.source_location&.first&.end_with?("/core_ext/string/output_safety.rb") } &&
        escape.owner == ActiveSupport::CoreExt::ERBUtil &&
        escape.source_location&.first&.end_with?("/core_ext/erb/util.rb") &&
        escape.super_method && !escape.super_method.source_location
    rescue NameError
      false
    end
    private_class_method :stock_methods?
  end
end
