#include "ruby.h"
#include "ruby/encoding.h"

static ID raw_buffer, html_unsafe;
static VALUE safe_buffer;
static int utf8;

#if defined(__aarch64__) && defined(__ARM_NEON)
#include <arm_neon.h>

/* NEON table lookup returns zero for all byte values beyond the table.
 * All five HTML metacharacters are below 64, including in UTF-8 text. */
static inline long skip_safe_blocks(const unsigned char *src, long n)
{
    static const unsigned char special[64] = {
        ['&'] = 1, ['<'] = 1, ['>'] = 1, ['"'] = 1, ['\''] = 1
    };
    uint8x16x4_t lut = vld1q_u8_x4(special);
    long i = 0;
    while (i <= n - 32) {
        uint8x16_t a = vqtbl4q_u8(lut, vld1q_u8(src + i));
        uint8x16_t b = vqtbl4q_u8(lut, vld1q_u8(src + i + 16));
        if (vmaxvq_u8(vorrq_u8(a, b))) break;
        i += 32;
    }
    return i;
}
#endif

/* OutputBuffer#append= requires all five replacements, even in text nodes. */
struct entity {
    unsigned char length;
    char bytes[8];
};

static const struct entity entities[256] = {
    ['&']  = {5, "&amp;"},
    ['<']  = {4, "&lt;"},
    ['>']  = {4, "&gt;"},
    ['"']  = {6, "&quot;"},
    ['\''] = {5, "&#39;"}
};

/* CLASS_OF excludes per-object method overrides as well as subclasses. */
static inline int plain_string(VALUE value)
{
    return RB_TYPE_P(value, T_STRING) && CLASS_OF(value) == rb_cString;
}

/* The destination is ordinary UTF-8. No Ruby integer or string is allocated
 * for the decimal representation. A fixnum cannot equal LONG_MIN. */
static void append_integer(VALUE out, long number)
{
    char digits[sizeof(long) * 3 + 1];
    char *end = digits + sizeof(digits), *p = end;
    unsigned long n = (unsigned long)(number < 0 ? -number : number);
    do {
        *--p = (char)('0' + n % 10);
        n /= 10;
    } while (n);
    if (number < 0) *--p = '-';
    rb_str_cat(out, p, end - p);
}

static void append_escaped(VALUE out, VALUE input)
{
    long n = RSTRING_LEN(input);
    const unsigned char *src = (const unsigned char *)RSTRING_PTR(input);
    long i = 0;
#if defined(__aarch64__) && defined(__ARM_NEON)
    if (n >= 32) i = skip_safe_blocks(src, n);
#endif
    while (i < n && !entities[src[i]].length) ++i;
    if (i == n) {
        rb_str_append(out, input);
        return;
    }

    /* Process long fields in bounded chunks. The scratch buffer has room
     * for an eight-byte copy at every output position. No pointers into Ruby
     * objects are used across calls that can trigger a GC or compaction. */
    char scratch[1024 + 8];
    if (i < 1024) {
        memcpy(scratch, src, i);
    } else {
        rb_str_cat(out, (const char *)src, i);
    }
    long used = i < 1024 ? i : 0;
    while (i < n) {
        src = (const unsigned char *)RSTRING_PTR(input);
        while (used < 1024 && i < n) {
            unsigned char byte = src[i++];
            const struct entity *entity = &entities[byte];
            if (entity->length) {
                memcpy(scratch + used, entity->bytes, 8);
                used += entity->length;
            } else {
                scratch[used++] = (char)byte;
            }
        }
        rb_str_cat(out, scratch, used);
        used = 0;
    }
    RB_GC_GUARD(input);
}

static VALUE escaped_write(VALUE self, VALUE value)
{
    if (NIL_P(value)) return self;
    VALUE out = rb_ivar_get(self, raw_buffer);
    if (plain_string(out) && rb_enc_get_index(out) == utf8) {
        if (FIXNUM_P(value)) {
            append_integer(out, FIX2LONG(value));
            return self;
        }
        if (plain_string(value) && value != out && rb_enc_get_index(value) == utf8) {
            append_escaped(out, value);
            return self;
        }
        if (CLASS_OF(value) == safe_buffer && NIL_P(rb_ivar_get(value, html_unsafe))) {
            rb_str_append(out, value);
            return self;
        }
    }
    return rb_call_super(1, &value);
}

static VALUE raw_expression(VALUE self, VALUE value)
{
    if (NIL_P(value)) return self;
    VALUE out = rb_ivar_get(self, raw_buffer);
    if (plain_string(out)) {
        if (plain_string(value) || CLASS_OF(value) == safe_buffer) {
            rb_str_append(out, value);
            return self;
        }
        if (FIXNUM_P(value) && rb_enc_get_index(out) == utf8) {
            append_integer(out, FIX2LONG(value));
            return self;
        }
    }
    return rb_call_super(1, &value);
}

#include "tags.h"
#include "attributes.h"
#include "paths.h"
#include "numbers.h"

void Init_native(void)
{
    VALUE fast_erb = rb_define_module("FastErb");
    VALUE native = rb_define_module_under(fast_erb, "NativeBuffer");
    raw_buffer = rb_intern("@raw_buffer");
    html_unsafe = rb_intern("@html_unsafe");
    safe_buffer = rb_path2class("ActiveSupport::SafeBuffer");
    rb_global_variable(&safe_buffer);
    utf8 = rb_utf8_encindex();
    init_fast_erb_tags(fast_erb);
    init_fast_erb_attributes(fast_erb);
    init_fast_erb_paths(fast_erb);
    init_fast_erb_numbers(fast_erb);

    rb_define_method(native, "append=", escaped_write, 1);
    rb_define_method(native, "<<", escaped_write, 1);
    rb_define_method(native, "concat", escaped_write, 1);
    rb_define_method(native, "safe_expr_append=", raw_expression, 1);
}
