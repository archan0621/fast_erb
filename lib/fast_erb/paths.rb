# frozen_string_literal: true

module FastErb
  module Paths
    def self.install!
      return unless defined?(ActionDispatch::Routing::RouteSet::NamedRouteCollection::UrlHelper::OptimizedUrlHelper) &&
                    defined?(ActionDispatch::Journey::Format::Parameter) &&
                    defined?(ActionDispatch::Journey::Format::ESCAPE_SEGMENT) &&
                    defined?(ActionDispatch::Journey::Route)
      helper = ActionDispatch::Routing::RouteSet::NamedRouteCollection::UrlHelper::OptimizedUrlHelper
      return unless Compatibility.signature?(helper, :optimized_helper, :req) &&
                    helper.private_method_defined?(:raise_generation_error) &&
                    ActionDispatch::Journey::Format::Parameter.method_defined?(:escape) &&
                    ActionDispatch::Journey::Format::Parameter.method_defined?(:escaper)
      return unless helper.instance_method(:optimized_helper).source_location&.first&.end_with?("/routing/route_set.rb")
      return unless ActionDispatch::Journey::Route.instance_method(:format).source_location&.first&.end_with?("/journey/route.rb")

      helper.prepend(SingleSegment)
      return unless defined?(NativePaths) && FastErb::Buffer.native?
      return unless defined?(ActionDispatch::Routing::RouteSet::PATH) &&
                    Compatibility.signature?(helper, :call, :req, :req, :req, :req, :req)
      return unless helper.instance_method(:call).source_location&.first&.end_with?("/routing/route_set.rb")
      return unless Integer.instance_method(:to_param).source_location&.first&.end_with?("/core_ext/object/to_query.rb")
      return unless ActionDispatch::Http::URL.method(:path_for).source_location&.first&.end_with?("/action_dispatch/http/url.rb")

      NativePaths.register_strategy(ActionDispatch::Routing::RouteSet::PATH)
      helper.prepend(NativePaths)
    rescue NameError
      nil
    end

    def self.numeric_prefix(helper)
      parts = helper.instance_variable_get(:@required_parts)
      return unless parts.instance_of?(Array) && parts.size == 1
      segments = plan(helper.instance_variable_get(:@route), parts.first)
      return unless segments && segments.first.encoding == Encoding::UTF_8 &&
                    segments.last.escaper.equal?(ActionDispatch::Journey::Format::ESCAPE_SEGMENT)
      segments.first
    end

    # Only after Rails has initialized its frozen controller options. Keep
    # the guard on this view, never on a process-wide helper or route.
    def self.view_context(view)
      return unless defined?(ActionView::RoutingUrlFor) && defined?(ActionController::Base)
      return unless ActionView::Base === view && view.method(:controller).owner == ActionView::Helpers::ControllerHelper &&
                    view.method(:url_options).owner == ActionView::RoutingUrlFor &&
                    view.method(:optimize_routes_generation?).owner == ActionView::RoutingUrlFor
      controller = view.controller
      return unless ActionController::Base === controller && controller.method(:url_options).owner == ActionController::UrlFor &&
                    controller.method(:optimize_routes_generation?).owner == ActionDispatch::Routing::UrlFor &&
                    controller.method(:default_url_options).source_location&.first&.end_with?("/routing/url_for.rb")
      return unless [view, controller].all? do |object|
        object.method(:_routes).source_location&.first&.end_with?("/routing/route_set.rb")
      end
      routes = view._routes
      return unless routes.instance_of?(ActionDispatch::Routing::RouteSet) &&
                    routes.method(:find_script_name).owner == ActionDispatch::Routing::RouteSet &&
                    routes.method(:optimize_routes_generation?).owner == ActionDispatch::Routing::RouteSet
      options = controller.instance_variable_get(:@_url_options)
      return unless options.instance_of?(Hash) && options.frozen? && options.size == 4 &&
                    %i[host port protocol _recall].all? { |key| options.key?(key) }
      [view.class, controller.class, options, routes].freeze
    rescue NameError
      nil
    end

    # Only collapse static segments before a single terminal parameter, with
    # an optional (.format). Rails still handles constraints, host, params,
    # script_name, engines, anchors, URL options, escaping and missing IDs.
    def self.plan(route, key)
      return unless route.instance_of?(ActionDispatch::Journey::Route)
      format = route.instance_variable_get(:@path_formatter)
      return unless format.instance_of?(ActionDispatch::Journey::Format)
      parts = format.instance_variable_get(:@parts)
      return unless parts.instance_of?(Array)
      parts = parts.dup
      if parts.last.instance_of?(ActionDispatch::Journey::Format)
        extension = parts.pop.instance_variable_get(:@parts)
        return unless extension.instance_of?(Array) && extension.size == 2 && extension.first == "." &&
                      extension.last.instance_of?(ActionDispatch::Journey::Format::Parameter) &&
                      extension.last.name == :format && key != :format
      end
      param = parts.pop
      return unless param.instance_of?(ActionDispatch::Journey::Format::Parameter) && param.name == key
      return unless parts.all? { |part| part.instance_of?(String) && part.ascii_only? }
      [parts.join.freeze, param].freeze
    end

    module SingleSegment
      private

      def optimized_helper(args)
        return super unless @arg_size == 1 && @required_parts.instance_of?(Array) && @required_parts.size == 1
        unless defined?(@_fast_erb_path)
          return super if frozen?
          @_fast_erb_path = Paths.plan(@route, @required_parts.first)
        end
        return super unless @_fast_erb_path

        value = args.first.to_param
        raise_generation_error(args) if value.nil? || value.empty?
        if value.instance_of?(String) && value.ascii_only? && /\A-?[0-9]+\z/.match?(value) &&
           @_fast_erb_path.last.escaper.equal?(ActionDispatch::Journey::Format::ESCAPE_SEGMENT)
          @_fast_erb_path.first + value
        else
          @_fast_erb_path.first + @_fast_erb_path.last.escape(value)
        end
      end
    end
  end
end
