# frozen_string_literal: true

require "rails"

module FastErb
  # Inspect installed hooks without creating a view or opening a connection.
  # Individual renders still have their own eligibility checks.
  def self.integration_status
    return { compiler: :disabled } if ENV["FAST_ERB_DISABLE"] == "1"
    return { compiler: :reloading } if Rails.application&.config&.enable_reloading
    return { compiler: :not_installed } unless defined?(FastErb::Compiler) &&
      ActionView::Template::Handlers::ERB.erb_implementation == Compiler

    helper = ActionDispatch::Routing::RouteSet::NamedRouteCollection::UrlHelper::OptimizedUrlHelper if
      defined?(ActionDispatch::Routing::RouteSet::NamedRouteCollection::UrlHelper::OptimizedUrlHelper)
    {
      compiler: :installed,
      multi_local: NamedPartial.compatible? ? :available : :incompatible_api,
      routes: helper && helper < Paths::SingleSegment ? :installed : :incompatible_api,
      native_routes: native_status(helper, :NativePaths),
      native_attributes: ENV["FAST_ERB_DISABLE_ATTRIBUTES"] == "1" ? :disabled :
        native_status(defined?(ActiveModel::LazyAttributeSet) && ActiveModel::LazyAttributeSet, :NativeAttributes),
      dates: ActionView::Helpers::TranslationHelper < Dates::Localize ? :installed : :incompatible_api,
      translations: ActionView::Helpers::TranslationHelper < Translations::PlainText ? :installed : :incompatible_api
    }
  end

  def self.native_status(target, extension)
    return :disabled if ENV["FAST_ERB_DISABLE_NATIVE"] == "1"
    return :native_unavailable unless Buffer.native? && const_defined?(extension, false)
    return :not_loaded unless target
    target < const_get(extension, false) ? :installed : :incompatible_api
  end
  private_class_method :native_status

  class Railtie < Rails::Railtie
    initializer "fast_erb.install" do |app|
      next if ENV["FAST_ERB_DISABLE"] == "1" || app.config.enable_reloading

      ActiveSupport.on_load(:action_view) do
        handler = ActionView::Template::Handlers::ERB
        if handler.erb_implementation == handler::Erubi
          require_relative "fast_erb/compatibility"
          require_relative "fast_erb/compiler"
          require_relative "fast_erb/helper_call"
          require_relative "fast_erb/partial"
          require_relative "fast_erb/renderer"
          require_relative "fast_erb/named_partial"
          require_relative "fast_erb/buffer"
          require_relative "fast_erb/attributes"
          require_relative "fast_erb/numbers"
          require_relative "fast_erb/paths"
          require_relative "fast_erb/dates"
          require_relative "fast_erb/translations"
          require_relative "fast_erb/tags"
          require_relative "fast_erb/images"
          require_relative "fast_erb/image_call"
          require_relative "fast_erb/turbo_helpers"
          FastErb::Buffer.install!
          FastErb::Attributes.install!
          FastErb::Numbers.install!
          FastErb::Paths.install!
          FastErb::Dates.install!
          FastErb::Translations.install!
          FastErb::Tags.install!
          FastErb::Images.install!
          FastErb::TurboHelpers.install!
          ActionView::CollectionRenderer.prepend(FastErb::Collections)
          handler.erb_implementation = FastErb::Compiler
        end
      end
    end
  end
end
