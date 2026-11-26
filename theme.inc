// theme.inc — indexes into _g_colors (array of NSColor *, built in main.s).
// 1..10 are the syntax classes SYN_KEYWORD..SYN_LINK from macros.inc.

.equ COL_TEXT,      0                   // normal text (labelColor)
.equ COL_GUTTER,   11                   // line numbers
.equ COL_ADD_MARK, 12                   // '+' marker
.equ COL_DEL_MARK, 13                   // '-' marker
.equ COL_ADD_BG,   14                   // added line background
.equ COL_DEL_BG,   15                   // removed line background
.equ COL_HUNK,     16                   // @@ separators
.equ COL_ST_M,     17                   // status letters in the file list
.equ COL_ST_A,     18
.equ COL_ST_D,     19
.equ COL_ST_C,     20
.equ COL_DIM,      21                   // secondary text (secondaryLabelColor)
.equ COL_ERR,      22                   // error messages
.equ COL_OK,       23                   // success messages
.equ COL_RUNNING,  24                   // GitHub Actions: queued / in progress
.equ COL_COUNT,    25
