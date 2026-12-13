# frozen_string_literal: true

module FastErb
  module Dates
    # strftime already knows the English names. Use it directly only if every
    # translated directive in the selected immutable format agrees with Ruby.
    NAMES = { "%a" => [:abbr_day_names, Date::ABBR_DAYNAMES],
              "%A" => [:day_names, Date::DAYNAMES],
              "%b" => [:abbr_month_names, Date::ABBR_MONTHNAMES],
              "%B" => [:month_names, Date::MONTHNAMES] }.freeze
    TYPES = [Time, Date, DateTime, ActiveSupport::TimeWithZone].freeze
    # All directives in the English long format produce plain text. ISO 8601
    # for a zero-precision Ruby Time is %FT%T followed by Z or the UTC offset.
    LONG = "%B %d, %Y %H:%M"
    UTC_TAG = %(<time datetime="%FT%TZ">#{LONG}</time>).freeze
    OFFSET_TAG = %(<time datetime="%FT%T%:z">#{LONG}</time>).freeze
    STRFTIME = Time.instance_method(:strftime)
    UTC = Time.instance_method(:utc?)
    SINGLETON_METHODS = Object.instance_method(:singleton_methods)

    def self.install!
      helper = ActionView::Helpers::TranslationHelper
      tag = ActionView::Helpers::DateHelper
      return if helper < Localize
      return unless Compatibility.simple_backend? &&
                    Compatibility.signature?(I18n::Backend::Simple, :localize, :req, :req, :opt, :opt, owner: I18n::Backend::Base) &&
                    Compatibility.signature?(I18n::Backend::Simple, :translate_localization_format,
                                             :req, :req, :req, :req, owner: I18n::Backend::Base)
      return unless %i[l localize].all? do |name|
        method = helper.instance_method(name)
        method.owner == helper && method.source_location&.first&.end_with?("/helpers/translation_helper.rb")
      end
      method = tag.instance_method(:time_tag)
      return unless method.owner == tag && method.source_location&.first&.end_with?("/helpers/date_helper.rb")
      return unless [Time, Date, DateTime].all? { |type| type.instance_method(:strftime).source_location.nil? }

      helper.prepend(Localize)
      tag.prepend(TimeTag)
    end

    def self.formats(section, date)
      source = section[:formats]
      return unless source.instance_of?(Hash) && source.frozen?

      %i[short long default].each_with_object({}) do |key, usable|
        pattern = source[key]
        next unless pattern.instance_of?(String) && pattern.frozen? && pattern.encoding == Encoding::UTF_8 &&
                    pattern.valid_encoding? && /\A(?:[^%]|%[aAbBdmYHMSz])+\z/.match?(pattern)
        next unless NAMES.all? do |directive, (name, expected)|
          next true unless pattern.include?(directive)
          list = date[name]
          list.instance_of?(Array) && list.frozen? && list.all?(&:frozen?) && list == expected
        end
        usable[key] = pattern
      end.freeze
    end

    def self.verify(backend, date, time)
      return unless date.instance_of?(Hash) && date.frozen? && time.instance_of?(Hash) && time.frozen?
      return unless %i[l localize t t! translate].all? { |name| I18n.method(name).owner == I18n::Base }
      return unless %i[localize translate translate_localization_format].all? { |name| backend.method(name).owner == I18n::Backend::Base }
      return unless backend.method(:lookup).owner == I18n::Backend::Simple::Implementation

      date_formats = formats(date, date)
      time_formats = formats(time, date)
      return unless date_formats && time_formats
      @snapshot = [backend, date, time, date_formats, time_formats].freeze
    end

    # Consult the current backend and translations on every call. Switching
    # locale, reloading or replacing a translation invalidates the last plan.
    def self.pattern(object, format)
      return unless Symbol === format && (Time === object || Date === object)
      type = object.class
      return unless TYPES.include?(type) && SINGLETON_METHODS.bind_call(object).empty?
      config = I18n.config
      locale = config.locale
      return unless Symbol === locale && config.default_separator == "."
      backend = config.backend
      return unless backend.instance_of?(I18n::Backend::Simple) && backend.initialized?
      return if config.enforce_available_locales && !config.available_locales_set.include?(locale)
      data = backend.translations.fetch(locale, nil)
      return unless data

      date = data[:date]
      time = data[:time]
      snapshot = @snapshot
      unless snapshot && snapshot[0].equal?(backend) && snapshot[1].equal?(date) && snapshot[2].equal?(time)
        snapshot = verify(backend, date, time)
        return unless snapshot
      end
      snapshot[type == Date ? 3 : 4][format]
    end

    module Localize
      def localize(object, **options)
        return super unless options.empty? || (options.size == 1 && options.key?(:format))
        pattern = Dates.pattern(object, options[:format] || :default)
        pattern ? object.strftime(pattern) : super
      end
      alias l localize
    end

    module TimeTag
      def time_tag(object, *args, &block)
        return super if block || args.size > 1
        options = args.first
        return super unless args.empty? || (options.instance_of?(Hash) && !options.frozen?)
        pattern = Dates.pattern(object, options&.fetch(:format, nil) || :long)
        return super unless pattern

        if args.empty? && object.instance_of?(Time) && pattern == LONG && fast_erb_time_tag?
          # Only trusted constants and the built-in numeric/English formatter
          # contribute HTML. No translated literal or user method is inserted.
          format = UTC.bind_call(object) ? UTC_TAG : OFFSET_TAG
          return STRFTIME.bind_call(object, format).html_safe
        end

        options.delete(:format) if options
        content = object.strftime(pattern)
        attrs = { datetime: object.iso8601 }
        attrs = options.reverse_merge(attrs) if options
        content_tag("time", content, attrs)
      end

      private

      def fast_erb_time_tag?
        unless defined?(@_fast_erb_time_tag)
          @_fast_erb_time_tag = defined?(FastErb::NativeTags) && Tags.standard_link?(self) &&
            STRFTIME.owner == Time && UTC.owner == Time && !STRFTIME.source_location && !UTC.source_location &&
            Time.instance_method(:iso8601).source_location&.first&.end_with?("/time.rb")
        end
        @_fast_erb_time_tag && singleton_methods.empty? && @tag_builder.instance_of?(Tags::Builder) &&
          @tag_builder.singleton_methods.empty? && !Tags::TagHelper::PRE_CONTENT_STRINGS.key?("time")
      end
    end
  end
end
