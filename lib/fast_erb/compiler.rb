# frozen_string_literal: true

module FastErb
  ERBHandler = ActionView::Template::Handlers::ERB
  IDENT = /[a-z][a-zA-Z0-9_]*/
  PATH = %r{[a-zA-Z0-9_-]+(?:/[a-zA-Z0-9_-]+)*}
  # Only accept a single literal path and one simple local. Never insert
  # arbitrary Ruby arguments into the generated method.
  RENDER = /\A\s*render(?:\s+|(?<paren>\()\s*)
            (?:(?<hash>partial:)\s*)?(?<quote>["'])(?<path>#{PATH})\k<quote>\s*,\s*
            (?(<hash>)locals:\s*\{\s*) (?<key>#{IDENT}):\s*(?<arg>#{IDENT})?\s*
            (?(<hash>)\}\s*) (?(<paren>)\)\s*)\z/x

  # Keep the original Erubi loop intact as the fallback. Observe Erubi tokens
  # rather than searching for code inside HTML, comments or quoted strings.
  class Compiler < ERBHandler::Erubi
    EACH = /\A\s*(?<rows>@?#{IDENT})\.each\s+do\s*\|(?<item>#{IDENT})\|\s*\z/
    Loop = Struct.new(:offset, :rows, :item, :prefix, :suffix, :call)

    def initialize(input, properties = {})
      @named_index = 0 unless input.include?("__fast_erb_named_")
      @link_literals = [] unless input.include?("__fast_erb_links")
      super
    end

    private

    def add_code(code)
      flush_newline_if_pending(src)
      offset = src.length
      super
      if @loop&.call && code.strip == "end"
        wrap_loop(@loop)
      end
      # Observe only the first expression after an iterator. Keep the Ruby
      # receiver and the block intact, even for indexing and custom each.
      @after_iterator = code.match?(/\.(?:each|each_with_index)\s+do\s*\|[^|]+\|\s*\z/)
      @loop = nil
      @inline_item = nil
      if !@escape && (match = EACH.match(code))
        @loop = Loop.new(offset, match[:rows], match[:item], +"", +"")
        @inline_item = match[:item]
      end
    end

    def add_text(text)
      if @loop
        (@loop.call ? @loop.suffix : @loop.prefix) << text
      end
      super
    end

    # For inline ERB the attributes live only for this template invocation.
    # A custom link helper must receive the original mutable keyword arguments.
    def add_postamble(postamble)
      @named_index&.times { |i| src.prepend("__fast_erb_named_#{i} = nil;") }
      if @link_literals && !@link_literals.empty?
        src.prepend("__fast_erb_links = ::FastErb::HelperCall.standard?(self, :link_to) && #{@link_literals.inspect};")
      end
      super
    end

    def add_expression(indicator, code)
      if @loop
        call = RENDER.match(code)
        if !@loop.call && indicator == "=" && call && (call[:arg] || call[:key]) == @loop.item
          @loop.call = call
        else
          @loop = nil
        end
      end
      if @inline_item && @link_literals && indicator == "=" && code.match?(/\A\s*link_to\b/)
        literals = []
        parsed = HelperCall.parse(code, @inline_item, literals, inline_index: @link_literals.size)
        if parsed && !literals.empty?
          @link_literals << literals.first
          code = "(__fast_erb_links ? (#{parsed.last}) : (#{code}))"
        end
      end
      if @after_iterator && @named_index && !@escape && indicator == "=" && code.match?(/\A\s*render\s/)
        if (expression = NamedPartial.expression(code, "__fast_erb_named_#{@named_index}"))
          @named_index += 1
          code = expression
        end
      end
      if !@escape && indicator == "=" && code.match?(/\A\s*image_tag\b/)
        code = ImageCall.expression(code) || code
      end
      @after_iterator = false
      super(indicator, code)
    end

    def wrap_loop(loop)
      rows = loop.rows
      path = loop.call[:path].dump
      key = loop.call[:key].to_sym.inspect
      # A bare name can be a helper. Never evaluate one to test eligibility.
      guard = rows.start_with?("@") ? "" : "defined?(#{rows}) == 'local-variable' && "
      call = "::FastErb.render_loop(self, @output_buffer, #{rows}, #{path}, #{key}, " \
             "#{loop.prefix.dump}, #{loop.suffix.dump})"
      src.insert(loop.offset, " unless #{guard}#{call};")
      src << " end;"
    end
  end
end
