# frozen_string_literal: true

module FastErb
  module Translations
    def self.install!
      return unless Compatibility.simple_backend? && I18n.method(:translate).owner == I18n::Base &&
                    I18n.respond_to?(:normalize_keys) && I18n.method(:normalize_keys).owner == I18n::Base &&
                    I18n.method(:normalize_keys).parameters.map(&:first) == %i[req req req opt]
      helper = ActionView::Helpers::TranslationHelper
      return unless %i[t translate].all? { |m| helper.instance_method(m).owner == helper }
      helper.prepend(PlainText)
    end

    # Resolve plain text from the current locale each time. There is no cache
    # of catalog values or lookup misses. Fall back before evaluating callable
    # entries, aliases, interpolations, HTML keys or custom backend behavior.
    module PlainText
      def translate(key, **options)
        return super unless options.empty? && !block_given? && (key.instance_of?(String) || Symbol === key)
        text = key.to_s
        return super if text.empty? || text.start_with?(".") || text.end_with?("html")

        config = I18n.config
        locale = config.locale
        backend = config.backend
        return super unless Symbol === locale && config.default_separator == "." &&
                            backend.instance_of?(I18n::Backend::Simple) && backend.initialized? &&
                            (!config.enforce_available_locales || config.available_locales_set.include?(locale))
        unless defined?(@_fast_erb_translations) && @_fast_erb_translations.equal?(backend)
          return super unless backend.method(:translate).owner == I18n::Backend::Base &&
                              backend.method(:lookup).owner == I18n::Backend::Simple::Implementation &&
                              I18n.method(:translate).owner == I18n::Base
          @_fast_erb_translations = backend
        end

        entry = backend.translations
        I18n.normalize_keys(locale, key, nil).each do |part|
          return super unless Hash === entry
          entry = entry.fetch(part, nil)
        end
        return super unless entry.instance_of?(String) && !entry.include?("%")
        entry.dup
      end
      alias t translate
    end
  end
end
