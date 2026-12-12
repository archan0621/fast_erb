# frozen_string_literal: true

module FastErb
  module Paths
    def self.install!
      return unless defined?(ActionDispatch::Routing::RouteSet) && ActionPack::VERSION::STRING == "8.1.2"
      helper = ActionDispatch::Routing::RouteSet::NamedRouteCollection::UrlHelper::OptimizedUrlHelper
      return unless helper.instance_method(:optimized_helper).source_location&.first&.end_with?("/routing/route_set.rb")
      return unless ActionDispatch::Journey::Route.instance_method(:format).source_location&.first&.end_with?("/journey/route.rb")

      helper.prepend(SingleSegment)
    end

    # Only collapse static segments before a single terminal parameter, with
    # an optional (.format). Rails still handles constraints, host, params,
    # script_name, engines, anchors, URL options, escaping and missing IDs.
    def self.plan(route, key)
      return unless route.instance_of?(ActionDispatch::Journey::Route)
      format = route.instance_variable_get(:@path_formatter)
      return unless format.instance_of?(ActionDispatch::Journey::Format)
      parts = format.instance_variable_get(:@parts).dup
      if parts.last.instance_of?(ActionDispatch::Journey::Format)
        extension = parts.pop.instance_variable_get(:@parts)
        return unless extension.size == 2 && extension.first == "." &&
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
        return super unless @arg_size == 1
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
