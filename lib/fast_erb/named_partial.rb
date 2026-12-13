# frozen_string_literal: true

module FastErb
  # A call-site-local template reference. Leave the receiver, iteration,
  # argument evaluation, local_assigns and the partial body to Ruby and Rails.
  class NamedPartial
    PAIR = /#{IDENT}:\s*#{IDENT}/
    LOCALS = /#{PAIR}(?:\s*,\s*#{PAIR})+/
    HTML = /formats:\s*\[\s*:html\s*\]/
    SHORT = /\Arender\s+(?<quote>["'])(?<path>#{PATH})\k<quote>\s*,\s*(?<args>#{LOCALS})\s*\z/
    LONG = /\Arender\s+partial:\s*(?<quote>["'])(?<path>#{PATH})\k<quote>\s*,\s*
            (?:(?<first>#{HTML})\s*,\s*)?locals:\s*\{\s*(?<args>#{LOCALS})\s*\}
            (?:\s*,\s*(?<last>#{HTML}))?\s*\z/x

    # Called during ERB compilation, never in the row loop.
    def self.compatible?
      Compatibility.signature?(ActionView::Template, :render, :req, :req, :opt, :implicit_locals, :add_to_stack, :block) &&
        Compatibility.signature?(ActionView::Base, :in_rendering_context, :req) &&
        Compatibility.signature?(ActionView::LookupContext, :find_template, :req, :opt, :opt, :opt, :opt,
                                 owner: ActionView::LookupContext::ViewPaths) &&
        Compatibility.signature?(ActionView::PartialRenderer, :render_partial_template, :req, :req, :req, :req, :req) &&
        Compatibility.signature?(ActionView::PartialRenderer, :find_template, :req, :req)
    rescue NameError
      false
    end

    def self.expression(code, variable)
      match = SHORT.match(code.strip)
      long = !match
      match ||= LONG.match(code.strip)
      return unless match && compatible?
      return if long && match[:first] && match[:last]
      args = match[:args].split(",").map { |pair| pair.split(":").map(&:strip) }
      keys = args.map(&:first)
      return unless keys.uniq == keys
      return if args.flatten.any? { |word| ActiveSupport::Delegation::RUBY_RESERVED_KEYWORDS.include?(word) }
      # Bare identifiers may call helpers. Test lexical binding before doing
      # template lookup, and never evaluate arguments speculatively.
      guards = args.map { |_, value| "defined?(#{value}) == 'local-variable'" }.join(" && ")
      html = !!(long && (match[:first] || match[:last]))
      plan = "::FastErb::NamedPartial.new(self, #{match[:path].dump}, #{keys.map(&:to_sym).inspect}, #{html}, #{long})"
      "((#{guards} && (#{variable} ||= #{plan}).usable?) ? #{variable}.render({#{match[:args]}}) : (#{code}))"
    end

    def initialize(view, path, keys, html, long)
      @view, @long, @html = view, long, html
      return unless ActionView::Base === view
      return unless FastErb.supported?(view, view.output_buffer)
      @lookup = view.lookup_context
      return unless @lookup.instance_of?(ActionView::LookupContext)
      @renderer = view.view_renderer
      return unless @renderer.instance_of?(ActionView::Renderer)
      return unless @renderer.method(:render_partial_to_object).owner == ActionView::Renderer
      return unless @renderer.method(:render_to_object).owner == ActionView::Renderer
      return unless ActionView::PartialRenderer.instance_method(:render_partial_template).owner == ActionView::PartialRenderer &&
                    ActionView::PartialRenderer.instance_method(:find_template).owner == ActionView::PartialRenderer
      @details, @paths, @prefixes = @lookup.details_key, @lookup.view_paths, @lookup.prefixes.dup
      prefixes = path.include?("/") ? [] : @prefixes
      details = html ? { formats: [:html] } : {}
      template = @lookup.find_template(path, prefixes, true, keys, details)
      return unless template.instance_of?(ActionView::Template) && template.format == :html &&
                    template.handler.instance_of?(ERBHandler) && !template.strict_locals? &&
                    template.method(:render).owner == ActionView::Template
      @template = template
    rescue ActionView::MissingTemplate
      # Let the original call report the lookup error with its normal context.
    end

    def usable?
      @template && @lookup.cache && @view.lookup_context.equal?(@lookup) && @view.view_renderer.equal?(@renderer) &&
        @lookup.details_key.equal?(@details) && @lookup.view_paths.equal?(@paths) &&
        @lookup.prefixes == @prefixes && @view.method(:render).owner == ActionView::Helpers::RenderingHelper &&
        EVENTS.none? { |name| ActiveSupport::Notifications.notifier.listening?(name) }
    end

    def render(locals)
      return body(locals) unless @long
      @view.in_rendering_context(@html ? { formats: [:html] } : {}) { body(locals) }
    end

    private

    def body(locals)
      @template.render(@view, locals) { |*name| @view._layout_for(*name) }
    end
  end
end
