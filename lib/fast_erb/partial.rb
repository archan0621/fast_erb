# frozen_string_literal: true

module FastErb
  # Compile only field reads, literal-label conditionals and nested calls that
  # pass the same local. Rails' Erubi still emits all literal and escaped writes.
  class Partial < ERBHandler::Erubi
    LOCK = Mutex.new
    CACHE = :@_fast_erb_program

    def self.resolve(view, path, key, depth)
      throw :unsupported if depth > 8
      lookup = view.lookup_context
      prefixes = path.include?("/") ? [] : lookup.prefixes
      template = lookup.find_template(path, prefixes, true, [key])
      bind(view, template, key, depth)
    rescue ActionView::MissingTemplate
      throw :unsupported
    end

    def self.bind(view, template, key, depth = 0, collection: false)
      throw :unsupported unless eligible?(template, key, collection)
      # Keep code with its Rails template, never with a user or request.
      # Resolve children anew for each loop, respecting locale/variant/view paths.
      unless template.instance_variable_defined?(CACHE)
        compiled = compile(template, key)
        LOCK.synchronize do
          template.instance_variable_set(CACHE, compiled) unless template.instance_variable_defined?(CACHE)
        end
      end
      program = template.instance_variable_get(CACHE)
      throw :unsupported unless program
      code, calls, helpers, literals = program
      throw :unsupported unless helpers.all? { |name| HelperCall.standard?(view, name) }
      children = calls.map { |child, local| resolve(view, child, local, depth + 1) }
      code.call(template, children, literals)
    end

    def self.eligible?(template, key, collection)
      locals = collection ? [key.to_s, "#{key}_counter", "#{key}_iteration"] : [key.to_s]
      template.instance_of?(ActionView::Template) && !template.frozen? &&
        template.handler.instance_of?(ERBHandler) && template.format == :html &&
        !template.strict_locals? && template.locals == locals &&
        /\A#{IDENT}\z/.match?(key.to_s) &&
        !ActiveSupport::Delegation::RUBY_RESERVED_KEYWORDS.include?(key.to_s) &&
        !ERBHandler.escape_ignore_list.include?(template.type)
    end

    def self.compile(template, key)
      source = template.source.dup.force_encoding(Encoding::UTF_8)
      return false unless source.valid_encoding? && !ERBHandler::ENCODING_TAG.match?(source)
      source.chomp! if ERBHandler.strip_trailing_newlines
      catch(:unsupported) do
        calls = []
        helpers = []
        literals = []
        body = new(source, key, calls, helpers, literals).src
        # All generated names start with "_" and cannot collide with IDENT.
        # Only Erubi output and identifiers from the template enter this code.
        ruby = <<~CODE
          # frozen_string_literal: #{!!ActionView::Template.frozen_string_literal}
          ->(_template, _children, _literals) {
            ->(_view, _buffer, #{key}) do
              #{body}
            rescue ::StandardError => _error
              _template.send(:handle_render_error, _view, _error)
            end
          }
        CODE
        [eval(ruby, TOPLEVEL_BINDING, template.identifier, -2), calls, helpers.uniq, literals.freeze]
      end || false
    rescue SyntaxError
      false
    end

    def initialize(source, key, calls, helpers, literals)
      @key = key.to_s
      @calls = calls
      @helpers = helpers
      @literals = literals
      @value = /\A\s*#{@key}(?:\.#{IDENT}\??)?(?:\s+\?\s+"[\w -]*"\s+:\s+"[\w -]*")?\s*\z/
      super(source, bufvar: "_buffer", trim: ERBHandler.erb_trim_mode == "-")
    end

    private

    def add_code(_code)
      throw :unsupported
    end

    def add_expression(indicator, code)
      throw :unsupported unless indicator == "="
      if @value.match?(code)
        super
      elsif (call = RENDER.match(code)) && (call[:arg] || call[:key]) == @key
        flush_newline_if_pending(src)
        src << " _children[#{@calls.size}].call(_view, _buffer, #{@key});"
        @calls << [call[:path], call[:key].to_sym]
      elsif (helper = HelperCall.parse(code, @key, @literals))
        names, expression = helper
        @helpers.concat(names)
        super(indicator, expression)
      else
        throw :unsupported
      end
    end
  end
end
