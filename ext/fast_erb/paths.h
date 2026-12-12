/* One integer argument to a stock named _path helper in an Action View.
 * Keep Rails' method dispatch. Never cache the request prefix or a URL. */
static VALUE path_strategy = Qnil, paths_module = Qnil;
static ID path_prefix, path_context, path_options, path_controller, path_defaults;
static ID path_routes, path_request, path_request_routes, path_script, path_optimized;
static ID path_plan, path_validate;
static VALUE controller_key, action_key;

static VALUE register_strategy(VALUE mod, VALUE strategy)
{
    path_strategy = strategy;
    paths_module = rb_path2class("FastErb::Paths");
    return Qnil;
}

static VALUE call_path(VALUE self, VALUE view, VALUE method, VALUE args, VALUE inner, VALUE strategy)
{
    VALUE argv[] = {view, method, args, inner, strategy};
    if (strategy != path_strategy || !NIL_P(inner) || !RB_TYPE_P(args, T_ARRAY) ||
        RARRAY_LEN(args) != 1 || !FIXNUM_P(rb_ary_entry(args, 0))) goto fallback;

    VALUE prefix = rb_ivar_get(self, path_prefix);
    if (NIL_P(prefix)) {
        if (RB_OBJ_FROZEN(self)) goto fallback;
        prefix = rb_funcall(paths_module, path_plan, 1, self);
        rb_ivar_set(self, path_prefix, NIL_P(prefix) ? Qfalse : prefix);
    }
    if (!plain_string(prefix)) goto fallback;
    VALUE defaults = rb_ivar_get(self, path_defaults);
    if (!plain_hash(defaults) || RHASH_SIZE(defaults) != 2 ||
        !RTEST(rb_hash_lookup(defaults, controller_key)) || !RTEST(rb_hash_lookup(defaults, action_key))) goto fallback;

    VALUE ctrl = rb_ivar_get(view, path_controller);
    VALUE options = rb_ivar_get(ctrl, path_options);
    if (NIL_P(options)) goto fallback;
    VALUE context = rb_ivar_get(view, path_context);
    if (NIL_P(context)) {
        if (RB_OBJ_FROZEN(view)) goto fallback;
        context = rb_funcall(paths_module, path_validate, 1, view);
        rb_ivar_set(view, path_context, NIL_P(context) ? Qfalse : context);
    }
    if (!RB_TYPE_P(context, T_ARRAY) || RARRAY_LEN(context) != 4 ||
        CLASS_OF(view) != rb_ary_entry(context, 0) || CLASS_OF(ctrl) != rb_ary_entry(context, 1) ||
        options != rb_ary_entry(context, 2)) goto fallback;

    VALUE routes = rb_ary_entry(context, 3);
    if (rb_funcall(view, path_routes, 0) != routes || rb_funcall(ctrl, path_routes, 0) != routes) goto fallback;
    VALUE request = rb_funcall(ctrl, path_request, 0);
    if (NIL_P(request) || rb_funcall(request, path_request_routes, 0) != routes) goto fallback;
    VALUE script = rb_funcall(request, path_script, 0);
    if (!plain_string(script) || RSTRING_LEN(script) || !RTEST(rb_funcall(view, path_optimized, 0))) goto fallback;

    VALUE out = rb_str_dup(prefix);
    append_integer(out, FIX2LONG(rb_ary_entry(args, 0)));
    return out;
fallback:
    return rb_call_super(5, argv);
}

static void init_fast_erb_paths(VALUE fast_erb)
{
    VALUE mod = rb_define_module_under(fast_erb, "NativePaths");
    rb_global_variable(&path_strategy);
    rb_global_variable(&paths_module);
    path_prefix = rb_intern("@_fast_erb_numeric_prefix");
    path_context = rb_intern("@_fast_erb_path_context");
    path_options = rb_intern("@_url_options");
    path_controller = rb_intern("@_controller");
    path_defaults = rb_intern("@options");
    path_routes = rb_intern("_routes");
    path_request = rb_intern("request");
    path_request_routes = rb_intern("routes");
    path_script = rb_intern("script_name");
    path_optimized = rb_intern("optimize_routes_generation?");
    path_plan = rb_intern("numeric_prefix");
    path_validate = rb_intern("view_context");
    controller_key = ID2SYM(rb_intern("controller"));
    action_key = ID2SYM(rb_intern("action"));
    rb_define_singleton_method(mod, "register_strategy", register_strategy, 1);
    rb_define_method(mod, "call", call_path, 5);
}
