# frozen_string_literal: true

module FastErb
  module Tags
    Builder = ActionView::Helpers::TagHelper::TagBuilder
    TagHelper = ActionView::Helpers::TagHelper
    UrlHelper = ActionView::Helpers::UrlHelper

    # Static names only. Never retain app-provided keys, values or rendered HTML.
    NAMES = %w[datetime id class href title target rel src alt style width height role name
               value type placeholder tabindex for action method loading data-controller
               data-action data-turbo-frame data-turbo-method data-turbo-confirm].each_with_object({}) do |name, names|
      names[name] = names[name.to_sym] = name.freeze
    end.freeze
    DATA = %w[turbo turbo_frame turbo_action turbo_method turbo_confirm turbo_stream
              turbo_prefetch turbo_temporary turbo_permanent turbo_submits_with
              controller action].each_with_object({}) do |key, names|
      names[key] = names[key.to_sym] = "data-#{key.tr('_', '-')}".freeze
    end.freeze

    def self.install!
      return if Builder < Attributes
      return unless stock?(Builder, :content_tag_string, :tag_options, :tag_option, :prefix_tag_option)
      return unless ERB::Util.method(:xml_name_escape).source_location&.first&.end_with?("/core_ext/erb/util.rb")

      Builder.prepend(Attributes)
      return unless defined?(NativeTags) && FastErb::Buffer.native?
      return unless String.instance_method(:html_safe).source_location&.first&.end_with?("/core_ext/string/output_safety.rb")
      return unless ActiveSupport::SafeBuffer.instance_method(:initialize).source_location&.first&.end_with?("/core_ext/string/output_safety.rb")
      return unless ActiveSupport::SafeBuffer.method(:new).owner == Class
      return unless String.instance_method(:blank?).source_location&.first&.end_with?("/core_ext/object/blank.rb")
      return unless TagHelper::PRE_CONTENT_STRINGS.default_proc&.source_location&.first&.end_with?("/helpers/tag_helper.rb")

      Builder.prepend(NativeTags)
      return unless Hash.instance_method(:stringify_keys).source_location&.first&.end_with?("/core_ext/hash/keys.rb")
      return unless Hash.instance_method(:transform_keys).source_location.nil? && Symbol.instance_method(:name).source_location.nil?
      return unless stock?(TagHelper, :content_tag, :ensure_valid_html5_tag_name, :tag_builder)
      return unless stock?(UrlHelper, :link_to, :url_target, :convert_options_to_data_attributes, :link_to_remote_options?)

      UrlHelper.prepend(NativeLinks)
    end

    def self.stock?(owner, *names)
      names.all? do |name|
        origin = owner.instance_method(name)
        origin.owner == owner && origin.source_location&.first&.match?(%r{/action_view/helpers/(?:tag|url)_helper\.rb\z})
      end
    end

    module Attributes
      private

      def tag_option(key, value, escape)
        # Preserve the Rails path for arrays, hashes, regexes, nonstandard keys
        # and unescaped values. Quoted safe strings still need attribute escaping.
        if escape && Symbol === key && String === value && (name = NAMES[key])
          return fast_erb_attribute(name, value)
        end
        super
      end

      def prefix_tag_option(prefix, key, value, escape)
        if escape && prefix == :data && Symbol === key && String === value && (name = DATA[key]) &&
           instance_of?(Builder) && method(:tag_option).owner == Attributes
          return fast_erb_attribute(name, value)
        end
        super
      end

      def fast_erb_attribute(name, value)
        text = ERB::Util.unwrapped_html_escape(value)
        text = text.gsub('"', "&quot;") if text.include?('"')
        %(#{name}="#{text}")
      end
    end

    def self.standard_link?(view)
      defined?(ActionView::RoutingUrlFor) && view.is_a?(ActionView::Base) &&
        view.method(:content_tag).owner == TagHelper &&
        view.method(:tag_builder).owner == TagHelper &&
        view.method(:ensure_valid_html5_tag_name).owner == TagHelper &&
        view.method(:convert_options_to_data_attributes).owner == UrlHelper &&
        view.method(:link_to_remote_options?).owner == UrlHelper &&
        view.method(:url_target).owner == UrlHelper &&
        view.method(:url_for).owner == ActionView::RoutingUrlFor &&
        view.method(:url_for).source_location&.first&.end_with?("/action_view/routing_url_for.rb") &&
        view.send(:tag_builder).instance_of?(Builder) &&
        Builder.instance_method(:content_tag_string).owner == NativeTags &&
        Builder.instance_method(:tag_options).owner == NativeTags &&
        Builder.instance_method(:tag_option).owner == Attributes &&
        Builder.instance_method(:prefix_tag_option).owner == Attributes
    end
  end
end
