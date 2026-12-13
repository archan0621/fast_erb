# frozen_string_literal: true

require "rails"

module FastErb
  class Railtie < Rails::Railtie
    initializer "fast_erb.install" do |app|
      next if ENV["FAST_ERB_DISABLE"] == "1" || app.config.enable_reloading

      ActiveSupport.on_load(:action_view) do
        handler = ActionView::Template::Handlers::ERB
        if handler.erb_implementation == handler::Erubi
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
          require_relative "fast_erb/turbo_helpers"
          FastErb::Buffer.install!
          FastErb::Attributes.install!
          FastErb::Numbers.install!
          FastErb::Paths.install!
          FastErb::Dates.install!
          FastErb::Translations.install!
          FastErb::Tags.install!
          FastErb::TurboHelpers.install!
          ActionView::CollectionRenderer.prepend(FastErb::Collections)
          handler.erb_implementation = FastErb::Compiler
        end
      end
    end
  end
end
