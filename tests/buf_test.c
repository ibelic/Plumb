#include <stdio.h>
#include <string.h>
#include <stdint.h>
typedef struct { uint8_t *ptr; uint64_t len, cap; } buf;
void buf_putc(buf*, int); void buf_put(buf*, const void*, uint64_t); void buf_puts(buf*, const char*);
void buf_put_html(buf*, const void*, uint64_t); void buf_put_dec(buf*, uint64_t);
void buf_put_dec_pad(buf*, uint64_t, uint64_t); void buf_put_spaces(buf*, uint64_t);
void buf_put_span(buf*, uint32_t, uint32_t, uint32_t); const char *buf_terminate(buf*);
int buf_eq(const buf*, const buf*); void buf_free(buf*); uint64_t utf8_len(const void*, uint64_t);
void buf_put_clean(buf*, const void*, uint64_t); uint64_t u16_map(const void*, uint64_t, uint32_t*);
int fails = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL line %d: %s\n", __LINE__, #c); fails++; } } while (0)
int main(void) {
  buf b = {0};
  for (int i = 0; i < 1000; i++) buf_putc(&b, 'a' + i % 26);
  CHECK(b.len == 1000 && b.ptr[999] == 'a' + 999 % 26);
  buf_free(&b); CHECK(b.ptr == 0 && b.len == 0);
  buf_puts(&b, "x="); buf_put_dec(&b, 0); buf_puts(&b, ","); buf_put_dec(&b, 1234567890123ULL);
  buf_puts(&b, "|"); buf_put_dec_pad(&b, 42, 5); buf_puts(&b, "|"); buf_put_dec_pad(&b, 123456, 3); buf_puts(&b, "|");
  buf_put_spaces(&b, 3); buf_puts(&b, "|"); buf_put_html(&b, "<a href=\"x\">&</a>", 17);
  CHECK(strcmp(buf_terminate(&b), "x=0,1234567890123|   42|123456|   |&lt;a href=&quot;x&quot;&gt;&amp;&lt;/a&gt;") == 0);
  printf("%s\n", b.ptr);
  buf c = {0}; buf_put(&c, b.ptr, b.len); CHECK(buf_eq(&b, &c)); buf_putc(&c, '!'); CHECK(!buf_eq(&b, &c));
  buf s = {0}; buf_put_span(&s, 3, 9, 5); CHECK(s.len == 16 && ((uint32_t*)s.ptr)[0] == 3 && ((uint32_t*)s.ptr)[1] == 9 && ((uint32_t*)s.ptr)[2] == 5);
  CHECK(utf8_len("a", 1) == 1); CHECK(utf8_len("\xc3\xa9", 2) == 2); CHECK(utf8_len("\xe2\x9c\x93", 3) == 3);
  CHECK(utf8_len("\xf0\x9f\x98\x80", 4) == 4); CHECK(utf8_len("\xc0\x80", 2) == 0); CHECK(utf8_len("\xed\xa0\x80", 3) == 0);
  CHECK(utf8_len("\xe2\x9c", 2) == 0); CHECK(utf8_len("\xff", 1) == 0);
  buf u = {0}; buf_put_clean(&u, "a\r\n\xff\xc3\xa9\xf0\x9f\x98\x80z", 11);
  CHECK(u.len == 12 && memcmp(u.ptr, "a\n\xef\xbf\xbd\xc3\xa9\xf0\x9f\x98\x80z", 12) == 0);
  uint32_t map[32]; uint64_t t = u16_map(u.ptr, u.len, map);
  // a \n FFFD(1) é(1) 😀(2) z  => 7 UTF-16 units
  CHECK(t == 7); CHECK(map[0] == 0 && map[1] == 1 && map[2] == 2 && map[5] == 3 && map[7] == 4 && map[11] == 6 && map[12] == 7);
  printf(fails ? "%d FAILED\n" : "all buf tests passed\n", fails);
  return fails != 0;
}
