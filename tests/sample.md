# Plumb Markdown Preview

A **Markdown** renderer written in *ARM64 assembly*. It handles `inline code`,
~~strikethrough~~, ***bold italic***, snake_case_words and [links](https://github.com "GitHub").
Bare URLs work too: https://example.com/docs. Entities: &copy; 2026 &mdash; AT&T.

## Lists

- First item
- Second item with a hard break  
  on the next line
  - Nested item
    - Third level
- [x] Finished task
- [ ] Open task

1. Install
2. Build:
   ```bash
   make && ./plumb ~/dev/repo
   ```
3. Run

> **Note:** blockquotes can hold *formatting*
> and span multiple lines.
>
> - even lists

### Code

```c
#include <stdio.h>
int main(void) {
    printf("hello %d\n", 42); // comment
    return 0;
}
```

    indented code block
    second line

#### Table

| Feature | Status | Lines |
|:--------|:------:|------:|
| Headings | done | 120 |
| Tables | done | 210 |
| Images | placeholder | 0 |

![Screenshot of the app](docs/screenshot.png)

<details>
<summary>Click to expand</summary>

Hidden <kbd>Cmd</kbd>+<kbd>R</kbd> content. <script>alert("x")</script>
</details>

<!-- this comment is invisible -->

---

Setext Heading
==============

The end.
