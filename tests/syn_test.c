// syn_test.c — tests for syntax.s (test harness only; the app itself is pure asm).
//
//   syn_test               run the assertion tests
//   syn_test FILE          print FILE with ANSI colors per span class
//   syn_test -check FILE   tokenize FILE, validate every span, print timing
//
// Build: clang -arch arm64 -I.. tests/syn_test.c syntax.s buf.s -o syn_test
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
#include <sys/mman.h>
#include <unistd.h>

typedef struct { uint8_t *ptr; uint64_t len, cap; } buf;
typedef struct { uint32_t s, e, c, pad; } span;
const void *syn_lang_for_path(const void *, uint64_t);
const void *syn_lang_for_name(const void *, uint64_t);
void syn_line(const void *, const void *, uint64_t, uint64_t, uint64_t *, buf *);
void buf_free(buf *);
uint64_t utf8_len(const void *, uint64_t);

static const char CL[] = "?KTSNCPFYHL";        // class letters, index = cls

// 1 if byte offset b falls strictly inside a well-formed UTF-8 sequence.
// (A stray continuation byte in invalid input belongs to no character.)
static int splits_char(const char *s, size_t n, size_t b) {
    if (b == 0 || b >= n || ((uint8_t)s[b] & 0xC0) != 0x80) return 0;
    for (size_t k = 1; k <= 3 && k <= b; k++) {
        if (((uint8_t)s[b - k] & 0xC0) == 0x80) continue;
        return utf8_len(s + b - k, n - (b - k)) > k;
    }
    return 0;
}
static int fails = 0;

static const void *P(const char *s) { return syn_lang_for_path(s, strlen(s)); }
static const void *N(const char *s) { return syn_lang_for_name(s, strlen(s)); }

static buf tokenize(const void *lang, const char *src, size_t n, uint64_t *state_out) {
    buf b = {0};
    uint64_t st = 0;
    size_t ls = 0;
    while (ls <= n) {
        size_t le = ls;
        while (le < n && src[le] != '\n') le++;
        if (le == n && ls == n && n > 0) break;  // no empty line after a final '\n'
        syn_line(lang, src, ls, le, &st, &b);
        ls = le + 1;
    }
    if (state_out) *state_out = st;
    return b;
}

// sorted, non-overlapping, non-empty, valid class, no '\n' inside, UTF-8 boundaries
static int validate(const char *src, size_t n, buf *b, const char *name) {
    span *sp = (span *)b->ptr;
    size_t cnt = b->len / sizeof(span);
    uint32_t prev = 0;
    for (size_t k = 0; k < cnt; k++) {
        span s = sp[k];
        const char *why = NULL;
        if (s.e <= s.s) why = "empty";
        else if (s.e > n) why = "out of range";
        else if (s.s < prev) why = "unsorted/overlap";
        else if (s.c < 1 || s.c > 10) why = "bad class";
        else if (memchr(src + s.s, '\n', s.e - s.s)) why = "crosses newline";
        else if (splits_char(src, n, s.s)) why = "starts inside a UTF-8 character";
        else if (splits_char(src, n, s.e)) why = "ends inside a UTF-8 character";
        if (why) {
            printf("FAIL %s: span %zu [%u,%u) cls %u: %s\n", name, k, s.s, s.e, s.c, why);
            fails++;
            return 0;
        }
        prev = s.e;
    }
    return 1;
}

typedef struct { char c; const char *t; } E;

static void print_spans(const char *src, buf *b) {
    span *sp = (span *)b->ptr;
    for (size_t k = 0; k < b->len / sizeof(span); k++)
        printf("    {'%c', \"%.*s\"} @%u\n", CL[sp[k].c], (int)(sp[k].e - sp[k].s), src + sp[k].s, sp[k].s);
}

// Expected spans are given as (class, text); each text is located with strstr
// after the previous span's end, which pins exact (start, end, cls) triples.
static void check(const char *name, const void *lang, const char *src, const E *exp, int want_mode) {
    size_t n = strlen(src);
    if (!lang) { printf("FAIL %s: no language\n", name); fails++; return; }
    uint64_t st;
    buf b = tokenize(lang, src, n, &st);
    if (!validate(src, n, &b, name)) { print_spans(src, &b); buf_free(&b); return; }
    span *sp = (span *)b.ptr;
    size_t cnt = b.len / sizeof(span), k = 0, pos = 0;
    int ok = 1;
    for (; exp[k].c; k++) {
        const char *p = strstr(src + pos, exp[k].t);
        if (!p) { printf("FAIL %s: bad expectation '%s'\n", name, exp[k].t); fails++; buf_free(&b); return; }
        uint32_t s = (uint32_t)(p - src), e = s + (uint32_t)strlen(exp[k].t);
        pos = e;
        if (k >= cnt || sp[k].s != s || sp[k].e != e || CL[sp[k].c] != exp[k].c) { ok = 0; break; }
    }
    if (ok && k != cnt) ok = 0;
    if (ok && want_mode >= 0 && (int)(st & 0xff) != want_mode) {
        printf("FAIL %s: final state mode %llu, want %d\n", name, st & 0xff, want_mode);
        fails++;
    }
    if (!ok) {
        printf("FAIL %s: spans differ (first mismatch at expectation %zu). Actual:\n", name, k);
        print_spans(src, &b);
        fails++;
    }
    buf_free(&b);
}

static void tests(void) {
    check("c", P("main.c"),
        "#include <stdio.h>\n"
        "/* multi\n"
        "   line */ int main(void) {\n"
        "  printf(\"hi\\n\", 'c', 0x1F, 3.14f); // done\n"
        "  MyType x = NULL;\n"
        "}\n",
        (E[]){{'P',"#include"},{'S',"<stdio.h>"},{'C',"/* multi"},{'C',"   line */"},
              {'K',"int"},{'F',"main"},{'K',"void"},{'F',"printf"},{'S',"\"hi\\n\""},
              {'S',"'c'"},{'N',"0x1F"},{'N',"3.14f"},{'C',"// done"},{'T',"MyType"},
              {'K',"NULL"},{0,0}}, 0);

    check("js-template-open", P("a.ts"), "const s = `a ${x}\n",
        (E[]){{'K',"const"},{'S',"`a ${x}"},{0,0}}, 4);
    check("js-template", P("a.ts"),
        "const s = `a ${x}\n"
        "b` + 'q'; let n = 42;\n",
        (E[]){{'K',"const"},{'S',"`a ${x}"},{'S',"b`"},{'S',"'q'"},{'K',"let"},{'N',"42"},{0,0}}, 0);

    check("python-triple", P("x.py"),
        "def f(a):\n"
        "    \"\"\"doc\n"
        "    more\"\"\"\n"
        "    return None  # c\n",
        (E[]){{'K',"def"},{'F',"f"},{'S',"\"\"\"doc"},{'S',"    more\"\"\""},{'K',"return"},
              {'K',"None"},{'C',"# c"},{0,0}}, 0);
    check("python-triple-open", P("x.py"), "x = '''abc\n", (E[]){{'S',"'''abc"},{0,0}}, 3);

    check("json", P("package.json"),
        "{\"name\": \"x\", \"n\": 1.5e3, \"ok\": true, \"z\": null}\n",
        (E[]){{'Y',"\"name\""},{'S',"\"x\""},{'Y',"\"n\""},{'N',"1.5e3"},{'Y',"\"ok\""},
              {'K',"true"},{'Y',"\"z\""},{'K',"null"},{0,0}}, 0);

    check("yaml", P("ci.yml"),
        "---\n"
        "key: value # note\n"
        "- item: 'it''s'\n"
        "  other: &anc 12\n"
        "ref: *anc\n"
        "url: http://x#y\n",
        (E[]){{'P',"---"},{'Y',"key"},{'C',"# note"},{'Y',"item"},{'S',"'it''s'"},
              {'Y',"other"},{'P',"&anc"},{'N',"12"},{'Y',"ref"},{'P',"*anc"},{'Y',"url"},{0,0}}, 0);

    check("html", P("index.html"),
        "<!DOCTYPE html>\n"
        "<div class=\"a\" id='b'>Hi &amp; bye<!-- c\n"
        "d --></div>\n"
        "<input\n"
        "  disabled>\n",
        (E[]){{'P',"<!DOCTYPE html>"},{'K',"div"},{'Y',"class"},{'S',"\"a\""},{'Y',"id"},
              {'S',"'b'"},{'P',"&amp;"},{'C',"<!-- c"},{'C',"d -->"},{'K',"div"},
              {'K',"input"},{'Y',"disabled"},{0,0}}, 0);

    check("sql", P("q.sql"),
        "SELECT name, COUNT(*) FROM users WHERE id = 'it''s' -- c\n",
        (E[]){{'K',"SELECT"},{'F',"COUNT"},{'K',"FROM"},{'K',"WHERE"},{'S',"'it''s'"},
              {'C',"-- c"},{0,0}}, 0);

    check("asm", P("gitapp/buf.s"),
        "_main:  stp     x29, x30, [sp, #-16]!   // save\n"
        "        .p2align 2\n"
        "        ADDR    x0, l_str@PAGE\n"
        "        mov     w1, #'a'   ; c\n"
        "1:      b.ne    1b\n"
        "l_cs\\@: .asciz \"\\text\"\n",
        (E[]){{'F',"_main"},{'K',"stp"},{'T',"x29"},{'T',"x30"},{'T',"sp"},{'N',"#-16"},
              {'C',"// save"},{'P',".p2align"},{'N',"2"},{'K',"ADDR"},{'T',"x0"},{'P',"@PAGE"},
              {'K',"mov"},{'T',"w1"},{'S',"'a'"},{'C',"; c"},{'F',"1"},{'K',"b.ne"},{'N',"1b"},
              {'F',"l_cs\\@"},{'P',".asciz"},{'S',"\"\\text\""},{0,0}}, 0);

    check("markdown", P("README.md"),
        "# Title\n"
        "Some `code` and [link](http://x.y) <https://a.b> ![img](p.png)\n"
        "- item\n"
        "> quote\n"
        "12. step\n"
        "```js\n"
        "let x = 1;\n"
        "```\n"
        "after <!-- hidden\n"
        "still --> end\n"
        "***\n",
        (E[]){{'H',"# Title"},{'S',"`code`"},{'L',"[link](http://x.y)"},{'L',"<https://a.b>"},
              {'L',"![img](p.png)"},{'P',"-"},{'P',">"},{'P',"12."},{'S',"```js"},
              {'S',"let x = 1;"},{'S',"```"},{'C',"<!-- hidden"},{'C',"still -->"},
              {'P',"***"},{0,0}}, 0);
    check("markdown-fence-open", P("doc.md"), "````\n```\nstill code\n",
        (E[]){{'S',"````"},{'S',"```"},{'S',"still code"},{0,0}}, 5);

    check("shell", P("run.sh"),
        "#!/bin/bash\n"
        "if [ \"$HOME\" != '' ]; then echo ${PATH} $1 # c\n"
        "  a#b\n"
        "fi\n",
        (E[]){{'C',"#!/bin/bash"},{'K',"if"},{'S',"\"$HOME\""},{'S',"''"},{'K',"then"},
              {'K',"echo"},{'P',"${PATH}"},{'P',"$1"},{'C',"# c"},{'K',"fi"},{0,0}}, 0);

    check("css", P("site.css"),
        "@media screen {\n"
        "  .a:hover { color: #fff; margin: -2px 1.5em; }\n"
        "}\n",
        (E[]){{'P',"@media"},{'Y',"color"},{'N',"#fff"},{'Y',"margin"},{'N',"2px"},
              {'N',"1.5em"},{0,0}}, 0);

    check("go-raw", P("main.go"),
        "s := `raw \\n\n"
        "line` // c\n"
        "var T = \"x\"\n",
        (E[]){{'S',"`raw \\n"},{'S',"line`"},{'C',"// c"},{'K',"var"},{'T',"T"},{'S',"\"x\""},{0,0}}, 0);

    check("rust", P("lib.rs"),
        "#[derive(Debug)]\n"
        "fn f<'a>(x: &'a str) -> char { 'z' }\n",
        (E[]){{'P',"#[derive(Debug)]"},{'K',"fn"},{'K',"str"},{'K',"char"},{'S',"'z'"},{0,0}}, 0);

    check("make", P("Makefile"),
        "CC := clang\n"
        "all: plumb\n"
        "\t$(CC) -o $@ main.s # build\n",
        (E[]){{'F',"all"},{'P',"$(CC)"},{'P',"$@"},{'C',"# build"},{0,0}}, 0);

    check("docker", P("Dockerfile"),
        "FROM alpine:3.19 AS build\n"
        "RUN echo \"hi\" $HOME\n",
        (E[]){{'K',"FROM"},{'N',"3.19"},{'K',"RUN"},{'S',"\"hi\""},{'P',"$HOME"},{0,0}}, 0);

    check("ini", P("setup.cfg"),
        "[server]\n"
        "port = 8080 ; c\n"
        "name = \"x\"\n",
        (E[]){{'H',"[server]"},{'Y',"port"},{'N',"8080"},{'C',"; c"},{'Y',"name"},{'S',"\"x\""},{0,0}}, 0);

    check("utf8", P("u.js"),
        "let café = \"é😀\"; caféX(1)\n",
        (E[]){{'K',"let"},{'S',"\"é😀\""},{'F',"caféX"},{'N',"1"},{0,0}}, 0);

    // language detection
    struct { const void *got, *want; const char *what; } L[] = {
        {P("src/app.JS"), P("x.js"), "ext case-insensitive"},
        {P("a/b/Makefile"), N("make"), "Makefile"},
        {P("Dockerfile.prod"), N("dockerfile"), "Dockerfile.*"},
        {P("CMakeLists.txt"), N("cmake"), "CMakeLists.txt"},
        {P("x.S"), N("asm"), ".S"},
        {N("C++"), N("cpp"), "C++"},
        {N("objective-c"), N("c"), "objective-c"},
        {N("c#"), P("p.cs"), "c#"},
        {N("YML"), P("a.yaml"), "YML"},
        {P("notes.txt"), NULL, ".txt"},
        {P("README"), NULL, "no ext"},
        {P("dir.d/file"), NULL, "dot in dir"},
        {P(".hidden"), NULL, ".hidden"},
        {N("klingon"), NULL, "unknown fence"},
        {N(""), NULL, "empty fence"},
    };
    for (size_t k = 0; k < sizeof L / sizeof L[0]; k++)
        if (L[k].got != L[k].want) { printf("FAIL lang: %s\n", L[k].what); fails++; }
    if (!P(".gitignore") || !P("x.md") || !N("python")) { printf("FAIL lang: basics\n"); fails++; }

    // fuzz: random *valid* UTF-8 made of code-ish fragments, every language
    static const char *frag[] = {"é", "😀", "中", "ß", "\n", "\n", " ", "  ", "\t", "\"", "'", "`",
        "#", "<", ">", "/", "*", "-", "--", "//", "/*", "*/", "<!--", "-->", "```", "~~~", "[",
        "]", "(", ")", "{", "}", ":", "=", "$", "@", "&", ";", "\\", ".", ",", "!", "%", "x1",
        "if", "Foo", "fn", "0x1F", "3.5e2", "12px", "#fff", "a_b", "SELECT", "x0", "w9", "'''",
        "\"\"\"", "${", "$(", "&amp;", "#[", "'a", "é(", "1.", "..", "\xc3\xa9x", "x\xf0\x9f\x98\x80"};
    static const char *langs[] = {"c", "js", "java", "kotlin", "cs", "swift", "go", "rust",
        "python", "ruby", "php", "sh", "make", "dockerfile", "yaml", "toml", "ini", "json",
        "css", "scss", "html", "sql", "asm", "md", "gitignore"};
    size_t cap = 400000, n = 0;
    char *fz = malloc(cap + 16);
    srand(12345);
    while (n < cap) {
        const char *f = frag[rand() % (sizeof frag / sizeof frag[0])];
        size_t l = strlen(f);
        memcpy(fz + n, f, l); n += l;
    }
    fz[n] = 0;
    for (size_t k = 0; k < sizeof langs / sizeof langs[0]; k++) {
        const void *lg = N(langs[k]);
        if (!lg) { printf("FAIL fuzz: no lang %s\n", langs[k]); fails++; continue; }
        buf fb = tokenize(lg, fz, n, NULL);
        // valid UTF-8 input: no boundary may sit on any continuation byte
        span *sp = (span *)fb.ptr;
        for (size_t j = 0; j < fb.len / sizeof(span); j++)
            if (((uint8_t)fz[sp[j].s] & 0xC0) == 0x80 || (sp[j].e < n && ((uint8_t)fz[sp[j].e] & 0xC0) == 0x80)) {
                printf("FAIL fuzz %s: span [%u,%u) splits a character\n", langs[k], sp[j].s, sp[j].e);
                fails++; break;
            }
        validate(fz, n, &fb, langs[k]);
        buf_free(&fb);
    }
    // guard pages: each line placed flush against PROT_NONE pages on both sides;
    // any read outside [start, end) crashes the test
    long pg = sysconf(_SC_PAGESIZE);
    char *m = mmap(NULL, 3 * pg, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    mprotect(m, pg, PROT_NONE);
    mprotect(m + 2 * pg, pg, PROT_NONE);
    char *data = m + pg;
    size_t lines = 0;
    for (size_t k = 0; k < sizeof langs / sizeof langs[0]; k++) {
        const void *lg = N(langs[k]);
        size_t ls = 0;
        for (int rep = 0; rep < 400 && ls < n; rep++) {
            size_t le = ls;
            while (le < n && fz[le] != '\n') le++;
            size_t len = le - ls;
            if (len > (size_t)pg) len = (size_t)pg;
            for (int side = 0; side < 2; side++) {
                char *t = side ? data + pg - len : data;   // flush right / flush left
                memcpy(t, fz + ls, len);
                for (uint64_t st0 = 0; st0 < 6; st0++) {   // every starting mode
                    uint64_t st = st0 == 5 ? (5 | ('`' << 8) | (3 << 16)) : st0;
                    buf gb = {0};
                    syn_line(lg, t, 0, len, &st, &gb);
                    buf_free(&gb);
                }
                lines++;
            }
            ls = le + 1;
        }
    }
    munmap(m, 3 * pg);
    printf("guard-page test: %zu lines x 6 start states, no out-of-range reads\n", lines);
    free(fz);

    // lang == 0 must be a no-op
    buf b = {0}; uint64_t st = 0;
    syn_line(NULL, "abc", 0, 3, &st, &b);
    if (b.len) { printf("FAIL null lang\n"); fails++; }
}

static char *slurp(const char *path, size_t *n) {
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); exit(2); }
    fseek(f, 0, SEEK_END); *n = (size_t)ftell(f); fseek(f, 0, SEEK_SET);
    char *s = malloc(*n + 1);
    if (fread(s, 1, *n, f) != *n) { perror("read"); exit(2); }
    s[*n] = 0; fclose(f);
    return s;
}

int main(int argc, char **argv) {
    if (argc == 1) {
        tests();
        printf(fails ? "%d FAILED\n" : "all syntax tests passed\n", fails);
        return fails != 0;
    }
    int checkonly = argc == 3 && !strcmp(argv[1], "-check");
    const char *path = argv[checkonly ? 2 : 1];
    size_t n; char *src = slurp(path, &n);
    const void *lang = P(path);
    if (!lang) lang = N("c");                   // unknown files: exercise the C tokenizer
    clock_t t0 = clock();
    buf b = tokenize(lang, src, n, NULL);
    double ms = (clock() - t0) * 1000.0 / CLOCKS_PER_SEC;
    validate(src, n, &b, path);
    if (checkonly) {
        printf("%s: %zu bytes, %llu spans, %.1f ms%s\n", path, n, b.len / sizeof(span), ms,
               fails ? " INVALID" : " ok");
        return fails != 0;
    }
    static const char *col[] = {"", "\x1b[35m", "\x1b[36m", "\x1b[31m", "\x1b[34m", "\x1b[90m",
                                "\x1b[33m", "\x1b[32m", "\x1b[94m", "\x1b[1;35m", "\x1b[4;34m"};
    span *sp = (span *)b.ptr;
    size_t pos = 0;
    for (size_t k = 0; k < b.len / sizeof(span); k++) {
        fwrite(src + pos, 1, sp[k].s - pos, stdout);
        printf("%s%.*s\x1b[0m", col[sp[k].c], (int)(sp[k].e - sp[k].s), src + sp[k].s);
        pos = sp[k].e;
    }
    fwrite(src + pos, 1, n - pos, stdout);
    return 0;
}
