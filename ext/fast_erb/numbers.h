/* Accept only the bounded range and affixes verified by Numbers. A formatted
 * amount has at most six whole digits, a comma, a point and two decimal digits.
 * Keep the arithmetic and rounding decisions in Ruby. */
static VALUE render_cents(VALUE mod, VALUE cents, VALUE prefix, VALUE suffix)
{
    if (!FIXNUM_P(cents) || !plain_string(prefix) || !plain_string(suffix))
        rb_raise(rb_eArgError, "expected integer cents and string affixes");
    long amount = FIX2LONG(cents);
    if (amount < 0 || amount >= 100000000)
        rb_raise(rb_eRangeError, "amount out of range");

    char characters[10];
    char *end = characters + sizeof(characters), *p = end;
    *--p = '0' + amount % 10;
    *--p = '0' + (amount / 10) % 10;
    *--p = '.';
    amount /= 100;
    do {
        if (end - p == 6) *--p = ',';
        *--p = '0' + amount % 10;
        amount /= 10;
    } while (amount);

    VALUE out = rb_obj_alloc(safe_buffer);
    Check_Type(out, T_STRING);
    rb_enc_associate_index(out, utf8);
    rb_str_append(out, prefix);
    rb_str_cat(out, p, end - p);
    rb_str_append(out, suffix);
    return out;
}

static void init_fast_erb_numbers(VALUE fast_erb)
{
    VALUE numbers = rb_define_module_under(fast_erb, "Numbers");
    rb_define_private_method(rb_singleton_class(numbers), "render_cents", render_cents, 3);
}
