// md_test.c — test driver for markdown.s (test-only C code).
//
//   md_test                  run the built-in assertion suite
//   md_test file.md [dark]   print the generated HTML document
//   md_test -bench file.md   time md_to_html on a file
//
// Build (from gitapp/):
//   clang -arch arm64 -I. tests/md_test.c markdown.s buf.s -o <scratch>/md_test
// Link syntax.s too to exercise real code-fence highlighting.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>

typedef struct { uint8_t *ptr; uint64_t len, cap; } buf;
void md_to_html(const uint8_t *src, uint64_t len, buf *out, uint64_t dark);
const char *buf_terminate(buf *);
void buf_free(buf *);

// Weak stubs, replaced by the real ones when syntax.s is linked in.
__attribute__((weak)) const void *syn_lang_for_name(const uint8_t *n, uint64_t l) { (void)n; (void)l; return 0; }
__attribute__((weak)) void syn_line(const void *lang, const uint8_t *t, uint64_t s, uint64_t e, uint64_t *st, buf *sp) {
    (void)lang; (void)t; (void)s; (void)e; (void)st; (void)sp;
}

static char *render(const char *md, int dark) {
    buf b = {0};
    md_to_html((const uint8_t *)md, strlen(md), &b, dark);
    buf_terminate(&b);
    char *body = strstr((char *)b.ptr, "<body>\n");
    char *r = strdup(body ? body + 7 : (char *)b.ptr);
    char *end = strstr(r, "</body></html>");
    if (end) *end = 0;
    buf_free(&b);
    return r;
}

static int fails, total;

// Each case: markdown, then substrings that must appear ("+...") or must not ("-...").
static void check(const char *name, const char *md, const char **expect) {
    char *html = render(md, 0);
    int ok = 1;
    for (const char **e = expect; *e; e++) {
        int want = (*e)[0] == '+';
        int has = strstr(html, *e + 1) != NULL;
        if (want != has) {
            if (ok) printf("FAIL %s\n  input: %s\n  html:  %s\n", name, md, html);
            printf("  expected %s: %s\n", want ? "to contain" : "NOT to contain", *e + 1);
            ok = 0;
        }
    }
    total++;
    if (!ok) fails++;
    free(html);
}

#define T(name, md, ...) do { const char *ex[] = { __VA_ARGS__, NULL }; check(name, md, ex); } while (0)

static void suite(void) {
    T("h1", "# Title\n", "+<h1>Title</h1>");
    T("h3 closing", "### Three ###\n", "+<h3>Three</h3>");
    T("h6", "###### six\n", "+<h6>six</h6>");
    T("not heading", "#hashtag\n", "+<p>#hashtag</p>", "-<h1>");
    T("7 hashes", "####### x\n", "-<h7>", "+<p>");
    T("setext h1", "Title\n=====\n", "+<h1>Title</h1>");
    T("setext h2", "Sub\n---\n", "+<h2>Sub</h2>", "-class='hr'");
    T("paragraph join", "one\ntwo\n\nthree\n", "+<p>one\ntwo</p>", "+<p>three</p>");
    T("hard break spaces", "a  \nb\n", "+a<br>", "+b</p>");
    T("hard break backslash", "a\\\nb\n", "+a<br>");
    T("hr", "---\n", "+<td class='hr'>");
    T("hr stars", "* * *\n", "+<td class='hr'>", "-<li>");
    T("ul", "- a\n- b\n", "+<ul>\n<li><p>a</p>\n</li>\n<li><p>b</p>\n</li>\n</ul>");
    T("ol start", "3. x\n4. y\n", "+<ol start=\"3\">", "+<li><p>x</p>");
    T("nested 3 levels", "- a\n  - b\n    - c\n- d\n",
      "+<li><p>a</p>\n<ul>\n<li><p>b</p>\n<ul>\n<li><p>c</p>\n</li>\n</ul>\n</li>\n</ul>\n</li>\n<li><p>d");
    T("list continuation", "- item\n  continued\n", "+<li><p>item\ncontinued</p>");
    T("task list", "- [ ] todo\n- [x] done\n", "+<p>☐\ntodo</p>", "+<p>☑\ndone</p>");
    T("list type change", "- a\n1. b\n", "+</ul>\n<ol>");
    T("blockquote", "> quoted\n> more\n", "+<table class='bq'><tr><td class='bq'>\n<p>quoted\nmore</p>\n</td></tr></table>");
    T("blockquote lazy", "> a\nb\n", "+<p>a\nb</p>\n</td></tr></table>");
    T("blockquote nested", "> a\n>> b\n", "+<p>a</p>\n<table class='bq'><tr><td class='bq'>\n<p>b</p>\n</td></tr></table>\n</td></tr></table>");
    T("blockquote list", "> - x\n> - y\n", "+<td class='bq'>\n<ul>\n<li><p>x");
    T("fence", "```\ncode <x>\n```\n", "+<td class='cb'><pre><code>code &lt;x&gt;</code></pre></td></tr></table>");
    T("fence tilde info", "~~~ nosuchlang\nx = 1\n~~~\n", "+<pre><code>x = 1</code></pre>");
    T("fence longer close", "````\n```\n````\n", "+<pre><code>```</code></pre>");
    T("fence unclosed", "```\nabc\n", "+<pre><code>abc</code></pre>");
    T("fence in list", "1. step\n   ```\n   run\n   ```\n", "+<li><p>step</p>\n<pre><code>run</code></pre>");
    T("indented code", "    int x;\n    y;\n", "+<pre><code>int x;\ny;</code></pre>");
    T("indented code blank", "    a\n\n    b\n", "+<pre><code>a\n\nb</code></pre>");
    T("strong em", "**b** *i* ***bi***\n", "+<strong>b</strong>", "+<em>i</em>", "+<strong><em>bi</em></strong>");
    T("underscore", "__b__ _i_\n", "+<strong>b</strong>", "+<em>i</em>");
    T("snake_case", "use snake_case_name here\n", "+snake_case_name", "-<em>");
    T("lone star", "2 * 3 * 4\n", "-<em>", "+2 * 3 * 4");
    T("strike", "~~gone~~\n", "+<del>gone</del>");
    T("code span", "use `a < b` here\n", "+<code>a &lt; b</code>");
    T("code span double", "``a ` b``\n", "+<code>a ` b</code>");
    T("code span no emph", "`*not*`\n", "+<code>*not*</code>", "-<em>");
    T("link", "[site](https://x.com \"T\")\n", "+<a href=\"https://x.com\" title=\"T\">site</a>");
    T("link bold text", "[**b**](a.md)\n", "+<a href=\"a.md\"><strong>b</strong></a>");
    T("link javascript", "[x](javascript:alert(1))\n", "-javascript", "-href", "+x");
    T("autolink", "<https://a.b/c>\n", "+<a href=\"https://a.b/c\">https://a.b/c</a>");
    T("bare url", "see https://example.com/x.\n", "+<a href=\"https://example.com/x\">https://example.com/x</a>.");
    T("image", "![logo](https://x/y.png)\n", "+<span class='img'>🖼 logo</span>", "-<img");
    T("raw img", "<img src=\"https://x/y.png\" alt=\"Logo\">\n", "+🖼 Logo", "-<img");
    T("script escaped", "<script>alert(1)</script>\n", "+&lt;script&gt;", "-<script>");
    T("whitelisted", "a <kbd>Ctrl</kbd> b<br>\n", "+<kbd>Ctrl</kbd>", "+<br>");
    T("a href js dropped", "<a href=\"javascript:x\">t</a>\n", "+<a>t</a>");
    T("html block", "<div>\n\ntext\n\n</div>\n", "+<div>\n<p>text</p>\n</div>");
    T("comment", "a <!-- hidden --> b\n", "-hidden", "+a  b");
    T("comment multi", "<!--\nhidden\n-->\nshown\n", "-hidden", "+<p>shown</p>");
    T("entities", "&copy; &#169; &#xA9; & AT&T\n", "+&copy; &#169; &#xA9; &amp; AT&amp;T");
    T("escapes", "\\*not\\* \\# x\n", "+*not* # x", "-<em>");
    T("crlf", "# H\r\n\r\npara\r\n", "+<h1>H</h1>", "+<p>para</p>", "-\r");
    T("table", "| a | b | c |\n|:--|:-:|--:|\n| 1 | 2 | 3 |\n",
      "+<th style='text-align:left'>a</th>", "+<th style='text-align:center'>b</th>",
      "+<td style='text-align:right'>3</td>", "+</tbody></table>");
    T("table no outer pipes", "a | b\n--- | ---\nx | y\n", "+<th>a</th><th>b</th>", "+<td>x</td><td>y</td>");
    T("table escaped pipe", "| a |\n|---|\n| x \\| y |\n", "+<td>x | y</td>");
    T("table short row", "| a | b |\n|---|---|\n| 1 |\n", "+<td>1</td><td></td>");
    T("not table", "a | b\n--- | --- | ---\n", "-<table>");
    T("quote escaping", "say \"hi\"\n", "+say &quot;hi&quot;");
    T("unclosed bracket", "[not a link\n", "+[not a link");
    T("empty", "", "-<p>");
    T("html block indented", "<p align=\"center\">\n    <a href=\"https://a.b\">A</a>\n</p>\n\ntext\n",
      "+<p>\n<a href=\"https://a.b\">A</a>\n</p>", "-<pre>", "+<p>text</p>");
    T("picture dropped", "<picture><source srcset=\"x.png\"><img alt=\"Logo\" src=\"y.png\"></picture>\n",
      "-picture", "-source", "-&lt;", "+🖼 Logo");
    T("multiline code in list", "- x\n  ```\n  a\n  b\n  ```\n", "+<pre><code>a<br>b</code></pre>");
    T("deep nesting", "- a\n - b\n  - c\n   - d\n    - e\n     - f\n      - g\n       - h\n        - i\n         - j\n", "+<p>j</p>");
    T("deep emphasis", "*a **b *c **d *e **f *g **h *i **j** k* l** m* n** o* p** q* r** s*\n", "+<em>a");
}

// -fuzz N: random soups of Markdown tokens, each copied into an exact-size
// malloc block (run under libgmalloc to catch any read past `len`).
static void fuzz(int n) {
    static const char *tok[] = { "*", "**", "_", "__", "~~", "`", "``", "[", "]", "(", ")", "![", "<", ">",
        "&", "&#x", ";", "\\", "\n", "\n\n", "  \n", "# ", "> ", "- ", "1. ", "    ", "\t", "```", "~~~",
        "|", "|---|", ":-:", "---", "===", "<!--", "-->", "<a href=\"", "javascript:", "http://", "https://x",
        "<img alt='", "<kbd>", "</kbd>", "<script>", "[ ] ", "[x] ", "a", "word", "snake_case", " ", "\"", "'",
        "\r\n", "\xe2\x9c\x93", "\xff", "\x01", "\x00" };
    int nt = sizeof tok / sizeof *tok;
    srand(12345);
    for (int i = 0; i < n; i++) {
        char tmp[4096]; size_t len = 0;
        int k = rand() % 120;
        for (int j = 0; j < k; j++) {
            const char *t = tok[rand() % nt]; size_t l = strlen(t);
            if (t[0] == 0) l = 1;                       // the "\x00" token
            if (len + l >= sizeof tmp) break;
            memcpy(tmp + len, t, l); len += l;
        }
        uint8_t *src = malloc(len ? len : 1);
        memcpy(src, tmp, len);
        buf b = {0};
        md_to_html(src, len, &b, i & 1);
        buf_free(&b); free(src);
    }
    printf("fuzz: %d documents ok\n", n);
}

int main(int argc, char **argv) {
    if (argc >= 3 && strcmp(argv[1], "-fuzz") == 0) { fuzz(atoi(argv[2])); return 0; }
    if (argc >= 3 && strcmp(argv[1], "-bench") == 0) {
        FILE *f = fopen(argv[2], "rb"); if (!f) { perror(argv[2]); return 1; }
        fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
        char *s = malloc(n); fread(s, 1, n, f); fclose(f);
        clock_t t = clock(); buf b = {0};
        md_to_html((const uint8_t *)s, n, &b, 0);
        printf("%ld bytes in, %llu bytes out, %.1f ms\n", n, b.len, (clock() - t) * 1000.0 / CLOCKS_PER_SEC);
        return 0;
    }
    if (argc >= 2) {
        FILE *f = fopen(argv[1], "rb"); if (!f) { perror(argv[1]); return 1; }
        fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
        char *s = malloc(n + 1); fread(s, 1, n, f); fclose(f);
        buf b = {0};
        md_to_html((const uint8_t *)s, n, &b, argc >= 3);
        fwrite(b.ptr, 1, b.len, stdout);
        return 0;
    }
    suite();
    printf("%d/%d markdown tests passed\n", total - fails, total);
    return fails != 0;
}
