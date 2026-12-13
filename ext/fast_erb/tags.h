/* Optional Rails tag paths. Unknown keys, booleans, JSON, safe strings and
 * objects with singleton methods are handled by the original Ruby methods. */
static ID tag_eligible, tag_eligible_for, tag_builder;
static VALUE tag_module, tag_names, data_names, tag_builder_class;
static VALUE data_key, href_key, method_key, pre_content, link_name;

static void load_tag_maps(void)
{
    if (NIL_P(tag_module)) {
        VALUE mod = rb_path2class("FastErb::Tags");
        tag_names = rb_const_get(mod, rb_intern("NAMES"));
        data_names = rb_const_get(mod, rb_intern("DATA"));
        tag_builder_class = rb_const_get(mod, rb_intern("Builder"));
        pre_content = rb_const_get(rb_const_get(mod, rb_intern("TagHelper")), rb_intern("PRE_CONTENT_STRINGS"));
        tag_module = mod;
    }
}

static inline int tag_string(VALUE value)
{
    if (!plain_string(value)) return 0;
    int enc = rb_enc_get_index(value);
    return (enc == utf8 || enc == rb_usascii_encindex()) &&
        rb_enc_str_coderange(value) != ENC_CODERANGE_BROKEN;
}

static inline int plain_hash(VALUE value)
{
    return RB_TYPE_P(value, T_HASH) && CLASS_OF(value) == rb_cHash;
}

struct tag_attributes {
    VALUE out;
    VALUE names;
    int supported;
    int link;
};

static int write_attr(VALUE key, VALUE value, VALUE arg)
{
    struct tag_attributes *state = (struct tag_attributes *)arg;
    if (!SYMBOL_P(key) && !tag_string(key)) goto unsupported;
    if (state->link && state->names == tag_names &&
        (!SYMBOL_P(key) || key == href_key || key == method_key)) goto unsupported;

    if (state->names == tag_names && plain_hash(value) &&
        (key == data_key || (!SYMBOL_P(key) && RSTRING_LEN(key) == 4 && !memcmp(RSTRING_PTR(key), "data", 4)))) {
        state->names = data_names;
        rb_hash_foreach(value, write_attr, arg);
        state->names = tag_names;
        return state->supported ? ST_CONTINUE : ST_STOP;
    }

    VALUE name = rb_hash_lookup(state->names, key);
    if (NIL_P(name) || !tag_string(value)) goto unsupported;
    rb_str_cat(state->out, " ", 1);
    rb_str_append(state->out, name);
    rb_str_cat(state->out, "=\"", 2);
    append_escaped(state->out, value);
    rb_str_cat(state->out, "\"", 1);
    return ST_CONTINUE;
unsupported:
    state->supported = 0;
    return ST_STOP;
}

static int write_attrs(VALUE out, VALUE attrs, int link)
{
    if (NIL_P(attrs)) return 1;
    if (!plain_hash(attrs)) return 0;
    if (RHASH_EMPTY_P(attrs)) return 1;
    struct tag_attributes state = { out, tag_names, 1, link };
    rb_hash_foreach(attrs, write_attr, (VALUE)&state);
    return state.supported;
}

/* Standalone tag.attributes, void elements and Rails' other tag generators. */
static VALUE fast_tag_options(int argc, VALUE *argv, VALUE self)
{
    if ((argc != 1 && argc != 2) || (argc == 2 && argv[1] != Qtrue)) goto fallback;
    load_tag_maps();
    if (CLASS_OF(self) != tag_builder_class || !plain_hash(argv[0])) goto fallback;
    if (RHASH_EMPTY_P(argv[0])) return Qnil;
    VALUE out = rb_utf8_str_new("", 0);
    if (!write_attrs(out, argv[0], 0)) goto fallback;
    return RSTRING_LEN(out) ? out : Qnil;
fallback:
    return rb_call_super(argc, argv);
}

/* Write directly into a new SafeBuffer. This buffer never escapes before
 * all dynamic fields have passed the same escaping as OutputBuffer#<<. */
static VALUE start_tag(const char *prefix, long length)
{
    VALUE out = rb_obj_alloc(safe_buffer);
    Check_Type(out, T_STRING);
    rb_enc_associate_index(out, utf8);
    rb_str_cat(out, prefix, length);
    return out;
}

static VALUE fast_content_tag(int argc, VALUE *argv, VALUE self)
{
    if ((argc != 3 && argc != 4) || (argc == 4 && argv[3] != Qtrue)) goto fallback;
    load_tag_maps();
    if (CLASS_OF(self) != tag_builder_class) goto fallback;
    VALUE name = SYMBOL_P(argv[0]) ? rb_sym2str(argv[0]) : argv[0];
    VALUE content = argv[1];
    /* Rails capture returns an already escaped SafeBuffer for block links.
     * Retain Rails capture and never treat a mutated buffer as trusted. */
    int captured = CLASS_OF(content) == safe_buffer && NIL_P(rb_ivar_get(content, html_unsafe))
        && rb_enc_get_index(content) == utf8 && rb_enc_str_coderange(content) != ENC_CODERANGE_BROKEN;
    if (!tag_string(name) || (!NIL_P(content) && !captured && !tag_string(content))) goto fallback;
    /* textarea and any app-specific pre-content strings stay with Rails. */
    if (!NIL_P(rb_hash_lookup(pre_content, argv[0]))) goto fallback;
    VALUE out = start_tag("<", 1);
    rb_str_append(out, name);
    if (!write_attrs(out, argv[2], 0)) goto fallback;
    rb_str_cat(out, ">", 1);
    if (captured) rb_str_append(out, content);
    else if (!NIL_P(content)) append_escaped(out, content);
    rb_str_cat(out, "</", 2);
    rb_str_append(out, name);
    rb_str_cat(out, ">", 1);
    return out;
fallback:
    return rb_call_super(argc, argv);
}

static VALUE fast_link(int argc, VALUE *argv, VALUE self)
{
    if ((argc != 2 && argc != 3) || rb_block_given_p() ||
        !tag_string(argv[0]) || !tag_string(argv[1])) goto fallback;
    load_tag_maps();
    VALUE attrs = argc == 3 ? argv[2] : Qnil;
    /* Link attributes must be unambiguous symbol keys. Leave Rails in charge
     * of stringification collisions, :method, :remote, or explicit :href. */
    if (!NIL_P(attrs) && !plain_hash(attrs)) goto fallback;
    if (!NIL_P(rb_hash_lookup(pre_content, link_name))) goto fallback;
    VALUE klass = CLASS_OF(self);
    if (RB_FL_TEST_RAW(klass, FL_SINGLETON)) goto fallback;
    VALUE eligible = rb_ivar_get(self, tag_eligible_for);
    if (eligible != klass) {
        if (eligible == Qfalse || RB_OBJ_FROZEN(self)) goto fallback;
        int ok = RTEST(rb_funcall(tag_module, tag_eligible, 1, self));
        rb_ivar_set(self, tag_eligible_for, ok ? klass : Qfalse);
        if (!ok) goto fallback;
    }
    if (CLASS_OF(rb_ivar_get(self, tag_builder)) != tag_builder_class) goto fallback;

    VALUE out = start_tag("<a", 2);
    if (!write_attrs(out, attrs, 1)) goto fallback;
    rb_str_cat(out, " href=\"", 7);
    append_escaped(out, argv[1]);
    rb_str_cat(out, "\">", 2);
    append_escaped(out, argv[0]);
    rb_str_cat(out, "</a>", 4);
    return out;
fallback:
    return rb_call_super(argc, argv);
}

static void init_fast_erb_tags(VALUE fast_erb)
{
    VALUE tags = rb_define_module_under(fast_erb, "NativeTags");
    VALUE links = rb_define_module_under(fast_erb, "NativeLinks");
    tag_eligible = rb_intern("standard_link?");
    tag_eligible_for = rb_intern("@_fast_erb_link_class");
    tag_builder = rb_intern("@tag_builder");
    data_key = ID2SYM(rb_intern("data"));
    href_key = ID2SYM(rb_intern("href"));
    method_key = ID2SYM(rb_intern("method"));
    tag_module = tag_names = data_names = tag_builder_class = pre_content = Qnil;
    rb_global_variable(&tag_module);
    rb_global_variable(&tag_names);
    rb_global_variable(&data_names);
    rb_global_variable(&tag_builder_class);
    rb_global_variable(&pre_content);
    link_name = rb_obj_freeze(rb_utf8_str_new_cstr("a"));
    rb_global_variable(&link_name);
    rb_define_method(tags, "content_tag_string", fast_content_tag, -1);
    rb_define_method(tags, "tag_options", fast_tag_options, -1);
    rb_define_method(links, "link_to", fast_link, -1);
}
