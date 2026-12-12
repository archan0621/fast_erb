# frozen_string_literal: true

module FastErb
  EVENTS = %w[render_partial.action_view !render_template.action_view !compile_template.action_view].freeze

  def self.supported?(view, buffer)
    lookup = view.lookup_context
    return false unless buffer.instance_of?(ActionView::OutputBuffer) && buffer.encoding == Encoding::UTF_8
    return false unless ActionView::Base.cache_template_loading && lookup.cache &&
                        lookup.view_paths.all? { |r| r.instance_of?(ActionView::FileSystemResolver) }
    return false unless ERBHandler.erb_implementation == Compiler && Encoding.default_internal == Encoding::UTF_8
    return false if ActionView::Base.annotate_rendered_view_with_filenames
    return false unless view.method(:render).owner == ActionView::Helpers::RenderingHelper &&
                        view.method(:in_rendering_context).owner == ActionView::Base &&
                        view.view_renderer.method(:render).owner == ActionView::Renderer &&
                        view.view_renderer.method(:render_partial).owner == ActionView::Renderer &&
                        view.method(:_run).owner == ActionView::Base &&
                        lookup.method(:find_template).owner == ActionView::LookupContext::ViewPaths &&
                        ActionView::PartialRenderer.instance_method(:render).owner == ActionView::PartialRenderer &&
                        ActionView::Template.instance_method(:render).owner == ActionView::Template

    notifier = ActiveSupport::Notifications.notifier
    EVENTS.none? { |event| notifier.listening?(event) }
  end

  def self.render_loop(view, buffer, rows, path, key, prefix, suffix)
    if Array === rows
      return false unless rows.instance_of?(Array) && !rows.empty?
    elsif defined?(::ActiveRecord::Relation) && ::ActiveRecord::Relation === rows
      # Delegate the load and preloading to Active Record before resolving
      # the template. A relation's empty? would issue a separate EXISTS query.
      return false unless rows.method(:each).source_location&.first&.end_with?("/relation/delegation.rb")
      rows = rows.records
      return false if rows.empty?
    else
      return false
    end
    return false unless supported?(view, buffer)
    lookup = view.lookup_context
    begin
      template = lookup.find_template(path, path.include?("/") ? [] : lookup.prefixes, true, [key])
    rescue ActionView::MissingTemplate
      return false
    end
    return false unless Partial.eligible?(template, key, false)

    render = catch(:unsupported) { Partial.bind(view, template, key) }
    unless render
      # Arbitrary helpers still run with Rails' own locals, buffer, yield,
      # virtual path and exception handling. Hoist the compile check and
      # avoid allocating a SafeBuffer to copy an already escaped child buffer.
      details = lookup.details_key
      paths = lookup.view_paths
      prefixes = lookup.prefixes.dup
      begin
        template.send(:compile!, view)
      rescue StandardError => error
        template.send(:handle_render_error, view, error)
      end
      method = template.method_name
      rows.each do |row|
        buffer.safe_append = prefix unless prefix.empty?
        locals = { key => row }
        if view.lookup_context.equal?(lookup) && lookup.details_key.equal?(details) &&
           lookup.view_paths.equal?(paths) && lookup.prefixes == prefixes
          begin
            child = view._run(method, template, locals, ActionView::OutputBuffer.new) { |*name| view._layout_for(*name) }
          rescue StandardError => error
            template.send(:handle_render_error, view, error)
          end
          if child.instance_of?(ActionView::OutputBuffer)
            buffer.safe_append = child.raw_buffer
          else
            buffer.append = child
          end
        else
          buffer.append = view.render(path, locals)
        end
        buffer.safe_append = suffix unless suffix.empty?
      end
      return true
    end

    # Rails appends a partial only after it returns. Roll back just the failing
    # row if an expression raises, without evaluating any getter a second time.
    raw = buffer.raw_buffer
    rows.each do |row|
      buffer.safe_append = prefix unless prefix.empty?
      start = raw.bytesize
      begin
        render.call(view, buffer, row)
      rescue StandardError
        raw.bytesplice(start, raw.bytesize - start, "")
        raise
      end
      buffer.safe_append = suffix unless suffix.empty?
    end
    true
  end

  # Preserve Rails' collection instrumentation, preload iterator, spacer and
  # RenderedTemplate objects. Use the compiled body only for uniform templates
  # that never read the implicit iteration locals.
  module Collections
    private

    def collection_with_template(view, template, layout, collection)
      return super unless template&.virtual_path && !layout && !@options[:cached] && !@options.key?(:locals) &&
                          FastErb.supported?(view, view.output_buffer)

      key = local_variable(template.virtual_path)
      render = catch(:unsupported) { Partial.bind(view, template, key, collection: true) }
      return super unless render

      collection.each_with_info.map do |object, _|
        buffer = ActionView::OutputBuffer.new
        render.call(view, buffer, object)
        build_rendered_template(buffer.to_s, template)
      end
    end
  end
end
