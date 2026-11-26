// Unit tests for ghlog.s (GitHub Actions log -> text / spans / lines / steps).
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <stdlib.h>
typedef struct { uint8_t *ptr; uint64_t len, cap; } buf;
typedef struct { uint32_t start, end, cls, pad; } span;
typedef struct { uint64_t off; const uint8_t *name; uint32_t name_len, job_len; const uint8_t *job; } step;
uint64_t log_build(const void *, uint64_t, buf *, buf *, buf *, buf *);
const char *buf_terminate(buf *); void buf_free(buf *);
int fails = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL line %d: %s\n", __LINE__, #c); fails++; } } while (0)

// COL_* / SYN_* values from theme.inc / macros.inc
enum { SYN_KEY = 8, SYN_HEADING = 9, COL_GUTTER = 11, COL_HUNK = 16, COL_ST_C = 20, COL_DIM = 21,
       COL_ERR = 22, COL_OK = 23, COL_RUNNING = 24 };

static int has_span(buf *s, const char *text, const char *word, uint32_t cls) {
  const char *p = strstr(text, word);
  if (!p) return 0;
  uint32_t a = (uint32_t)(p - text), b = a + (uint32_t)strlen(word);
  for (span *x = (span *)s->ptr; x < (span *)(s->ptr + s->len); x++)
    if (x->start == a && x->end == b && x->cls == cls) return 1;
  return 0;
}

int main(void) {
  const char *log =
    "build\tSet up job\t\xEF\xBB\xBF" "2026-11-24T23:23:31.5909207Z Current runner version: '2.3'\n"
    "build\tSet up job\t2026-11-24T23:23:31.6002306Z ##[group]Runner Image\n"
    "build\tSet up job\t2026-11-24T23:23:31.6003774Z Hosted\n"
    "build\tSet up job\t2026-11-24T23:23:31.6032307Z ##[endgroup]\n"
    "build\tRun npm test\t2026-11-24T23:29:20.2362225Z \x1b[31mFAIL\x1b[39m ok\n"
    "build\tRun npm test\t2026-11-24T23:29:20.2401877Z ##[error]Boom\r\n"
    "build\tRun npm test\t2026-11-24T23:29:20.2401878Z\n"
    "build\tRun npm test\t2026-11-24T23:29:20.2401879Z ##[warning]Careful\n"
    "build\tRun npm test\t2026-11-24T23:29:20.2401880Z ##[command]/usr/bin/git log\n"
    "deploy\tRun npm test\t2026-11-24T23:29:21.0000000Z x \x1b[1;38;5;196mred?\x1b[0m \x1b[2mdim\x1b[22m \x1b[41m\x1b[1m BAD \x1b[22m\x1b[49m\n"
    "deploy\tRun npm test\t2026-11-24T23:29:21.0000001Z \x1b[36;1mcyan\x1b[0m\x1b[K and \x1b[90mgrey\x1b[m\n"
    "deploy\tRun npm test\t2026-11-24T23:29:21.0000002Z bad utf8 \xff end";   // no final newline
  buf text = {0}, spans = {0}, lines = {0}, steps = {0};
  uint64_t n = log_build(log, strlen(log), &text, &spans, &lines, &steps);
  const char *t = buf_terminate(&text);
  const char *want =
    "build\n"
    "\xe2\x96\xb8 Set up job\n"
    "Current runner version: '2.3'\n"
    "Runner Image\n"
    "Hosted\n"
    "\n"
    "\xe2\x96\xb8 Run npm test\n"
    "FAIL ok\n"
    "Error: Boom\n"
    "\n"
    "Warning: Careful\n"
    "/usr/bin/git log\n"
    "\n"
    "deploy\n"
    "\xe2\x96\xb8 Run npm test\n"
    "x red? dim  BAD \n"
    "cyan and grey\n"
    "bad utf8 \xef\xbf\xbd end\n";
  CHECK(strcmp(t, want) == 0);
  if (strcmp(t, want) != 0) printf("got:\n%s\n---\n", t);
  CHECK(n == 18);
  CHECK(lines.len == n * 16);

  // colors
  CHECK(has_span(&spans, t, "build", SYN_HEADING));
  CHECK(has_span(&spans, t, "deploy", SYN_HEADING));
  CHECK(has_span(&spans, t, "\xe2\x96\xb8 Set up job", COL_HUNK));
  CHECK(has_span(&spans, t, "FAIL", COL_ERR));
  CHECK(has_span(&spans, t, "Error: Boom", COL_ERR));
  CHECK(has_span(&spans, t, "Warning: Careful", COL_RUNNING));
  CHECK(has_span(&spans, t, "/usr/bin/git log", COL_HUNK));
  CHECK(has_span(&spans, t, "dim", COL_GUTTER));
  CHECK(has_span(&spans, t, " BAD ", COL_ERR));
  CHECK(has_span(&spans, t, "cyan", SYN_KEY));
  CHECK(has_span(&spans, t, "grey", COL_GUTTER));
  CHECK(!has_span(&spans, t, "red?", COL_ERR));     // 38;5;196 is skipped, not read as 5 / 196
  for (span *x = (span *)spans.ptr; x < (span *)(spans.ptr + spans.len); x++)
    CHECK(x->start < x->end && x->end <= text.len);

  // the error line is the only red block
  int reds = 0;
  for (span *x = (span *)lines.ptr; x < (span *)(lines.ptr + lines.len); x++)
    if (x->cls == 2) { reds++; CHECK(strncmp(t + x->start, "Error: Boom\n", x->end - x->start) == 0); }
  CHECK(reds == 1);

  // steps: where each step header starts, and which job it belongs to
  CHECK(steps.len == 3 * sizeof(step));
  step *s = (step *)steps.ptr;
  CHECK(s[0].name_len == 10 && memcmp(s[0].name, "Set up job", 10) == 0 && s[0].job_len == 5 && memcmp(s[0].job, "build", 5) == 0);
  CHECK(strncmp(t + s[0].off, "\xe2\x96\xb8 Set up job", 13) == 0);
  CHECK(strncmp(t + s[1].off, "\xe2\x96\xb8 Run npm test", 15) == 0 && s[1].job_len == 5);
  CHECK(strncmp(t + s[2].off, "\xe2\x96\xb8 Run npm test", 15) == 0 && s[2].job_len == 6 && memcmp(s[2].job, "deploy", 6) == 0);

  // plain lines without job/step fields (e.g. a raw log) pass through
  buf t2 = {0}, s2 = {0}, l2 = {0}, st2 = {0};
  const char *raw = "2026-11-24T23:23:31.5909207Z hello\nplain line\n";
  CHECK(log_build(raw, strlen(raw), &t2, &s2, &l2, &st2) == 2);
  CHECK(strcmp(buf_terminate(&t2), "hello\nplain line\n") == 0);
  CHECK(st2.len == 0);

  // gh's sanitized escapes: "^[[" is a CSI, a lone "^[" or "^" stays text
  buf t5 = {0}, s5 = {0}, l5 = {0}, st5 = {0};
  const char *caret = "j\ts\t2026-11-24T23:29:20.2362225Z     ^[[90m 37|^[[39m x ^[[31m^^[[39m a^[b ^[\n";
  log_build(caret, strlen(caret), &t5, &s5, &l5, &st5);
  const char *t5s = buf_terminate(&t5);
  CHECK(strcmp(t5s, "j\n\xe2\x96\xb8 s\n     37| x ^ a^[b ^[\n") == 0);
  if (strcmp(t5s, "j\n\xe2\x96\xb8 s\n     37| x ^ a^[b ^[\n") != 0) printf("got: [%s]\n", t5s);
  CHECK(has_span(&s5, t5s, " 37|", COL_GUTTER));
  CHECK(has_span(&s5, t5s, "^", COL_ERR));

  // empty input
  buf t3 = {0}, s3 = {0}, l3 = {0}, st3 = {0};
  CHECK(log_build("", 0, &t3, &s3, &l3, &st3) == 0 && t3.len == 0);

  // truncated escape at the end of a line must not run past it
  buf t4 = {0}, s4 = {0}, l4 = {0}, st4 = {0};
  const char *esc = "j\ts\tabc\x1b[3\nnext\x1b\n";
  log_build(esc, strlen(esc), &t4, &s4, &l4, &st4);
  CHECK(strcmp(buf_terminate(&t4), "j\n\xe2\x96\xb8 s\nabc\nnext\n") == 0);

  buf_free(&text); buf_free(&spans); buf_free(&lines); buf_free(&steps);
  printf(fails ? "%d FAILED\n" : "all log tests passed\n", fails);
  return fails != 0;
}
