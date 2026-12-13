# frozen_string_literal: true

module FastErb
  module Compatibility
    # Check only contracts we depend on. Positional parameter names may
    # change. Optional keyword names are part of the calling convention.
    def self.signature?(klass, name, *expected, owner: klass)
      method = klass.instance_method(name)
      method.owner == owner && method.parameters.map { |kind, key| kind == :key ? key : kind } == expected
    rescue NameError
      false
    end

    def self.simple_backend?
      defined?(I18n::Backend::Simple::Implementation) &&
        I18n::Backend::Simple.public_method_defined?(:translations) &&
        I18n::Config.public_method_defined?(:available_locales_set) &&
        signature?(I18n::Backend::Simple, :lookup, :req, :req, :opt, :opt,
                   owner: I18n::Backend::Simple::Implementation) &&
        signature?(I18n::Backend::Simple, :translate, :req, :req, :opt, owner: I18n::Backend::Base)
    end
  end
end
