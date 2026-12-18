const std = @import("std");

pub const CountOptions = struct {
    show_comments: bool = true,
    show_blanks: bool = false,
    count_symbol_only: bool = false,
    count_complexity: bool = false,
};

pub const LineCount = struct {
    test_count: u64,
    comment_count: u64,
    blank_count: u64,
    code_count: u64,
    decisions: u64 = 0,
    functions: u64 = 0,
};

pub const LineKind = enum {
    skipped,
    code,
    test_line,
    comment,
    blank,
};

pub const BlockComment = struct {
    start: []const u8,
    end: []const u8,
};

pub const InlineTestMode = enum {
    none,
    rust_cfg_mod,
    zig_test_block,
};

const empty_strings = [_][]const u8{};
const empty_blocks = [_]BlockComment{};

pub const Complexity = struct {
    branch_keywords: []const []const u8 = &generic_branch_keywords,
    branch_operators: []const []const u8 = &generic_branch_operators,
    fn_keywords: []const []const u8 = &generic_fn_keywords,
    fn_operators: []const []const u8 = &empty_strings,
    fn_c_like: bool = false,
};

const disabled_complexity = Complexity{
    .branch_keywords = &empty_strings,
    .branch_operators = &empty_strings,
    .fn_keywords = &empty_strings,
    .fn_operators = &empty_strings,
};
const generic_branch_keywords = [_][]const u8{
    "if", "elif", "for", "while", "case", "when", "catch", "except", "unless", "until",
};
const generic_branch_operators = [_][]const u8{ "&&", "||" };
const generic_fn_keywords = [_][]const u8{ "fn", "def", "func", "function", "sub", "proc" };

pub const Plugin = struct {
    name: []const u8,
    line_comment_prefixes: []const []const u8 = &empty_strings,
    block_comments: []const BlockComment = &empty_blocks,
    test_filename_prefixes: []const []const u8 = &empty_strings,
    test_filename_suffixes: []const []const u8 = &empty_strings,
    dotted_test_markers: []const []const u8 = &empty_strings,
    exact_test_basenames: []const []const u8 = &empty_strings,
    inline_test_mode: InlineTestMode = .none,
    complexity: Complexity = .{},
    /// Lookup tables derived from the fields above. Filled in by `compile`.
    scan: ScanTable = .{},
};

// ---------- compiled scan tables ----------
//
// The scanner never loops over a plugin's string lists per byte. `compile`
// folds them into a 256-entry byte-class table at comptime, so one table load
// rejects the bytes that cannot start a comment, keyword, or operator.

const cls_code: u8 = 1 << 0; // alphanumeric, '_', or non-ASCII
const cls_ws: u8 = 1 << 1; // space, tab, carriage return
const cls_line: u8 = 1 << 2; // may start a line-comment prefix
const cls_block: u8 = 1 << 3; // may start a block-comment opener
const cls_operator: u8 = 1 << 4; // may start a complexity operator
const cls_keyword: u8 = 1 << 5; // may start a complexity keyword
const cls_complexity: u8 = cls_code | cls_line | cls_block | cls_operator;

const max_block_comments = 2;
const operator_len = 2;

const Keyword = struct {
    word: []const u8,
    decisions: u8 = 0,
    functions: u8 = 0,
};

const Operator = struct {
    text: [operator_len]u8,
    decisions: u8 = 0,
    functions: u8 = 0,
};

const ScanTable = struct {
    class: [256]u8 = @splat(0),
    keywords: []const Keyword = &.{},
    /// Bit `n` is set when some keyword is `n` bytes long.
    keyword_lens: u64 = 0,
    operators: []const Operator = &.{},
    complexity: bool = false,
};

fn compile(comptime spec: Plugin) Plugin {
    var plugin = spec;
    plugin.scan = comptime buildScanTable(spec);
    return plugin;
}

fn buildScanTable(comptime spec: Plugin) ScanTable {
    @setEvalBranchQuota(100_000);
    var table = ScanTable{};

    for (&table.class, 0..) |*cls, i| {
        const byte: u8 = @intCast(i);
        if (isCodeByte(byte)) cls.* |= cls_code;
        if (isWhitespaceByte(byte)) cls.* |= cls_ws;
    }

    // The scanner relies on comment delimiters never containing whitespace or
    // line breaks, and on their first byte never being part of an identifier.
    for (spec.line_comment_prefixes) |prefix| {
        checkDelimiter(spec, prefix);
        if (prefix.len == 0) {
            for (&table.class) |*cls| cls.* |= cls_line;
        } else {
            table.class[prefix[0]] |= cls_line;
        }
    }
    if (spec.block_comments.len > max_block_comments) {
        @compileError(spec.name ++ ": too many block comment styles");
    }
    for (spec.block_comments) |block| {
        if (block.start.len == 0 or block.end.len == 0) {
            @compileError(spec.name ++ ": empty block comment delimiter");
        }
        checkDelimiter(spec, block.start);
        checkDelimiter(spec, block.end);
        table.class[block.start[0]] |= cls_block;
    }

    const cx = spec.complexity;
    table.complexity = complexityEnabled(cx);

    var keywords: []const Keyword = &.{};
    for (cx.branch_keywords) |word| keywords = mergeKeyword(spec, keywords, .{ .word = word, .decisions = 1 });
    for (cx.fn_keywords) |word| keywords = mergeKeyword(spec, keywords, .{ .word = word, .functions = 1 });
    for (keywords) |keyword| {
        table.class[keyword.word[0]] |= cls_keyword;
        table.keyword_lens |= @as(u64, 1) << @intCast(keyword.word.len);
    }
    const final_keywords = keywords[0..keywords.len].*;
    table.keywords = &final_keywords;

    var operators: []const Operator = &.{};
    for (cx.branch_operators) |text| operators = mergeOperator(spec, operators, text, 1, 0);
    for (cx.fn_operators) |text| operators = mergeOperator(spec, operators, text, 0, 1);
    for (operators) |operator| {
        table.class[operator.text[0]] |= cls_operator;
        // One left-to-right pass counts every operator only if matches cannot
        // run into a comment opener or into a different operator.
        if (table.class[operator.text[1]] & (cls_line | cls_block) != 0) {
            @compileError(spec.name ++ ": operator overlaps a comment delimiter");
        }
        for (operators) |other| {
            if (!std.mem.eql(u8, &operator.text, &other.text) and operator.text[1] == other.text[0]) {
                @compileError(spec.name ++ ": complexity operators overlap");
            }
        }
    }
    const final_operators = operators[0..operators.len].*;
    table.operators = &final_operators;

    return table;
}

fn checkDelimiter(comptime spec: Plugin, comptime text: []const u8) void {
    for (text) |c| {
        if (isWhitespaceByte(c) or c == '\n') @compileError(spec.name ++ ": comment delimiter contains whitespace");
    }
    if (text.len > 0 and isCodeByte(text[0])) {
        @compileError(spec.name ++ ": comment delimiter starts with an identifier byte");
    }
}

fn mergeKeyword(comptime spec: Plugin, comptime list: []const Keyword, comptime keyword: Keyword) []const Keyword {
    if (keyword.word.len == 0 or keyword.word.len >= 64) @compileError(spec.name ++ ": bad complexity keyword length");
    for (keyword.word) |c| {
        if (!isCodeByte(c)) @compileError(spec.name ++ ": complexity keyword is not an identifier");
    }
    var merged: [list.len + 1]Keyword = undefined;
    @memcpy(merged[0..list.len], list);
    for (merged[0..list.len]) |*existing| {
        if (!std.mem.eql(u8, existing.word, keyword.word)) continue;
        existing.decisions += keyword.decisions;
        existing.functions += keyword.functions;
        const out = merged[0..list.len].*;
        return &out;
    }
    merged[list.len] = keyword;
    const out = merged;
    return &out;
}

fn mergeOperator(
    comptime spec: Plugin,
    comptime list: []const Operator,
    comptime text: []const u8,
    comptime decisions: u8,
    comptime functions: u8,
) []const Operator {
    if (text.len != operator_len) @compileError(spec.name ++ ": complexity operators must be two bytes");
    for (text) |c| {
        if (isCodeByte(c)) @compileError(spec.name ++ ": complexity operator contains an identifier byte");
    }
    var merged: [list.len + 1]Operator = undefined;
    @memcpy(merged[0..list.len], list);
    for (merged[0..list.len]) |*existing| {
        if (!std.mem.eql(u8, &existing.text, text)) continue;
        existing.decisions += decisions;
        existing.functions += functions;
        const out = merged[0..list.len].*;
        return &out;
    }
    merged[list.len] = .{ .text = text[0..operator_len].*, .decisions = decisions, .functions = functions };
    const out = merged;
    return &out;
}

const generic_line_comment_prefixes = [_][]const u8{ "//", "--", "#", "'" };
const default_test_path_dirs = [_][]const u8{
    "test", "tests",   "spec",       "specs",   "__tests__",
    "e2e",  "cypress", "playwright", "testing", "fixtures",
};
const default_test_prefixes = [_][]const u8{ "test_", "tests_" };
const default_test_suffixes = [_][]const u8{ "_test", "_tests", "_spec" };
const default_dotted_test_markers = [_][]const u8{ "test", "spec" };
/// Languages whose test frameworks name tests "spec": RSpec, Jasmine/Mocha,
/// Crystal, busted, phpspec/Kahlan, ESpec, Hspec. Elsewhere a `spec/` tree,
/// `foo_spec` or `foo.spec` usually holds specifications (TLA+ models,
/// OpenAPI or JSON Schema contracts), which are not tests.
const spec_test_exts = [_][]const u8{
    "rb",   "rake",      "cr",      "js",  "jsx", "mjs",    "cjs",
    "ts",   "tsx",       "mts",     "cts", "vue", "svelte", "coffee",
    "iced", "litcoffee", "liticed", "lua", "php", "ex",     "exs",
    "hs",
};
const default_exact_test_basenames = [_][]const u8{"conftest.py"};
const jvm_test_suffixes = [_][]const u8{ "Test", "Tests", "IT", "ITCase" };
const zig_exact_test_basenames = [_][]const u8{ "test.zig", "tests.zig" };

const c_block_comments = [_]BlockComment{
    .{ .start = "/*", .end = "*/" },
};
const markup_block_comments = [_]BlockComment{
    .{ .start = "<!--", .end = "-->" },
};
const haskell_block_comments = [_]BlockComment{
    .{ .start = "{-", .end = "-}" },
};
const lua_block_comments = [_]BlockComment{
    .{ .start = "--[[", .end = "]]" },
};
const lean_block_comments = [_]BlockComment{
    // Also covers `/--` doc comments and `/-!` module docs.
    .{ .start = "/-", .end = "-/" },
};
const ml_block_comments = [_]BlockComment{
    .{ .start = "(*", .end = "*)" },
};
const racket_block_comments = [_]BlockComment{
    .{ .start = "#|", .end = "|#" },
};
const julia_block_comments = [_]BlockComment{
    .{ .start = "#=", .end = "=#" },
};
const lilypond_block_comments = [_]BlockComment{
    .{ .start = "%{", .end = "%}" },
};
const ruby_block_comments = [_]BlockComment{
    .{ .start = "=begin", .end = "=end" },
};
const handlebars_block_comments = [_]BlockComment{
    .{ .start = "{{!--", .end = "--}}" },
    .{ .start = "<!--", .end = "-->" },
};
const svelte_block_comments = [_]BlockComment{
    .{ .start = "<!--", .end = "-->" },
    .{ .start = "/*", .end = "*/" },
};

const slash_prefixes = [_][]const u8{"//"};
const slash_hash_prefixes = [_][]const u8{ "//", "#" };
const hash_prefixes = [_][]const u8{"#"};
const dash_prefixes = [_][]const u8{"--"};
const apostrophe_prefixes = [_][]const u8{"'"};
const semicolon_prefixes = [_][]const u8{";"};
const percent_prefixes = [_][]const u8{"%"};
const bang_prefixes = [_][]const u8{"!"};
const slash_dash_prefixes = [_][]const u8{ "//-", "//" };
const handlebars_prefixes = [_][]const u8{"{{!"};

const c_family_complexity = Complexity{
    .branch_keywords = &.{ "if", "for", "while", "case", "catch", "switch" },
    .branch_operators = &.{ "&&", "||" },
    .fn_keywords = &.{"function"},
    .fn_operators = &.{"=>"},
    .fn_c_like = true,
};

const go_complexity = Complexity{
    .branch_keywords = &.{ "if", "for", "case", "select", "switch" },
    .branch_operators = &.{ "&&", "||" },
    .fn_keywords = &.{"func"},
};

const rust_complexity = Complexity{
    .branch_keywords = &.{ "if", "while", "for", "loop", "match" },
    .branch_operators = &.{ "&&", "||" },
    .fn_keywords = &.{"fn"},
};

const zig_complexity = Complexity{
    .branch_keywords = &.{ "if", "while", "for", "switch", "catch", "orelse", "and", "or" },
    .branch_operators = &empty_strings,
    .fn_keywords = &.{"fn"},
};

const python_complexity = Complexity{
    .branch_keywords = &.{ "if", "elif", "for", "while", "except", "case", "and", "or" },
    .branch_operators = &empty_strings,
    .fn_keywords = &.{ "def", "lambda" },
};

const lean_complexity = Complexity{
    .branch_keywords = &.{ "if", "match", "for", "while", "unless" },
    .branch_operators = &.{ "&&", "||" },
    .fn_keywords = &.{ "def", "theorem", "lemma", "instance", "abbrev", "example", "fun" },
};

/// Used for extensions without a dedicated plugin (for example `--add` ones).
const generic_plugin = compile(.{
    .name = "generic",
    .line_comment_prefixes = &generic_line_comment_prefixes,
    .complexity = disabled_complexity,
});

const c_family_plugin = compile(.{
    .name = "c-family",
    .line_comment_prefixes = &slash_prefixes,
    .block_comments = &c_block_comments,
    .complexity = c_family_complexity,
});

const go_like_plugin = compile(.{
    .name = "go-like",
    .line_comment_prefixes = &slash_prefixes,
    .block_comments = &c_block_comments,
    .complexity = go_complexity,
});

const css_plugin = compile(.{
    .name = "css",
    .block_comments = &c_block_comments,
    .complexity = disabled_complexity,
});

const html_plugin = compile(.{
    .name = "html",
    .block_comments = &markup_block_comments,
    .complexity = disabled_complexity,
});

const svelte_plugin = compile(.{
    .name = "svelte",
    .line_comment_prefixes = &slash_prefixes,
    .block_comments = &svelte_block_comments,
    .complexity = c_family_complexity,
});

const jvm_plugin = compile(.{
    .name = "jvm",
    .line_comment_prefixes = &slash_prefixes,
    .block_comments = &c_block_comments,
    .test_filename_suffixes = &jvm_test_suffixes,
    .complexity = c_family_complexity,
});

const rust_plugin = compile(.{
    .name = "rust",
    .line_comment_prefixes = &slash_prefixes,
    .block_comments = &c_block_comments,
    .inline_test_mode = .rust_cfg_mod,
    .complexity = rust_complexity,
});

const zig_plugin = compile(.{
    .name = "zig",
    .line_comment_prefixes = &slash_prefixes,
    .exact_test_basenames = &zig_exact_test_basenames,
    .inline_test_mode = .zig_test_block,
    .complexity = zig_complexity,
});

const python_plugin = compile(.{
    .name = "python",
    .line_comment_prefixes = &hash_prefixes,
    .complexity = python_complexity,
});

const terraform_plugin = compile(.{
    .name = "terraform",
    .line_comment_prefixes = &slash_hash_prefixes,
    .block_comments = &c_block_comments,
});

const nix_plugin = compile(.{
    .name = "nix",
    .line_comment_prefixes = &hash_prefixes,
    .block_comments = &c_block_comments,
});

const markdown_plugin = compile(.{
    .name = "markdown",
    // Blank lines are classified first. The empty prefix matches every other line.
    .line_comment_prefixes = &.{""},
    .complexity = disabled_complexity,
});

const yaml_plugin = compile(.{
    .name = "yaml",
    .line_comment_prefixes = &hash_prefixes,
    .complexity = disabled_complexity,
});

const lua_plugin = compile(.{
    .name = "lua",
    .line_comment_prefixes = &dash_prefixes,
    .block_comments = &lua_block_comments,
});

const sql_plugin = compile(.{
    .name = "sql",
    .line_comment_prefixes = &dash_prefixes,
    .block_comments = &c_block_comments,
});

const haskell_plugin = compile(.{
    .name = "haskell",
    .line_comment_prefixes = &dash_prefixes,
    .block_comments = &haskell_block_comments,
});

const julia_plugin = compile(.{
    .name = "julia",
    .line_comment_prefixes = &hash_prefixes,
    .block_comments = &julia_block_comments,
});

const tla_line_comment_prefixes = [_][]const u8{"\\*"};

const tla_plugin = compile(.{
    .name = "tla",
    .line_comment_prefixes = &tla_line_comment_prefixes,
    .block_comments = &ml_block_comments,
    .complexity = disabled_complexity,
});

const lean_plugin = compile(.{
    .name = "lean",
    .line_comment_prefixes = &dash_prefixes,
    .block_comments = &lean_block_comments,
    .complexity = lean_complexity,
});

const ml_plugin = compile(.{
    .name = "ml",
    .line_comment_prefixes = &slash_prefixes,
    .block_comments = &ml_block_comments,
});

const clojure_plugin = compile(.{
    .name = "clojure",
    .line_comment_prefixes = &semicolon_prefixes,
});

const racket_plugin = compile(.{
    .name = "racket",
    .line_comment_prefixes = &semicolon_prefixes,
    .block_comments = &racket_block_comments,
});

const erlang_plugin = compile(.{
    .name = "erlang",
    .line_comment_prefixes = &percent_prefixes,
});

const percent_block_plugin = compile(.{
    .name = "percent-block",
    .line_comment_prefixes = &percent_prefixes,
    .block_comments = &lilypond_block_comments,
});

const percent_only_plugin = compile(.{
    .name = "percent-only",
    .line_comment_prefixes = &percent_prefixes,
});

const bang_plugin = compile(.{
    .name = "bang",
    .line_comment_prefixes = &bang_prefixes,
});

const basic_plugin = compile(.{
    .name = "basic",
    .line_comment_prefixes = &apostrophe_prefixes,
});

const php_plugin = compile(.{
    .name = "php",
    .line_comment_prefixes = &slash_hash_prefixes,
    .block_comments = &c_block_comments,
});

const pug_plugin = compile(.{
    .name = "pug",
    .line_comment_prefixes = &slash_dash_prefixes,
});

const handlebars_plugin = compile(.{
    .name = "handlebars",
    .line_comment_prefixes = &handlebars_prefixes,
    .block_comments = &handlebars_block_comments,
});

const ruby_plugin = compile(.{
    .name = "ruby",
    .line_comment_prefixes = &hash_prefixes,
    .block_comments = &ruby_block_comments,
});

const hash_only_plugin = compile(.{
    .name = "hash-only",
    .line_comment_prefixes = &hash_prefixes,
});

const apostrophe_only_plugin = compile(.{
    .name = "apostrophe-only",
    .line_comment_prefixes = &apostrophe_prefixes,
});

const dash_only_plugin = compile(.{
    .name = "dash-only",
    .line_comment_prefixes = &dash_prefixes,
});

const semicolon_only_plugin = compile(.{
    .name = "semicolon-only",
    .line_comment_prefixes = &semicolon_prefixes,
});

const c_family_exts = [_][]const u8{
    "c",   "cpp",   "h",     "hpp",   "cc",   "cxx",    "hh",     "hxx",
    "js",  "jsx",   "ts",    "tsx",   "mjs",  "cjs",    "proto",  "cs",
    "csx", "dart",  "hx",    "swift", "sol",  "move",   "mo",     "m",
    "mm",  "scala", "kt",    "kts",   "java", "groovy", "gradle", "gvy",
    "gy",  "gsh",   "v",     "vh",    "sv",   "svh",    "sc",     "bs",
    "nut", "php",   "phtml", "php3",  "php4", "php5",   "phps",
};

const go_like_exts = [_][]const u8{
    "go",
};

const css_exts = [_][]const u8{
    "css", "scss", "sass", "less", "styl", "stylus",
};

const html_exts = [_][]const u8{
    "htm", "html", "htmx", "xhtml", "xml", "svg", "shtml",
};

const hash_only_exts = [_][]const u8{
    "bzl",       "cmake",   "mk",  "py",   "sh",    "yml",  "yaml", "gql",
    "coffee",    "cr",      "ex",  "exs",  "nim",   "nims", "prql", "r",
    "rpy",       "pyi",     "pyw", "rpym", "rpymc", "pl",   "pm",   "ls",
    "litcoffee", "liticed",
};

const dash_only_exts = [_][]const u8{
    "vhd", "vhdl",
};

const haskell_exts = [_][]const u8{
    "hs", "agda", "lagda", "lhs", "fut",
};

const ml_exts = [_][]const u8{
    "fs", "fsi", "fsx", "fsscript", "ml", "mli", "mll", "mly",
};

const clojure_exts = [_][]const u8{
    "clj", "cljs", "cljc", "hy",
};

const erlang_exts = [_][]const u8{
    "erl", "hrl", "escript", "xrl", "yrl", "app.src",
};

const percent_block_exts = [_][]const u8{
    "ly", "ily", "lyi",
};

const bang_exts = [_][]const u8{
    "f", "for", "f90", "f95", "f03", "f08",
};

const basic_exts = [_][]const u8{
    "vb", "bas", "cls", "frm", "brs",
};

const semicolon_only_exts = [_][]const u8{
    "asm", "s",
};

pub fn resolve(ext: []const u8) ?*const Plugin {
    if (asciiEqlIgnoreCase(ext, "md")) return &markdown_plugin;
    if (hasExt(&[_][]const u8{"svelte"}, ext)) return &svelte_plugin;
    if (hasExt(&[_][]const u8{"rs"}, ext)) return &rust_plugin;
    if (hasExt(&[_][]const u8{"zig"}, ext)) return &zig_plugin;
    if (hasExt(&[_][]const u8{"sql"}, ext)) return &sql_plugin;
    if (hasExt(&[_][]const u8{"lua"}, ext)) return &lua_plugin;
    if (hasExt(&[_][]const u8{"tla"}, ext)) return &tla_plugin;
    if (hasExt(&[_][]const u8{"lean"}, ext)) return &lean_plugin;
    if (hasExt(&[_][]const u8{"nix"}, ext)) return &nix_plugin;
    if (hasExt(&[_][]const u8{ "yml", "yaml" }, ext)) return &yaml_plugin;
    if (hasExt(&[_][]const u8{"tf"}, ext)) return &terraform_plugin;
    if (hasExt(&[_][]const u8{ "py", "pyi", "pyw", "rpy", "rpym", "rpymc" }, ext)) return &python_plugin;
    if (hasExt(&[_][]const u8{ "rkt", "rktd", "rktl" }, ext)) return &racket_plugin;
    if (hasExt(&[_][]const u8{"jl"}, ext)) return &julia_plugin;
    if (hasExt(&[_][]const u8{ "pug", "jade" }, ext)) return &pug_plugin;
    if (hasExt(&[_][]const u8{ "hbs", "handlebars", "mustache" }, ext)) return &handlebars_plugin;
    if (hasExt(&[_][]const u8{ "java", "kt", "kts", "scala", "groovy", "gradle", "gvy", "gy", "gsh" }, ext)) {
        return &jvm_plugin;
    }
    if (hasExt(&html_exts, ext)) return &html_plugin;
    if (hasExt(&css_exts, ext)) return &css_plugin;
    if (hasExt(&haskell_exts, ext)) return &haskell_plugin;
    if (hasExt(&ml_exts, ext)) return &ml_plugin;
    if (hasExt(&clojure_exts, ext)) return &clojure_plugin;
    if (hasExt(&erlang_exts, ext)) return &erlang_plugin;
    if (hasExt(&percent_block_exts, ext)) return &percent_block_plugin;
    if (hasExt(&[_][]const u8{"tex"}, ext)) return &percent_only_plugin;
    if (hasExt(&bang_exts, ext)) return &bang_plugin;
    if (hasExt(&basic_exts, ext)) return &basic_plugin;
    if (hasExt(&semicolon_only_exts, ext)) return &semicolon_only_plugin;
    if (hasExt(&[_][]const u8{ "php", "phtml", "php3", "php4", "php5", "phps" }, ext)) return &php_plugin;
    if (hasExt(&[_][]const u8{"rb"}, ext)) return &ruby_plugin;
    if (hasExt(&go_like_exts, ext)) return &go_like_plugin;
    if (hasExt(&c_family_exts, ext)) return &c_family_plugin;
    if (hasExt(&hash_only_exts, ext)) return &hash_only_plugin;
    if (hasExt(&dash_only_exts, ext)) return &dash_only_plugin;
    return null;
}

pub const Family = struct {
    name: []const u8,
    exts: []const []const u8,
};

/// Summary groups: the big languages by name, the rest by field. Kept apart
/// from the plugins, which group by comment syntax rather than by ecosystem.
pub const families = [_]Family{
    .{ .name = "web", .exts = &.{
        "js",         "jsx",      "mjs",   "cjs",  "ts",     "tsx",       "mts",  "cts",
        "vue",        "svelte",   "astro", "css",  "scss",   "sass",      "less", "styl",
        "stylus",     "htm",      "html",  "htmx", "xhtml",  "shtml",     "svg",  "hbs",
        "handlebars", "mustache", "pug",   "jade", "coffee", "litcoffee", "iced", "liticed",
        "ls",         "php",      "phtml", "php3", "php4",   "php5",      "phps",
    } },
    .{ .name = "python", .exts = &.{ "py", "pyi", "pyw", "pyx", "ipynb", "rpy", "rpym", "rpymc" } },
    .{ .name = "rust", .exts = &.{"rs"} },
    .{ .name = "go", .exts = &.{"go"} },
    .{ .name = "zig", .exts = &.{"zig"} },
    .{ .name = "c/c++", .exts = &.{ "c", "h", "cpp", "hpp", "cc", "cxx", "hh", "hxx", "m", "mm" } },
    .{ .name = "jvm", .exts = &.{ "java", "kt", "kts", "scala", "sc", "groovy", "gradle", "gvy", "gy", "gsh" } },
    .{ .name = "dotnet", .exts = &.{ "cs", "csx", "fs", "fsi", "fsx", "fsscript", "vb" } },
    .{ .name = "mobile", .exts = &.{ "swift", "dart" } },
    .{ .name = "functional", .exts = &.{
        "hs",   "lhs",     "fut", "ml",   "mli",  "mll", "mly", "clj",     "cljs",
        "cljc", "hy",      "rkt", "rktd", "rktl", "erl", "hrl", "escript", "xrl",
        "yrl",  "app.src", "ex",  "exs",  "elm",
    } },
    .{ .name = "formal", .exts = &.{ "tla", "lean", "agda", "lagda" } },
    .{ .name = "contracts", .exts = &.{ "sol", "move", "mo" } },
    .{ .name = "scripting", .exts = &.{ "sh", "bash", "zsh", "fish", "lua", "pl", "pm", "t", "rb", "cr", "nim", "nims" } },
    .{ .name = "scientific", .exts = &.{ "r", "jl", "f", "for", "f90", "f95", "f03", "f08" } },
    .{ .name = "hardware", .exts = &.{ "v", "vh", "sv", "svh", "vhd", "vhdl" } },
    .{ .name = "systems", .exts = &.{ "asm", "s" } },
    .{ .name = "build", .exts = &.{ "cmake", "mk", "bzl", "nix", "tf" } },
    .{ .name = "data", .exts = &.{ "json", "yml", "yaml", "toml", "xml", "proto", "gql", "sql", "prql", "cfg", "ini", "csv" } },
    .{ .name = "docs", .exts = &.{ "md", "tex", "pod", "rst", "adoc", "txt" } },
};

pub const other_family = "other";

pub const SiblingFamily = struct {
    ext: []const u8,
    sibling_ext: []const u8,
    family: []const u8,
};

/// Ambiguous extensions that join another family when a file with
/// `sibling_ext` sits in the same directory: a `.cfg` beside a `.tla`
/// module is a TLC model config, not generic configuration.
pub const sibling_families = [_]SiblingFamily{
    .{ .ext = "cfg", .sibling_ext = "tla", .family = "formal" },
};

/// Returns the summary group for an extension, or `other_family`.
pub fn family(ext: []const u8) []const u8 {
    for (families) |fam| {
        if (hasExt(fam.exts, ext)) return fam.name;
    }
    return other_family;
}

pub fn isTestPath(path: []const u8, plugin: ?*const Plugin) bool {
    var it = std.mem.splitScalar(u8, path, '/');
    var parts_buf: [256][]const u8 = undefined;
    var n: usize = 0;
    while (it.next()) |part| {
        if (n >= parts_buf.len) break;
        parts_buf[n] = part;
        n += 1;
    }
    if (n == 0) return false;

    const spec_marks_tests = specMarksTests(parts_buf[n - 1]);
    if (n >= 2) {
        for (parts_buf[0 .. n - 1]) |comp| {
            for (default_test_path_dirs) |dir| {
                if (!spec_marks_tests and isSpecMarker(dir)) continue;
                if (asciiEqlIgnoreCase(comp, dir)) return true;
            }
        }
    }

    const base = parts_buf[n - 1];
    for (default_exact_test_basenames) |name| {
        if (asciiEqlIgnoreCase(base, name)) return true;
    }
    if (plugin) |lang| {
        for (lang.exact_test_basenames) |name| {
            if (asciiEqlIgnoreCase(base, name)) return true;
        }
    }

    const dot = std.mem.lastIndexOfScalar(u8, base, '.') orelse return false;
    if (dot == 0) return false;

    const name = base[0..dot];
    if (name.len == 0) return false;

    for (default_test_prefixes) |prefix| {
        if (asciiStartsWithIgnoreCase(name, prefix) and name.len > prefix.len) return true;
    }
    if (plugin) |lang| {
        for (lang.test_filename_prefixes) |prefix| {
            if (asciiStartsWithIgnoreCase(name, prefix) and name.len > prefix.len) return true;
        }
    }

    for (default_test_suffixes) |suffix| {
        if (!spec_marks_tests and isSpecMarker(suffix)) continue;
        if (name.len > suffix.len and asciiEndsWithIgnoreCase(name, suffix)) return true;
    }
    if (plugin) |lang| {
        for (lang.test_filename_suffixes) |suffix| {
            if (name.len > suffix.len and asciiEndsWithIgnoreCase(name, suffix)) return true;
        }
    }

    if (std.mem.lastIndexOfScalar(u8, name, '.')) |inner| {
        const marker = name[inner + 1 ..];
        for (default_dotted_test_markers) |candidate| {
            if (!spec_marks_tests and isSpecMarker(candidate)) continue;
            if (asciiEqlIgnoreCase(marker, candidate)) return true;
        }
        if (plugin) |lang| {
            for (lang.dotted_test_markers) |candidate| {
                if (asciiEqlIgnoreCase(marker, candidate)) return true;
            }
        }
    }

    return false;
}

fn specMarksTests(base: []const u8) bool {
    const dot = std.mem.lastIndexOfScalar(u8, base, '.') orelse return false;
    return hasExt(&spec_test_exts, base[dot + 1 ..]);
}

fn isSpecMarker(marker: []const u8) bool {
    const word = std.mem.trimStart(u8, marker, "_");
    return std.mem.eql(u8, word, "spec") or std.mem.eql(u8, word, "specs");
}

pub fn countFile(
    content: []const u8,
    force_test: bool,
    plugin: ?*const Plugin,
    opts: CountOptions,
) LineCount {
    var sink = CountSink{};
    const complexity = scanContent(CountSink, &sink, content, force_test, plugin orelse &generic_plugin, opts);
    return .{
        .test_count = sink.counts[@intFromEnum(LineKind.test_line)],
        .comment_count = sink.counts[@intFromEnum(LineKind.comment)],
        .blank_count = sink.counts[@intFromEnum(LineKind.blank)],
        .code_count = sink.counts[@intFromEnum(LineKind.code)],
        .decisions = complexity.decisions,
        .functions = complexity.functions,
    };
}

pub fn classifyFileLines(
    allocator: std.mem.Allocator,
    content: []const u8,
    force_test: bool,
    plugin: ?*const Plugin,
    opts: CountOptions,
) ![]LineKind {
    const kinds = try allocator.alloc(LineKind, std.mem.countScalar(u8, content, '\n') + 1);
    var sink = KindSink{ .kinds = kinds };
    var line_opts = opts;
    line_opts.count_complexity = false;
    _ = scanContent(KindSink, &sink, content, force_test, plugin orelse &generic_plugin, line_opts);
    std.debug.assert(sink.len == kinds.len);
    return kinds;
}

const CountSink = struct {
    counts: [@typeInfo(LineKind).@"enum".fields.len]u64 = @splat(0),

    inline fn add(self: *CountSink, kind: LineKind) void {
        self.counts[@intFromEnum(kind)] += 1;
    }
};

const KindSink = struct {
    kinds: []LineKind,
    len: usize = 0,

    inline fn add(self: *KindSink, kind: LineKind) void {
        self.kinds[self.len] = kind;
        self.len += 1;
    }
};

const CountState = struct {
    active_block_comment_end: ?[]const u8 = null,
    in_test: bool = false,
    test_depth: i64 = 0,
    pending_rust_cfg: bool = false,
    pending_zig_test: bool = false,
};

const ComplexityScanState = struct {
    active_block_comment_end: ?[]const u8 = null,
};

const ComplexityTally = struct {
    decisions: u64 = 0,
    functions: u64 = 0,
};

const LineAnalysis = enum { blank, comment, code, symbol };

const rust_cfg_test_attr = "#[cfg(test)]";

/// Sentinel for "no such offset".
const none = std.math.maxInt(usize);

// ---------- block scanner ----------
//
// Files are classified 64 bytes at a time. One vector pass turns a block into
// bitmasks (newline, non-whitespace, identifier byte, braces); lines are then
// cut out of the newline mask, and "is it blank", "where does the text start",
// and "does it contain an identifier byte" fall out of a few bit operations
// per line instead of a byte loop per line.

const block_len = 64;
const BlockMask = std.meta.Int(.unsigned, block_len);
const BlockShift = std.math.Log2Int(BlockMask);
const BlockVec = @Vector(block_len, u8);

const BlockMasks = struct {
    newline: BlockMask,
    non_ws: BlockMask,
    code: BlockMask,
    open: BlockMask = 0,
    close: BlockMask = 0,
};

inline fn eqMask(v: BlockVec, comptime byte: u8) @Vector(block_len, u1) {
    return @intFromBool(v == @as(BlockVec, @splat(byte)));
}

inline fn classifyBlock(bytes: *const [block_len]u8, comptime braces: bool) BlockMasks {
    const v: BlockVec = bytes.*;
    const newline = eqMask(v, '\n');
    const ws = eqMask(v, ' ') | eqMask(v, '\t') | eqMask(v, '\r');
    const alpha = @intFromBool((v | @as(BlockVec, @splat(0x20))) -% @as(BlockVec, @splat('a')) < @as(BlockVec, @splat(26)));
    const digit = @intFromBool(v -% @as(BlockVec, @splat('0')) < @as(BlockVec, @splat(10)));
    const high = @intFromBool(v >= @as(BlockVec, @splat(0x80)));
    const code = alpha | digit | high | eqMask(v, '_');

    var masks = BlockMasks{
        .newline = @bitCast(newline),
        .non_ws = ~@as(BlockMask, @bitCast(ws | newline)),
        .code = @bitCast(code),
    };
    if (braces) {
        masks.open = @bitCast(eqMask(v, '{'));
        masks.close = @bitCast(eqMask(v, '}'));
    }
    return masks;
}

/// What the block masks say about the line currently being assembled.
const LineFacts = struct {
    /// Offset of the first non-whitespace byte, or `none` for a blank line.
    first: usize = none,
    has_code: bool = false,
    /// Opening minus closing braces.
    brace_delta: i64 = 0,

    inline fn add(self: *LineFacts, masks: BlockMasks, segment: BlockMask, base: usize, comptime braces: bool) void {
        const non_ws = masks.non_ws & segment;
        if (self.first == none and non_ws != 0) self.first = base + @ctz(non_ws);
        self.has_code = self.has_code or (masks.code & segment) != 0;
        if (braces) {
            self.brace_delta += @as(i64, @popCount(masks.open & segment)) - @as(i64, @popCount(masks.close & segment));
        }
    }
};

fn scanContent(
    comptime Sink: type,
    sink: *Sink,
    content: []const u8,
    force_test: bool,
    lang: *const Plugin,
    opts: CountOptions,
) ComplexityTally {
    // A file that is test code as a whole needs no inline test tracking.
    const mode: InlineTestMode = if (force_test) .none else lang.inline_test_mode;
    const with_complexity = opts.count_complexity and lang.scan.complexity;
    switch (mode) {
        inline else => |comptime_mode| switch (with_complexity) {
            inline else => |comptime_complexity| {
                var scanner = Scanner(comptime_mode, comptime_complexity, Sink).init(sink, content, force_test, lang, opts);
                scanner.run();
                return scanner.complexity;
            },
        },
    }
}

fn Scanner(comptime mode: InlineTestMode, comptime with_complexity: bool, comptime Sink: type) type {
    return struct {
        sink: *Sink,
        content: []const u8,
        force_test: bool,
        lang: *const Plugin,
        opts: CountOptions,
        state: CountState = .{},
        complexity_state: ComplexityScanState = .{},
        complexity: ComplexityTally = .{},
        /// Offset of the next opener of each block-comment style. Searching
        /// the whole file once replaces a substring search on every line.
        next_block_start: [max_block_comments]usize = @splat(none),
        next_cfg_test: usize = none,

        const Self = @This();
        const braces = mode == .rust_cfg_mod;

        fn init(sink: *Sink, content: []const u8, force_test: bool, lang: *const Plugin, opts: CountOptions) Self {
            var self = Self{ .sink = sink, .content = content, .force_test = force_test, .lang = lang, .opts = opts };
            for (lang.block_comments, 0..) |block, i| self.next_block_start[i] = findFrom(content, 0, block.start);
            if (mode == .rust_cfg_mod) self.next_cfg_test = findFrom(content, 0, rust_cfg_test_attr);
            return self;
        }

        fn run(self: *Self) void {
            const content = self.content;
            var line_start: usize = 0;
            var facts = LineFacts{};

            var base: usize = 0;
            while (base < content.len) : (base += block_len) {
                const remaining = content.len - base;
                var tail: [block_len]u8 = undefined;
                var valid = ~@as(BlockMask, 0);
                const bytes: *const [block_len]u8 = if (remaining >= block_len) content[base..][0..block_len] else partial: {
                    @memset(&tail, ' ');
                    @memcpy(tail[0..remaining], content[base..]);
                    valid = (@as(BlockMask, 1) << @as(BlockShift, @intCast(remaining))) - 1;
                    break :partial &tail;
                };

                const masks = classifyBlock(bytes, braces);
                var newlines = masks.newline & valid;
                // Bits of this block that belong to the line still being assembled.
                var pending = valid;
                while (newlines != 0) : (newlines &= newlines - 1) {
                    const bit: BlockShift = @intCast(@ctz(newlines));
                    const below = (@as(BlockMask, 1) << bit) - 1;
                    facts.add(masks, pending & below, base, braces);
                    self.finishLine(line_start, base + bit, facts);
                    line_start = base + bit + 1;
                    facts = .{};
                    pending &= ~((below << 1) | 1);
                }
                facts.add(masks, pending, base, braces);
            }

            // Like a split on '\n', the text after the last newline is a line
            // even when it is empty.
            self.finishLine(line_start, content.len, facts);
        }

        /// True when `needle` occurs in the line `[start, end)`. `cursor` is
        /// the next occurrence at or after the last line it was checked for.
        inline fn lineContains(self: *Self, cursor: *usize, needle: []const u8, start: usize, end: usize) bool {
            if (cursor.* < start) cursor.* = findFrom(self.content, start, needle);
            return cursor.* < end;
        }

        fn finishLine(self: *Self, start: usize, newline: usize, facts: LineFacts) void {
            const content = self.content;
            const lang = self.lang;
            const state = &self.state;

            var end = newline;
            if (end > start and content[end - 1] == '\r') end -= 1;
            const line = content[start..end];
            const first = facts.first;

            if (with_complexity and first != none) {
                scanLineComplexity(line, first - start, lang, &self.complexity_state, &self.complexity);
            }

            switch (mode) {
                .none => {},
                .rust_cfg_mod => {
                    if (self.lineContains(&self.next_cfg_test, rust_cfg_test_attr, start, end)) {
                        state.pending_rust_cfg = true;
                    }
                    if (state.pending_rust_cfg and containsTestModDecl(line)) {
                        state.in_test = true;
                        state.pending_rust_cfg = false;
                    }
                    if (state.in_test) state.test_depth += facts.brace_delta;
                    if (state.pending_rust_cfg and !isCfgContinuation(line)) {
                        state.pending_rust_cfg = false;
                    }
                },
                .zig_test_block => {
                    if (!state.in_test and first != none and content[first] == 't' and startsWithZigTestDecl(line)) {
                        state.in_test = true;
                        state.pending_zig_test = true;
                    }
                    if (state.in_test) updateZigTestDepthFromLine(line, state);
                },
            }

            var has_block_start = false;
            for (lang.block_comments, 0..) |block, i| {
                if (self.lineContains(&self.next_block_start[i], block.start, start, end)) has_block_start = true;
            }

            const analysis: LineAnalysis = if (state.active_block_comment_end != null or has_block_start)
                analyzeBlockLine(line, lang, state)
            else if (first == none)
                .blank
            else if (lang.scan.class[content[first]] & cls_line != 0 and startsLineComment(content[first..end], lang))
                .comment
            else if (facts.has_code)
                .code
            else
                .symbol;

            const opts = self.opts;
            const in_test = self.force_test or state.in_test;
            const kind: LineKind = switch (analysis) {
                .blank => if (opts.show_blanks) .blank else .skipped,
                .comment => if (opts.show_comments) .comment else .skipped,
                .symbol => if (!opts.count_symbol_only) .skipped else if (in_test) .test_line else .code,
                .code => if (in_test) .test_line else .code,
            };
            self.sink.add(kind);

            switch (mode) {
                .none => {},
                .rust_cfg_mod => {
                    if (state.in_test and state.test_depth <= 0) {
                        state.in_test = false;
                        state.test_depth = 0;
                    }
                },
                .zig_test_block => {
                    if (state.in_test and !state.pending_zig_test and state.test_depth <= 0) {
                        state.in_test = false;
                        state.test_depth = 0;
                    }
                },
            }
        }
    };
}

/// Classifies a line that touches a block comment: one that starts inside a
/// comment, or contains a block-comment opener.
fn analyzeBlockLine(line: []const u8, lang: *const Plugin, state: *CountState) LineAnalysis {
    const class = &lang.scan.class;
    var i: usize = 0;
    var saw_comment = false;
    var has_non_ws = false;
    var has_code = false;

    while (i < line.len) {
        if (state.active_block_comment_end) |end| {
            saw_comment = true;
            const close = find(line[i..], end) orelse break;
            i += close + end.len;
            state.active_block_comment_end = null;
            continue;
        }

        const cls = class[line[i]];
        if (cls & cls_ws != 0) {
            i += 1;
            continue;
        }

        switch (matchCommentStart(line[i..], cls, lang)) {
            .none => {},
            .line => {
                saw_comment = true;
                break;
            },
            .block => |block| {
                saw_comment = true;
                i += block.start.len;
                const close = find(line[i..], block.end) orelse {
                    state.active_block_comment_end = block.end;
                    break;
                };
                i += close + block.end.len;
                continue;
            },
        }

        has_non_ws = true;
        if (cls & cls_code != 0) has_code = true;
        i += 1;
    }

    if (!has_non_ws) return if (saw_comment) .comment else .blank;
    return if (has_code) .code else .symbol;
}

fn startsLineComment(text: []const u8, lang: *const Plugin) bool {
    for (lang.line_comment_prefixes) |prefix| {
        if (std.mem.startsWith(u8, text, prefix)) return true;
    }
    return false;
}

const CommentStart = union(enum) {
    none,
    line,
    block: BlockComment,
};

/// The comment that starts at the beginning of `text`, whose first byte has
/// class `cls`. When a block opener extends a line-comment prefix, as Lua's
/// `--[[` extends `--`, the longer delimiter wins.
fn matchCommentStart(text: []const u8, cls: u8, lang: *const Plugin) CommentStart {
    var line_len: ?usize = null;
    if (cls & cls_line != 0) {
        for (lang.line_comment_prefixes) |prefix| {
            if (!std.mem.startsWith(u8, text, prefix)) continue;
            if (line_len == null or prefix.len > line_len.?) line_len = prefix.len;
        }
    }
    if (cls & cls_block != 0) {
        if (matchBlockComment(text, lang)) |block| {
            if (line_len == null or block.start.len > line_len.?) return .{ .block = block };
        }
    }
    return if (line_len != null) .line else .none;
}

/// Longest block-comment opener that `text` starts with.
fn matchBlockComment(text: []const u8, lang: *const Plugin) ?BlockComment {
    var best: ?BlockComment = null;
    for (lang.block_comments) |block| {
        if (!std.mem.startsWith(u8, text, block.start)) continue;
        if (best == null or block.start.len > best.?.start.len) best = block;
    }
    return best;
}

// ---------- substring search ----------

const search_len = std.simd.suggestVectorLength(u8) orelse 16;
const SearchVec = @Vector(search_len, u8);
const SearchMask = std.meta.Int(.unsigned, search_len);

/// Offset of the first `needle` in `haystack` at or after `from`, or `none`.
///
/// Compares the needle's first and last byte against a whole vector of
/// candidate positions at once and only then checks the bytes in between.
/// `std.mem.indexOf` instead tests the short needles used here one position at
/// a time.
fn findFrom(haystack: []const u8, from: usize, needle: []const u8) usize {
    std.debug.assert(needle.len > 0);
    if (needle.len > haystack.len) return none;

    const last = needle.len - 1;
    const first_byte: SearchVec = @splat(needle[0]);
    const last_byte: SearchVec = @splat(needle[last]);

    var i = from;
    while (i + last + search_len <= haystack.len) : (i += search_len) {
        const head: SearchVec = haystack[i..][0..search_len].*;
        const tail: SearchVec = haystack[i + last ..][0..search_len].*;
        var candidates: SearchMask = @bitCast(@intFromBool(head == first_byte) & @intFromBool(tail == last_byte));
        while (candidates != 0) : (candidates &= candidates - 1) {
            const at = i + @ctz(candidates);
            if (last < 2 or std.mem.eql(u8, haystack[at + 1 .. at + last], needle[1..last])) return at;
        }
    }

    const stop = haystack.len - needle.len;
    while (i <= stop) : (i += 1) {
        if (haystack[i] == needle[0] and std.mem.eql(u8, haystack[i + 1 ..][0..last], needle[1..])) return i;
    }
    return none;
}

fn find(haystack: []const u8, needle: []const u8) ?usize {
    const at = findFrom(haystack, 0, needle);
    return if (at == none) null else at;
}

// ---------- complexity ----------

fn complexityEnabled(spec: Complexity) bool {
    return spec.branch_keywords.len > 0 or
        spec.branch_operators.len > 0 or
        spec.fn_keywords.len > 0 or
        spec.fn_operators.len > 0 or
        spec.fn_c_like;
}

/// Counts branch and function tokens in the code of one line, in a single
/// pass: identifiers are looked up in the plugin's keyword table and operators
/// are matched where they start. Comments split the line into code segments;
/// the C-like function heuristic is applied to each segment.
///
/// The first `skip` bytes of `line` must be whitespace.
fn scanLineComplexity(
    line: []const u8,
    skip: usize,
    lang: *const Plugin,
    state: *ComplexityScanState,
    total: *ComplexityTally,
) void {
    const table = &lang.scan;
    var i: usize = skip;
    var segment_start: usize = 0;
    var hits = ComplexityTally{};

    if (state.active_block_comment_end) |end| {
        const close = find(line, end) orelse return;
        i = close + end.len;
        segment_start = i;
        state.active_block_comment_end = null;
    }

    scan: while (i < line.len) {
        const c = line[i];
        const cls = table.class[c];
        if (cls & cls_complexity == 0) {
            i += 1;
            continue;
        }

        switch (matchCommentStart(line[i..], cls, lang)) {
            .none => {},
            .line => {
                flushComplexitySegment(line[segment_start..i], lang, &hits, total);
                return;
            },
            .block => |block| {
                flushComplexitySegment(line[segment_start..i], lang, &hits, total);
                i += block.start.len;
                const close = find(line[i..], block.end) orelse {
                    state.active_block_comment_end = block.end;
                    return;
                };
                i += close + block.end.len;
                segment_start = i;
                continue;
            },
        }

        if (cls & cls_code != 0) {
            var token_end = i + 1;
            while (token_end < line.len and table.class[line[token_end]] & cls_code != 0) token_end += 1;
            if (cls & cls_keyword != 0) addKeywordHits(table, line[i..token_end], &hits);
            i = token_end;
            continue;
        }

        if (cls & cls_operator != 0 and i + 1 < line.len) {
            for (table.operators) |operator| {
                if (operator.text[0] != c or operator.text[1] != line[i + 1]) continue;
                hits.decisions += operator.decisions;
                hits.functions += operator.functions;
                i += operator_len;
                continue :scan;
            }
        }

        i += 1;
    }

    flushComplexitySegment(line[segment_start..], lang, &hits, total);
}

fn addKeywordHits(table: *const ScanTable, token: []const u8, hits: *ComplexityTally) void {
    if (token.len >= 64 or (table.keyword_lens >> @intCast(token.len)) & 1 == 0) return;
    for (table.keywords) |keyword| {
        if (!std.mem.eql(u8, keyword.word, token)) continue;
        hits.decisions += keyword.decisions;
        hits.functions += keyword.functions;
        return;
    }
}

fn flushComplexitySegment(
    segment: []const u8,
    lang: *const Plugin,
    hits: *ComplexityTally,
    total: *ComplexityTally,
) void {
    total.decisions += hits.decisions;
    total.functions += hits.functions;
    if (lang.complexity.fn_c_like and hits.functions == 0 and looksLikeCLikeFnDef(segment)) {
        total.functions += 1;
    }
    hits.* = .{};
}

fn looksLikeCLikeFnDef(text: []const u8) bool {
    // Cheapest and most selective checks first: most lines have no '{'.
    const first_brace = std.mem.indexOfScalar(u8, text, '{') orelse return false;
    const first_paren = std.mem.indexOfScalar(u8, text[0..first_brace], '(') orelse return false;
    if (std.mem.indexOfScalar(u8, text[first_paren..first_brace], ')') == null) return false;
    if (std.mem.indexOfScalar(u8, text[0..first_paren], '=') != null) return false;
    if (std.mem.indexOfScalar(u8, text[0..first_brace], ';') != null) return false;

    const trimmed = std.mem.trimStart(u8, text, " \t\r");
    if (trimmed[0] == '#' or trimmed[0] == '@') return false;
    if (startsWithAnyControlKeyword(trimmed)) return false;
    if (find(trimmed, "=>") != null) return false;

    return true;
}

fn startsWithAnyControlKeyword(trimmed: []const u8) bool {
    const controls = [_][]const u8{
        "if",    "else",      "for",      "while", "switch", "catch",
        "case",  "do",        "return",   "guard", "match",  "try",
        "await", "defer",     "using",    "class", "struct", "enum",
        "union", "interface", "protocol",
    };
    for (controls) |kw| {
        if (startsWithWord(trimmed, kw)) return true;
    }
    return false;
}

fn startsWithWord(text: []const u8, word: []const u8) bool {
    if (!std.mem.startsWith(u8, text, word)) return false;
    return text.len == word.len or !isCodeByte(text[word.len]);
}

fn isCodeByte(c: u8) bool {
    return c >= 128 or std.ascii.isAlphanumeric(c) or c == '_';
}

// ---------- inline test tracking ----------

fn startsWithZigTestDecl(line: []const u8) bool {
    const trimmed = std.mem.trimStart(u8, line, " \t\r");
    if (!std.mem.startsWith(u8, trimmed, "test")) return false;
    if (trimmed.len == 4) return true;
    const next = trimmed[4];
    return isWhitespaceByte(next) or next == '{';
}

fn updateZigTestDepthFromLine(line: []const u8, state: *CountState) void {
    const trimmed = std.mem.trimStart(u8, line, " \t\r");
    if (std.mem.startsWith(u8, trimmed, "\\\\")) return;

    var in_string = false;
    var in_char = false;
    var escaped = false;

    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        const c = line[i];
        if (in_string or in_char) {
            if (escaped) {
                escaped = false;
                continue;
            }
            if (c == '\\') {
                escaped = true;
                continue;
            }
            if (in_string and c == '"') {
                in_string = false;
            } else if (in_char and c == '\'') {
                in_char = false;
            }
            continue;
        }

        if (c == '/' and i + 1 < line.len and line[i + 1] == '/') break;
        if (c == '"') {
            in_string = true;
            continue;
        }
        if (c == '\'') {
            in_char = true;
            continue;
        }
        if (c == '{') {
            state.test_depth += 1;
            state.pending_zig_test = false;
        } else if (c == '}') {
            state.test_depth -= 1;
        }
    }
}

fn isCfgContinuation(line: []const u8) bool {
    const trimmed = std.mem.trimStart(u8, line, " \t\r");
    if (trimmed.len == 0) return true;
    if (std.mem.startsWith(u8, trimmed, "#[")) return true;
    if (std.mem.startsWith(u8, trimmed, "mod")) {
        if (trimmed.len == 3) return true;
        if (isWhitespaceByte(trimmed[3])) return true;
    }
    return false;
}

fn containsTestModDecl(line: []const u8) bool {
    var i: usize = 0;
    while (i + 3 <= line.len) : (i += 1) {
        if (i > 0) {
            const prev = line[i - 1];
            if (!isWhitespaceByte(prev)) continue;
        }
        if (line[i] != 'm' or line[i + 1] != 'o' or line[i + 2] != 'd') continue;
        var j = i + 3;
        if (j >= line.len) return false;
        if (!isWhitespaceByte(line[j])) continue;
        while (j < line.len and isWhitespaceByte(line[j])) : (j += 1) {}
        if (j >= line.len) return false;
        const first = line[j];
        if (!(first == '_' or std.ascii.isAlphabetic(first))) continue;
        j += 1;
        while (j < line.len) : (j += 1) {
            const c = line[j];
            if (!(c == '_' or std.ascii.isAlphanumeric(c))) break;
        }
        while (j < line.len and isWhitespaceByte(line[j])) : (j += 1) {}
        if (j < line.len and line[j] == '{') return true;
    }
    return false;
}

fn isWhitespaceByte(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r';
}

fn hasExt(list: []const []const u8, ext: []const u8) bool {
    for (list) |candidate| {
        if (asciiEqlIgnoreCase(candidate, ext)) return true;
    }
    return false;
}

fn asciiEqlIgnoreCase(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

fn asciiStartsWithIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    return haystack.len >= needle.len and asciiEqlIgnoreCase(haystack[0..needle.len], needle);
}

fn asciiEndsWithIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    return haystack.len >= needle.len and asciiEqlIgnoreCase(haystack[haystack.len - needle.len ..], needle);
}

test "resolve - audited defaults attach plugins" {
    try std.testing.expect(resolve("js") != null);
    try std.testing.expect(resolve("rs") != null);
    try std.testing.expect(resolve("clj") != null);
    try std.testing.expect(resolve("html") != null);
    try std.testing.expect(std.mem.eql(u8, resolve("rb").?.name, "ruby"));
    try std.testing.expect(std.mem.eql(u8, resolve("brs").?.name, "basic"));
}

test "Markdown counts nonblank lines as comments even inside test directories" {
    const src = "# Heading\r\n \t\r\n```zig\nfn example() void {}\n```";
    const plugin = resolve("MD");
    const counts = countFile(src, true, plugin, .{ .show_blanks = true, .count_complexity = true });
    try std.testing.expectEqual(LineCount{
        .test_count = 0,
        .comment_count = 4,
        .blank_count = 1,
        .code_count = 0,
    }, counts);

    const kinds = try classifyFileLines(std.testing.allocator, src, true, plugin, .{ .show_comments = false, .show_blanks = true });
    defer std.testing.allocator.free(kinds);
    try std.testing.expectEqualSlices(LineKind, &.{ .skipped, .blank, .skipped, .skipped, .skipped }, kinds);
}

test "isTestPath - jvm suffix plugin" {
    try std.testing.expect(isTestPath("src/FooIT.scala", resolve("scala")));
    try std.testing.expect(!isTestPath("src/FooIT.py", resolve("py")));
}

test "isTestPath - spec marks tests only for spec-style test frameworks" {
    const tla = resolve("tla");
    try std.testing.expect(!isTestPath("spec/formal/Acceptance.tla", tla));
    try std.testing.expect(!isTestPath("specs/Raft.tla", tla));
    try std.testing.expect(!isTestPath("formal/Raft_spec.tla", tla));
    try std.testing.expect(!isTestPath("formal/Raft.spec.tla", tla));
    try std.testing.expect(isTestPath("tests/Raft.tla", tla));
    try std.testing.expect(isTestPath("formal/Raft.test.tla", tla));
    try std.testing.expect(!isTestPath("spec/formal/Raft.mutant.cfg", resolve("cfg")));
    try std.testing.expect(!isTestPath("spec/contracts/api.yaml", resolve("yaml")));
    try std.testing.expect(!isTestPath("api/openapi.spec.yaml", resolve("yaml")));
    try std.testing.expect(!isTestPath("spec/kernel/LIFECYCLE.md", resolve("md")));
    try std.testing.expect(!isTestPath("spec/proto/kernel.rs", resolve("rs")));
    // Other test markers still apply to every language.
    try std.testing.expect(isTestPath("spec/fixtures/user.json", resolve("json")));
    try std.testing.expect(isTestPath("spec/formal/tests/Raft.cfg", resolve("cfg")));
    // Spec-style frameworks keep the convention.
    try std.testing.expect(isTestPath("spec/models/user_spec.rb", resolve("rb")));
    try std.testing.expect(isTestPath("spec/support/helpers.rb", resolve("rb")));
    try std.testing.expect(isTestPath("src/app.spec.ts", resolve("ts")));
    try std.testing.expect(isTestPath("spec/parser_spec.lua", resolve("lua")));
    try std.testing.expect(isTestPath("specs/Widget.SPEC.JS", resolve("js")));
}

test "countFile - TLA+ comments" {
    const src =
        \\---- MODULE Raft ----
        \\EXTENDS Naturals \* trailing note
        \\\* line comment
        \\(* block
        \\   comment *)
        \\Init == x = 0
        \\====
    ;
    const counts = countFile(src, false, resolve("tla"), .{});
    try std.testing.expectEqual(@as(u64, 3), counts.comment_count);
    try std.testing.expectEqual(@as(u64, 3), counts.code_count);
    try std.testing.expectEqual(@as(u64, 0), counts.test_count);
}

test "countFile - Lean comments and complexity" {
    const src =
        \\/-! Module docs
        \\   continue here -/
        \\import Mathlib -- trailing note
        \\-- line comment
        \\/-- Doc comment. -/
        \\def fact : Nat → Nat
        \\  | 0 => 1
        \\  | n + 1 => if n > 2 && true then (n + 1) * fact n else 1
        \\theorem fact_pos (n : Nat) : 0 < fact n := by
        \\  induction n <;> simp [fact]
    ;
    const counts = countFile(src, false, resolve("lean"), .{ .count_complexity = true });
    try std.testing.expectEqual(@as(u64, 4), counts.comment_count);
    try std.testing.expectEqual(@as(u64, 6), counts.code_count);
    try std.testing.expectEqual(@as(u64, 2), counts.functions);
    try std.testing.expectEqual(@as(u64, 2), counts.decisions);

    const lean = resolve("LEAN").?;
    try std.testing.expect(std.mem.eql(u8, lean.name, "lean"));
    try std.testing.expect(!isTestPath("spec/Raft.lean", lean));
    try std.testing.expect(isTestPath("tests/lean/run/simp.lean", lean));
}

test "family - groups by language or field, case-insensitively" {
    try std.testing.expectEqualStrings("web", family("TSX"));
    try std.testing.expectEqualStrings("web", family("css"));
    try std.testing.expectEqualStrings("python", family("ipynb"));
    try std.testing.expectEqualStrings("formal", family("lean"));
    try std.testing.expectEqualStrings("formal", family("tla"));
    try std.testing.expectEqualStrings("docs", family("md"));
    try std.testing.expectEqualStrings("functional", family("app.src"));
    try std.testing.expectEqualStrings("other", family("brs"));
    for (families, 0..) |a, i| {
        for (a.exts) |ext| {
            for (families[i + 1 ..]) |b| {
                for (b.exts) |other| try std.testing.expect(!std.ascii.eqlIgnoreCase(ext, other));
            }
        }
    }
}

test "isTestPath - zig exact test basenames" {
    try std.testing.expect(isTestPath("test.zig", resolve("zig")));
    try std.testing.expect(isTestPath("src/tests.zig", resolve("zig")));
    try std.testing.expect(!isTestPath("src/contest.zig", resolve("zig")));
}

test "countFile - js block comments without semicolon splitting" {
    const src =
        \\/* header */
        \\const a = 1; const b = 2;
        \\const c = 3;
    ;
    const result = countFile(src, false, resolve("js"), .{});
    try std.testing.expectEqual(@as(u64, 1), result.comment_count);
    try std.testing.expectEqual(@as(u64, 2), result.code_count);
}

test "countFile - block comment state survives inline openings" {
    const src =
        \\const a = 1; /* begin
        \\still comment
        \\*/
        \\const b = 2;
    ;
    const result = countFile(src, false, resolve("js"), .{});
    try std.testing.expectEqual(@as(u64, 2), result.code_count);
    try std.testing.expectEqual(@as(u64, 2), result.comment_count);
}

test "countFile - html comments" {
    const src =
        \\<!-- note -->
        \\<div></div>
    ;
    const result = countFile(src, false, resolve("html"), .{});
    try std.testing.expectEqual(@as(u64, 1), result.comment_count);
    try std.testing.expectEqual(@as(u64, 1), result.code_count);
}

test "countFile - clojure reader macro is code" {
    const src = "#?(:clj foo :cljs bar)\n";
    const result = countFile(src, false, resolve("clj"), .{});
    try std.testing.expectEqual(@as(u64, 0), result.comment_count);
    try std.testing.expectEqual(@as(u64, 1), result.code_count);
}

test "countFile - c semicolons do not split physical lines" {
    const src = "for (i = 0; i < n; i++) foo();\n";
    const result = countFile(src, false, resolve("c"), .{});
    try std.testing.expectEqual(@as(u64, 1), result.code_count);
}

test "countFile - complexity counts functions and decisions" {
    const src =
        \\fn alpha(a: bool, b: bool) void {
        \\    if (a and b) return;
        \\}
        \\// fn ignored() void { if (false) {} }
        \\fn beta() void {}
    ;
    const result = countFile(src, false, resolve("zig"), .{ .count_complexity = true });
    try std.testing.expectEqual(@as(u64, 2), result.functions);
    try std.testing.expectEqual(@as(u64, 2), result.decisions);
}

test "countFile - complexity skips block comments and detects c-like functions" {
    const src =
        \\int main(void) {
        \\    /* if ignored */
        \\    if (ready && ok) return 1;
        \\}
        \\if (not_a_function) {
        \\}
    ;
    const result = countFile(src, false, resolve("c"), .{ .count_complexity = true });
    try std.testing.expectEqual(@as(u64, 1), result.functions);
    try std.testing.expectEqual(@as(u64, 3), result.decisions);
}

test "countFile - rust cfg test plugin" {
    const src =
        \\fn real() { 1 }
        \\
        \\#[cfg(test)]
        \\mod tests {
        \\    fn t1() {}
        \\    fn t2() {}
        \\}
        \\
        \\fn more() { 2 }
    ;
    const result = countFile(src, false, resolve("rs"), .{});
    try std.testing.expect(result.code_count >= 2);
    try std.testing.expect(result.test_count >= 2);
}

test "countFile - zig inline test blocks" {
    const src =
        \\const std = @import("std");
        \\
        \\pub fn add(a: u8, b: u8) u8 {
        \\    return a + b;
        \\}
        \\
        \\test "add works" {
        \\    try std.testing.expectEqual(@as(u8, 3), add(1, 2));
        \\}
        \\
        \\pub fn more() void {}
    ;
    const result = countFile(src, false, resolve("zig"), .{});
    try std.testing.expectEqual(@as(u64, 4), result.code_count);
    try std.testing.expectEqual(@as(u64, 2), result.test_count);
}

test "countFile - zig test block brace tracking ignores strings and comments" {
    const src =
        \\fn real() void {}
        \\
        \\test "brace } in name" // comment {
        \\{
        \\    try std.testing.expect(true);
        \\}
        \\
        \\fn after() void {}
    ;
    const result = countFile(src, false, resolve("zig"), .{});
    try std.testing.expectEqual(@as(u64, 2), result.code_count);
    try std.testing.expectEqual(@as(u64, 2), result.test_count);
}

test "countFile - block opener that extends a line-comment prefix starts a block" {
    const cases = [_]struct { ext: []const u8, src: []const u8 }{
        .{ .ext = "lua", .src = "--[[ header\nstill comment\n]]\nlocal x = 1 -- trailing\n-- line" },
        .{ .ext = "jl", .src = "#= header\nstill comment\n=#\nx = 1 # trailing\n# line" },
        .{ .ext = "hbs", .src = "{{!-- header\nstill comment\n--}}\n<p>{{x}}</p>\n{{! line }}" },
        .{ .ext = "ly", .src = "%{ header\nstill comment\n%}\nc4 d e f % trailing\n% line" },
    };
    for (cases) |case| {
        const result = countFile(case.src, false, resolve(case.ext), .{});
        try std.testing.expectEqual(@as(u64, 4), result.comment_count);
        try std.testing.expectEqual(@as(u64, 1), result.code_count);
    }
}

test "countFile - complexity skips a block comment that extends a line-comment prefix" {
    const src =
        \\--[[ if hidden then
        \\function hidden() end ]]
        \\function shown() if x then end end
    ;
    const result = countFile(src, false, resolve("lua"), .{ .count_complexity = true });
    try std.testing.expectEqual(@as(u64, 1), result.functions);
    try std.testing.expectEqual(@as(u64, 1), result.decisions);
}

test "countFile matches classifyFileLines line by line" {
    const src = "fn a() {}\r\n\r\n/* c\n   d */ x();\n}\n// e\n#[cfg(test)]\nmod t {\n    fn b() {}\n}\n" ++
        "0123456789012345678901234567890123456789012345678901234567890123\n" ++ ("    \t\n" ** 20) ++ "tail";
    const opts = CountOptions{ .show_blanks = true, .count_symbol_only = true };
    const counts = countFile(src, false, resolve("rs"), opts);
    const kinds = try classifyFileLines(std.testing.allocator, src, false, resolve("rs"), opts);
    defer std.testing.allocator.free(kinds);

    var tally = [_]u64{0} ** @typeInfo(LineKind).@"enum".fields.len;
    for (kinds) |kind| tally[@intFromEnum(kind)] += 1;
    try std.testing.expectEqual(counts.code_count, tally[@intFromEnum(LineKind.code)]);
    try std.testing.expectEqual(counts.test_count, tally[@intFromEnum(LineKind.test_line)]);
    try std.testing.expectEqual(counts.comment_count, tally[@intFromEnum(LineKind.comment)]);
    try std.testing.expectEqual(counts.blank_count, tally[@intFromEnum(LineKind.blank)]);
    try std.testing.expectEqualSlices(LineKind, &.{ .code, .blank, .comment, .code, .code, .comment, .code, .test_line, .test_line, .test_line, .code }, kinds[0..11]);
    try std.testing.expectEqual(LineKind.code, kinds[kinds.len - 1]);
}

test "findFrom - finds short and long needles at every offset" {
    var buf: [200]u8 = undefined;
    for ([_][]const u8{ "/", "/*", "<!--", "#[cfg(test)]" }) |needle| {
        var at: usize = 0;
        while (at + needle.len <= buf.len) : (at += 1) {
            @memset(&buf, '#');
            @memcpy(buf[at..][0..needle.len], needle);
            const expected = std.mem.indexOf(u8, &buf, needle).?;
            try std.testing.expectEqual(expected, findFrom(&buf, 0, needle));
            if (at > 0 and needle[0] != '#') try std.testing.expectEqual(at, findFrom(&buf, at, needle));
        }
        @memset(&buf, 'x');
        try std.testing.expectEqual(none, findFrom(&buf, 0, needle));
    }
}
