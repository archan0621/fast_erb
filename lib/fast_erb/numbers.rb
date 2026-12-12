# frozen_string_literal: true

require "active_support/number_helper/number_converter"

module FastErb
  module Numbers
    DEFAULTS = ActiveSupport::NumberHelper::NumberConverter::DEFAULTS
    FORMAT = DEFAULTS[:format].merge(round_mode: "default").freeze
    CURRENCY_FIELDS = %i[unit precision format negative_format].freeze
    CURRENCY_BASE = DEFAULTS[:currency][:format].except(*CURRENCY_FIELDS).freeze
    Currency = Data.define(:prefix, :suffix, :precision, :integer_suffix)
    CENTS = Array.new(100) { |n| (".%02d" % n).freeze }.freeze
    FLOAT_TO_D = Float.instance_method(:to_d)
    DECIMAL_TO_D = BigDecimal.instance_method(:to_d)
    STOCK_FLOAT = FLOAT_TO_D.source_location&.first&.end_with?("/bigdecimal/util.rb") &&
                  [Kernel.instance_method(:BigDecimal), BigDecimal.instance_method(:round),
                   Float.instance_method(:*), Float.instance_method(:round),
                   Integer.instance_method(:/)].all? { |m| !m.source_location }
    STOCK_DECIMAL = BigDecimal.method_defined?(:scale) &&
                    DECIMAL_TO_D.source_location&.first&.end_with?("/bigdecimal/util.rb") &&
                    %i[scale exponent round].all? { |m| !BigDecimal.instance_method(m).source_location }

    def self.install!
      helper = ActionView::Helpers::NumberHelper
      return if helper < Helpers
      return unless I18n::Backend::Simple.public_method_defined?(:translations) &&
                    defined?(I18n::Backend::Simple::Implementation) &&
                    I18n::Config.public_method_defined?(:available_locales_set)
      return unless stock_converters?(helper)
      @native_cents = respond_to?(:render_cents, true) && FastErb::Buffer.native? &&
        ActiveSupport::SafeBuffer.instance_method(:initialize).source_location&.first&.end_with?("/core_ext/string/output_safety.rb") &&
        ActiveSupport::SafeBuffer.method(:new).owner == Class &&
        String.instance_method(:html_safe).source_location&.first&.end_with?("/core_ext/string/output_safety.rb")

      helper.prepend(Helpers)
    end

    def self.format_cents(cents, layout)
      return render_cents(cents, layout.prefix, layout.suffix) if @native_cents
      digits = (cents / 100).to_s
      digits.insert(-4, ",") if cents >= 100_000
      "#{layout.prefix}#{digits}#{CENTS[cents % 100]}#{layout.suffix}".html_safe
    end

    def self.stock_converters?(helper)
      %i[delegate_number_helper_method escape_unsafe_options wrap_with_output_safety_handling
         valid_float? parse_float].each do |name|
        return false unless helper.private_method_defined?(name) &&
                            helper.instance_method(name).source_location&.first&.end_with?("/action_view/helpers/number_helper.rb")
      end
      support = ActiveSupport::NumberHelper
      converters = {
        number_to_currency: support::NumberToCurrencyConverter,
        number_to_delimited: support::NumberToDelimitedConverter,
        number_to_rounded: support::NumberToRoundedConverter,
        number_to_percentage: support::NumberToPercentageConverter
      }
      converters.all? do |name, converter|
        support.method(name).owner == support &&
          support.method(name).source_location&.first&.end_with?("/active_support/number_helper.rb") &&
          converter.method(:convert).owner == support::NumberConverter.singleton_class &&
          converter.instance_method(:convert).source_location&.first&.end_with?("/#{name}_converter.rb")
      end
    rescue NameError
      false
    end
    private_class_method :stock_converters?

    # Only specialize verified immutable translation data. A new backend,
    # store_translations or reload! replaces one of the checked objects. No
    # request data or formatted values are stored.
    def self.currency_format
      config = I18n.config
      locale = config.locale
      return unless Symbol === locale && config.default_separator == "."
      backend = config.backend
      return unless backend.instance_of?(I18n::Backend::Simple) && backend.initialized?
      return if config.enforce_available_locales && !config.available_locales_set.include?(locale)
      data = backend.translations.dig(locale, :number)
      return unless Hash === data

      snapshot = @snapshot
      if snapshot && snapshot[0].equal?(backend)
        return snapshot[5] if snapshot[1].equal?(data[:format]) && snapshot[2].equal?(data[:currency]) &&
                              snapshot[3].equal?(data[:precision]) && snapshot[4].equal?(data[:percentage])
      end

      entries = [backend, data[:format], data[:currency], data[:precision], data[:percentage]]
      return unless entries[1] == FORMAT && entries[1].frozen? && entries[1].values.all?(&:frozen?)
      return unless entries[3] == DEFAULTS[:precision] && entries[4] == DEFAULTS[:percentage]
      return unless I18n.method(:translate).owner == I18n::Base &&
                    backend.method(:translate).owner == I18n::Backend::Base &&
                    backend.method(:lookup).owner == I18n::Backend::Simple::Implementation
      entries[2..].each do |section|
        return unless section.instance_of?(Hash) && section.frozen? && section[:format].instance_of?(Hash) &&
                      section[:format].frozen? && section[:format].values.all?(&:frozen?)
      end

      currency = compile_currency(entries[2][:format])
      @snapshot = (entries << currency).freeze
      currency
    end

    # Recognize simple unit placement, including the Korean "%n%u" pattern.
    # Unusual separators, units requiring escaping and custom negatives stay on Rails.
    def self.compile_currency(options)
      return unless options.except(*CURRENCY_FIELDS) == CURRENCY_BASE
      unit, precision, format, negative = options.values_at(*CURRENCY_FIELDS)
      return unless Integer === precision && precision.between?(0, 12)
      return unless unit.instance_of?(String) && unit.encoding == Encoding::UTF_8 && unit.valid_encoding? &&
                    /\A[\p{Sc}\p{L}]{1,8}\z/.match?(unit)
      return unless format.instance_of?(String) && format.encoding == Encoding::UTF_8
      return if negative && negative != "-#{format}"

      prefix, suffix = case format
      when "%u%n" then [unit, ""]
      when "%n%u" then ["", unit]
      when "%u %n" then ["#{unit} ".freeze, ""]
      when "%n %u" then ["", " #{unit}".freeze]
      else return
      end
      fraction = precision.zero? ? "" : "." + "0" * precision
      Currency.new(prefix, suffix, precision, (fraction + suffix).freeze)
    end
    private_class_method :compile_currency

    def self.group(digits, length = digits.length, start = 0)
      position = length - 3
      while position > start
        digits.insert(position, ",")
        position -= 3
      end
      digits
    end

    def self.format(method, number, precision, layout)
      currency = method == :number_to_currency
      if Integer === number
        negative = number.negative?
        digits = number.abs.to_s
        decimals = ""
      else
        # Currency uses valid_bigdecimal before rounding. The other helpers
        # round a float's string representation instead.
        decimal = if Float === number
          currency ? number.to_d(0) : BigDecimal(number.to_s)
        else
          number
        end
        if currency
          negative = decimal.negative? && (decimal.abs * 10**precision) >= 0.5
          decimal = decimal.abs
        end
        rounded = decimal.round(precision, :default)
        negative = rounded.negative? unless currency
        digits, decimals = rounded.abs.to_s("F").split(".", 2)
      end

      group(digits) if currency
      digits << "." << decimals.ljust(precision, "0") if precision.positive?
      if currency
        negative ? "-#{layout.prefix}#{digits}#{layout.suffix}" : "#{layout.prefix}#{digits}#{layout.suffix}"
      else
        digits.prepend("-") if negative
        method == :number_to_percentage ? "#{digits}%" : digits
      end
    end

    module Helpers
      private

      def delegate_number_helper_method(method, number, options)
        return super unless options.instance_of?(Hash)
        return super unless Integer === number || ((Float === number || BigDecimal === number) && number.finite?)

        case method
        when :number_to_currency, :number_to_rounded, :number_to_percentage
          unless options.empty?
            return super unless options.size == 1 && options.key?(:precision)
            precision = options[:precision]
            return super unless Integer === precision && precision.between?(0, 12)
          end
          layout = Numbers.currency_format
          return super unless layout
          precision ||= method == :number_to_currency ? layout.precision : 3
          if Integer === number && method == :number_to_currency && precision == layout.precision &&
             number >= 0 && number < 1_000_000
            # Only one delimiter is possible, no decimal conversion or rounding.
            digits = number.to_s
            digits.insert(-4, ",") if number >= 1000
            return "#{layout.prefix}#{digits}#{layout.integer_suffix}".html_safe
          end
          if method == :number_to_currency && precision == 2 && Float === number &&
             number >= 0 && number < 1_000_000
            return super unless STOCK_FLOAT && Float.instance_method(:to_d) == FLOAT_TO_D

            # The rounded product is only a candidate. Accept it if division
            # reproduces the exact input Float. At most eight significant
            # digits are needed, so to_d(0) needs no decimal rounding here.
            cents = (number * 100).round
            return Numbers.format_cents(cents, layout) if cents / 100.0 == number
          elsif method == :number_to_currency && precision == 2 && number.instance_of?(BigDecimal) &&
                STOCK_DECIMAL && number.positive? && number.scale <= 2 && number.exponent <= 6
            return super unless BigDecimal.instance_method(:to_d) == DECIMAL_TO_D

            # SQL DECIMAL amounts that already fit the requested scale need
            # neither rounding nor conversion through a binary float.
            digits = number.to_s("F")
            point = digits.index(".")
            digits << "0" if digits.length == point + 2
            digits.insert(point - 3, ",") if point > 3
            return "#{layout.prefix}#{digits}#{layout.suffix}".html_safe
          end
          Numbers.format(method, number, precision, layout).html_safe
        when :number_to_delimited
          return super unless options.empty? && Numbers.currency_format
          digits = number.to_s
          Numbers.group(digits, digits.index(".") || digits.length, digits.start_with?("-") ? 1 : 0).html_safe
        else
          super
        end
      end
    end
  end
end
