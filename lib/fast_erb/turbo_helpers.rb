# frozen_string_literal: true

module FastErb
  module TurboHelpers
    PRE_CONTENT = ActionView::Helpers::TagHelper::PRE_CONTENT_STRINGS
    DEFAULT_CONTENT = PRE_CONTENT.default_proc

    def self.install!
      return unless defined?(::Turbo::Engine)
      return unless DEFAULT_CONTENT&.source_location&.first&.end_with?("/helpers/tag_helper.rb")

      if defined?(::Turbo::FramesHelper) &&
         Compatibility.signature?(::Turbo::FramesHelper, :turbo_frame_tag, :rest, :src, :target, :keyrest, :block) &&
         ::Turbo::FramesHelper.instance_method(:turbo_frame_tag).source_location&.first&.end_with?("/turbo/frames_helper.rb")
        ::Turbo::FramesHelper.prepend(Frames)
      end
      ActiveSupport.on_load(:turbo_streams_tag_builder) do
        FastErb::TurboHelpers.install_streams(self)
      end
    end

    def self.install_streams(builder)
      if defined?(::Turbo::Streams::ActionHelper)
        helper = ::Turbo::Streams::ActionHelper
        if Compatibility.signature?(builder, :turbo_stream_action_tag, :req, :target, :targets, :template, :keyrest, owner: helper) &&
           Compatibility.signature?(builder, :convert_to_turbo_stream_dom_id, :req, :include_selector, owner: helper) &&
           builder.method_defined?(:tag) && builder.instance_method(:tag).owner == ActionView::Helpers::TagHelper
          builder.prepend(Streams)
        end
      end

      if stock_builder_method?(builder, :initialize, :req)
        builder.prepend(StreamFormats)
      end
      return unless builder < Streams
      return unless stock_builder_method?(builder, :action, :req, :req, :opt, :method, :allow_inferred_rendering, :keyrest, :block) &&
                    stock_builder_method?(builder, :render_template, :req, :opt, :allow_inferred_rendering, :keyrest, :block)
      if %i[update replace].all? { |name| stock_builder_method?(builder, name, :req, :opt, :method, :keyrest, :block) }
        builder.prepend(BlockActions)
      end
    end

    def self.stock_builder_method?(builder, name, *parameters)
      Compatibility.signature?(builder, name, *parameters) &&
        builder.instance_method(name).source_location&.first&.end_with?("/turbo/streams/tag_builder.rb")
    end

    # Custom elements normally go through TagBuilder#method_missing. Keep
    # custom builders, src/target, model identifiers and other options on that path.
    module Frames
      def turbo_frame_tag(*ids, src: nil, target: nil, **attributes, &block)
        return super unless ids.length == 1 && src.nil? && target.nil?
        unless attributes.empty?
          return super unless attributes.size == 1 && attributes[:class].instance_of?(String)
        end
        id = ids.first
        return super unless id.instance_of?(String) && !id.respond_to?(:to_key) && !id.respond_to?(:to_ary)
        unless defined?(@_fast_erb_frame)
          @_fast_erb_frame = method(:tag).owner == ActionView::Helpers::TagHelper &&
                             method(:capture).owner == ActionView::Helpers::CaptureHelper &&
                             tag.instance_of?(ActionView::Helpers::TagHelper::TagBuilder) &&
                             !tag.class.method_defined?(:turbo_frame)
        end
        return super unless @_fast_erb_frame && tag.singleton_methods.empty? &&
                            PRE_CONTENT.default_proc.equal?(DEFAULT_CONTENT) && !PRE_CONTENT.key?("turbo-frame")

        unless attributes.empty?
          # Keep Rails capture, attribute ordering and class escaping. Skip
          # only the fixed name conversion in the default method_missing.
          builder = tag
          return super unless builder.method(:method_missing).owner == ActionView::Helpers::TagHelper::TagBuilder &&
                              !builder.class.method_defined?(:turbo_frame) && !builder.class.private_method_defined?(:turbo_frame) &&
                              builder.method(:tag_string).owner == ActionView::Helpers::TagHelper::TagBuilder
          attributes[:id] = ids.join("_")
          return builder.send(:tag_string, "turbo-frame", attributes, &block)
        end

        # Array#join in Turbo takes a snapshot of the ID before capture.
        escaped_id = ERB::Util.unwrapped_html_escape(ids.join("_"))
        content = capture(tag, &block) if block
        content = ERB::Util.unwrapped_html_escape(content) if content && !content.html_safe?
        %(<turbo-frame id="#{escaped_id}">#{content}</turbo-frame>).html_safe
      end
    end

    module StreamFormats
      HTML = [:html].freeze
      STREAM = [:turbo_stream, :html].freeze

      def initialize(view_context)
        # Turbo normally assigns formats |= [:html] for every new builder.
        # Skip revalidating the same formats on stock Action View contexts.
        return super unless ActionView::Base === view_context
        # Two views can share a lookup context but override different setters.
        lookup = view_context.lookup_context
        return super unless lookup.instance_of?(ActionView::LookupContext) &&
                            view_context.method(:formats).owner == ActionView::Base &&
                            view_context.method(:formats=).owner == ActionView::Base &&
                            lookup.method(:formats).owner == ActionView::LookupContext::Accessors &&
                            lookup.method(:formats=).owner == ActionView::LookupContext
        formats = lookup.formats
        return super unless formats == HTML || formats == STREAM
        @view_context = view_context
      end
    end

    # In the block-only form Turbo would build and forward two more option
    # hashes, then call capture. Keep Rails capture and a fresh builder.
    module BlockActions
      def update(target, content = nil, method: nil, **rendering, &block)
        return super unless block && content.nil? && method.nil? && rendering.empty? && fast_erb_target?(target)
        turbo_stream_action_tag :update, target: target, template: @view_context.capture(&block), method: nil
      end

      def replace(target, content = nil, method: nil, **rendering, &block)
        return super unless block && content.nil? && method.nil? && rendering.empty? && fast_erb_target?(target)
        turbo_stream_action_tag :replace, target: target, template: @view_context.capture(&block), method: nil
      end

      private

      def fast_erb_target?(target)
        target.instance_of?(String) && !target.respond_to?(:render_in) && !target.respond_to?(:to_key) &&
          !target.respond_to?(:to_ary) && instance_of?(::Turbo::Streams::TagBuilder) &&
          method(:action).owner == ::Turbo::Streams::TagBuilder &&
          method(:render_template).owner == ::Turbo::Streams::TagBuilder
      end
    end

    module Streams
      ACTIONS = %i[append prepend before after replace update remove].freeze

      # Turbo still resolves renderables and captures blocks in render_template.
      # Only combine the two fixed tags, preserving Turbo's template trust boundary.
      def turbo_stream_action_tag(action, target: nil, targets: nil, template: nil, **attributes)
        return super unless target.instance_of?(String) && targets.nil? && Symbol === action && ACTIONS.include?(action) &&
                            (attributes.empty? || (attributes.size == 1 && attributes.key?(:method) && attributes[:method].nil?)) &&
                            !target.respond_to?(:to_key) && !target.respond_to?(:to_ary) &&
                            (template.nil? || String === template) && singleton_methods.empty? &&
                            PRE_CONTENT.default_proc.equal?(DEFAULT_CONTENT) &&
                            !PRE_CONTENT.key?("turbo-stream") && !PRE_CONTENT.key?(:template) &&
                            method(:convert_to_turbo_stream_dom_id).owner == ::Turbo::Streams::ActionHelper &&
                            method(:tag).owner == ActionView::Helpers::TagHelper
        escaped = ERB::Util.unwrapped_html_escape(target)
        escaped = escaped.gsub('"', "&quot;") if escaped.include?('"')
        if action == :remove
          %(<turbo-stream action="remove" target="#{escaped}"></turbo-stream>).html_safe
        else
          %(<turbo-stream action="#{action}" target="#{escaped}"><template>#{template}</template></turbo-stream>).html_safe
        end
      end
    end
  end
end
