/* Rails 8.1 LazyAttributeSet: hold no model/record references across reads.
 * Preserve the model accessor, Active Record's type deserializer and its own
 * cache. Missing fields, writes, materialized attributes and custom rows use
 * the normal Ruby implementation (including the caller's missing-field block).
 */
static ID attr_values, attr_casted, attr_attributes, attr_types, attr_additional;
static ID attr_indexes, attr_row, attr_deserialize;
static VALUE indexed_row_class = Qnil, string_type_class = Qnil;

static VALUE read_column(VALUE self, VALUE name)
{
    if (!plain_string(name)) goto fallback;
    VALUE attrs = rb_ivar_get(self, attr_attributes);
    if (!plain_hash(attrs) || (!RHASH_EMPTY_P(attrs) && RTEST(rb_hash_lookup(attrs, name)))) goto fallback;
    VALUE cache = rb_ivar_get(self, attr_casted);
    if (!plain_hash(cache)) goto fallback;
    VALUE cached = rb_hash_lookup2(cache, name, Qundef);
    if (cached != Qundef) return cached;
    VALUE values = rb_ivar_get(self, attr_values);
    if (CLASS_OF(values) != indexed_row_class) goto fallback;
    VALUE indexes = rb_ivar_get(values, attr_indexes);
    VALUE row = rb_ivar_get(values, attr_row);
    if (!plain_hash(indexes) || CLASS_OF(row) != rb_cArray) goto fallback;
    VALUE idx = rb_hash_lookup(indexes, name);
    if (!FIXNUM_P(idx)) goto fallback;

    VALUE types = rb_ivar_get(self, attr_types);
    VALUE additional = rb_ivar_get(self, attr_additional);
    if (!plain_hash(types) || !plain_hash(additional)) goto fallback;
    VALUE type = rb_hash_lookup(types, name);
    if (NIL_P(type)) goto fallback;
    if (!RHASH_EMPTY_P(additional)) type = rb_hash_lookup2(additional, name, type);
    VALUE raw = rb_ary_entry(row, FIX2LONG(idx));
    /* Stock ActiveModel::Type::String casts a String with String.new(raw).
     * The result must be a mutable copy, even for a frozen DB value. */
    VALUE value = (!NIL_P(string_type_class) && CLASS_OF(type) == string_type_class && plain_string(raw))
        ? rb_str_new_shared(raw)
        : rb_funcallv_public(type, attr_deserialize, 1, &raw);
    return rb_hash_aset(cache, name, value);
fallback:
    return rb_call_super(1, &name);
}

static VALUE register_indexed_row(VALUE mod, VALUE klass, VALUE string_type)
{
    indexed_row_class = klass;
    string_type_class = string_type;
    return Qnil;
}

static void init_fast_erb_attributes(VALUE mod)
{
    VALUE attributes = rb_define_module_under(mod, "NativeAttributes");
    rb_global_variable(&indexed_row_class);
    rb_global_variable(&string_type_class);
    attr_values = rb_intern("@values");
    attr_casted = rb_intern("@casted_values");
    attr_attributes = rb_intern("@attributes");
    attr_types = rb_intern("@types");
    attr_additional = rb_intern("@additional_types");
    attr_indexes = rb_intern("@column_indexes");
    attr_row = rb_intern("@row");
    attr_deserialize = rb_intern("deserialize");
    rb_define_singleton_method(attributes, "register_indexed_row", register_indexed_row, 2);
    rb_define_method(attributes, "fetch_value", read_column, 1);
}
