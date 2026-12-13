# frozen_string_literal: true

module FastErb
  # The compiler supplies literal attributes only. Asset lookup and the
  # loading/decoding defaults belong to the current request.
  module Images
    Helper = ActionView::Helpers::AssetTagHelper
    Tags = ActionView::Helpers::TagHelper
    KEYS = %i[alt class id title loading decoding width height].freeze

    def self.install!
      @native = defined?(FastErb::NativeTags) && FastErb::NativeTags.respond_to?(:plain_context?) &&
                FastErb::Buffer.native?
      @enabled = Compatibility.signature?(Helper, :image_tag, :req, :opt) &&
                 Compatibility.signature?(Helper, :resolve_asset_source, :req, :req, :req) &&
                 Compatibility.signature?(Helper, :check_for_image_tag_errors, :req) &&
                 %i[image_tag check_for_image_tag_errors resolve_asset_source image_loading image_decoding].all? do |name|
                   Helper.instance_method(name).source_location&.first&.end_with?("/helpers/asset_tag_helper.rb")
                 end
    rescue NameError
      @enabled = false
    end

    def self.prefix(options)
      return unless @enabled && options.instance_of?(Hash)
      html = +"<img"
      options.each do |key, value|
        return unless KEYS.include?(key)
        if Integer === value && (key == :width || key == :height)
          text = value.to_s
        elsif value.instance_of?(String) && value.singleton_methods.empty? &&
              (value.encoding == Encoding::UTF_8 || value.ascii_only?) && value.valid_encoding?
          text = ERB::Util.unwrapped_html_escape(value)
        else
          return
        end
        html << %( #{key}="#{text}")
      end
      html.freeze
    end

    # Yield the already evaluated source to the original expression before
    # URL resolution. Never retry an asset lookup or suppress its exceptions.
    def self.render(view, source, prefix)
      unless @enabled && prefix && String === source && eligible?(view)
        return yield(source)
      end

      url = view.send(:resolve_asset_source, "image", source, nil)
      loading = view.image_loading
      decoding = view.image_decoding
      if !loading && !decoding && url.instance_of?(String) && url.singleton_methods.empty?
        return %(#{prefix} src="#{ERB::Util.unwrapped_html_escape(url)}" />).html_safe
      end

      # Rails appends configured defaults after src. Explicit attributes,
      # including empty strings, keep their original values and positions.
      options = { src: url }
      options[:loading] = loading if loading && !prefix.include?(' loading="')
      options[:decoding] = decoding if decoding && !prefix.include?(' decoding="')
      "#{prefix}#{view.send(:tag_builder).send(:tag_options, options, true)} />".html_safe
    end

    # Cache only the current view's stock helper configuration. A singleton
    # method or a replacement builder invalidates the shortcut immediately.
    def self.eligible?(view)
      cached = view.instance_variable_get(:@_fast_erb_image_builder) if @native
      if cached
        return FastErb::NativeTags.plain_context?(view, cached) &&
               cached.instance_variable_get(:@view_context).equal?(view) &&
               view.method(:image_tag).owner == Helper && view.method(:tag).owner == Tags
      end

      builder = standard_builder(view)
      return false unless builder
      if @native && !view.frozen? && FastErb::NativeTags.plain_context?(view, builder) &&
         builder.instance_variable_get(:@view_context).equal?(view)
        view.instance_variable_set(:@_fast_erb_image_builder, builder)
      end
      true
    end
    private_class_method :eligible?

    def self.standard_builder(view)
      return false unless ActionView::Base === view &&
                          view.method(:image_tag).owner == Helper &&
                          view.method(:check_for_image_tag_errors).owner == Helper &&
                          view.method(:image_loading).owner == Helper &&
                          view.method(:image_decoding).owner == Helper &&
                          view.method(:tag).owner == Tags &&
                          view.method(:tag_builder).owner == Tags &&
                          view.method(:ensure_valid_html5_tag_name).owner == Tags
      builder = view.send(:tag_builder)
      return false unless builder.instance_of?(Tags::TagBuilder)
      owner = builder.method(:tag_options).owner
      option = builder.method(:tag_option).owner
      return unless owner == Tags::TagBuilder || (defined?(FastErb::NativeTags) && owner == FastErb::NativeTags)
      builder if option == Tags::TagBuilder || option == FastErb::Tags::Attributes
    end
    private_class_method :standard_builder
  end
end
