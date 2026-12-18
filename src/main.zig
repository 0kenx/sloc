const std = @import("std");
const build_options = @import("build_options");
const lang_plugins = @import("lang_plugins.zig");

const default_exts = [_][]const u8{
    "c",       "cpp",        "h",     "hpp",  "cmake",    "mk",     "bzl",      "py",
    "ipynb",   "js",         "jsx",   "ts",   "svelte",   "css",    "htm",      "html",
    "htmx",    "xhtml",      "go",    "java", "hs",       "fut",    "sol",      "move",
    "mo",      "rs",         "zig",   "sh",   "nix",      "tf",     "lua",      "yml",
    "json",    "proto",      "gql",   "sql",  "agda",     "asm",    "s",        "brs",
    "cc",      "cxx",        "hh",    "hxx",  "cs",       "clj",    "cljs",     "cljc",
    "coffee",  "litcoffee",  "iced",  "cr",   "scss",     "sass",   "less",     "styl",
    "dart",    "ex",         "exs",   "erl",  "hrl",      "fs",     "fsi",      "fsx",
    "f",       "for",        "f90",   "f95",  "f03",      "f08",    "groovy",   "gradle",
    "hbs",     "handlebars", "hx",    "hy",   "jade",     "jl",     "kt",       "kts",
    "tex",     "ly",         "ls",    "mjs",  "mochi",    "monkey", "mustache", "nim",
    "nims",    "m",          "mm",    "ml",   "mli",      "pl",     "pm",       "php",
    "prql",    "pug",        "r",     "rkt",  "rpy",      "rb",     "scala",    "nut",
    "svg",     "swift",      "tsx",   "vb",   "xml",      "yaml",   "vhd",      "vhdl",
    "v",       "vh",         "sv",    "svh",  "lagda",    "bs",     "csx",      "liticed",
    "stylus",  "escript",    "xrl",   "yrl",  "fsscript", "gvy",    "gy",       "gsh",
    "lhs",     "cjs",        "ily",   "lyi",  "mll",      "mly",    "t",        "pod",
    "phtml",   "php3",       "php4",  "php5", "phps",     "pyi",    "pyw",      "rktd",
    "rktl",    "rpym",       "rpymc", "sc",   "bas",      "cls",    "frm",      "shtml",
    "app.src", "tla",        "cfg",   "md",   "lean",
};

const FileCount = struct {
    path: []const u8,
    ext: []const u8,
    test_count: u64,
    comment_count: u64,
    blank_count: u64,
    code_count: u64,
    decisions: u64 = 0,
    functions: u64 = 0,

    fn total(self: FileCount) u64 {
        return self.test_count + self.comment_count + self.blank_count + self.code_count;
    }

    fn complexityTenths(self: FileCount) ?u64 {
        return complexityTenthsFor(self.decisions, self.functions);
    }
};

const Options = struct {
    add: std.ArrayList([]const u8) = .empty,
    exclude: std.ArrayList([]const u8) = .empty,
    only: std.ArrayList([]const u8) = .empty,
    descending: bool = false,
    summary: bool = false,
    split_tests: bool = true,
    show_comments: bool = true,
    show_blanks: bool = false,
    count_symbol_only: bool = false,
    line_authors: bool = false,
    churn: bool = false,
    show_complexity: bool = false,
    p99_complexity: bool = false,
    top_complexity: ?usize = null,
    complexity_langs: std.ArrayList([]const u8) = .empty,
    top_lines: ?usize = null,
    max_file_length: bool = false,
    files_over: ?u64 = null,
    length_tests: bool = true,
    length_comments: bool = true,
    type_groups: bool = true,
    version: bool = false,
    help: bool = false,
};

const CountOptions = lang_plugins.CountOptions;

const RenderOptions = struct {
    split_tests: bool = true,
    show_comments: bool = true,
    show_blanks: bool = false,
};

const ArgError = error{ MissingValue, InvalidValue, UnknownOption };
const default_top_n: usize = 5;

fn parseArgs(allocator: std.mem.Allocator, argv: []const []const u8, invalid_arg: *[]const u8) !Options {
    var opts = Options{};
    var i: usize = 1; // skip program name
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        errdefer invalid_arg.* = a;
        if (std.mem.eql(u8, a, "-h") or std.mem.eql(u8, a, "--help")) {
            opts.help = true;
        } else if (std.mem.eql(u8, a, "-d") or std.mem.eql(u8, a, "--descending")) {
            opts.descending = true;
        } else if (std.mem.eql(u8, a, "-s") or std.mem.eql(u8, a, "--summary")) {
            opts.summary = true;
        } else if (takeToggleFlag(a, "--split-tests", "--no-split-tests")) |v| {
            opts.split_tests = v;
        } else if (takeToggleFlag(a, "--comments", "--no-comments")) |v| {
            opts.show_comments = v;
        } else if (takeToggleFlag(a, "--blanks", "--no-blanks")) |v| {
            opts.show_blanks = v;
        } else if (takeToggleFlag(a, "--count-symbols", "--no-count-symbols")) |v| {
            opts.count_symbol_only = v;
        } else if (std.mem.eql(u8, a, "--line-authors")) {
            opts.line_authors = true;
        } else if (std.mem.eql(u8, a, "--churn")) {
            opts.churn = true;
        } else if (std.mem.eql(u8, a, "--complexity")) {
            opts.show_complexity = true;
        } else if (std.mem.eql(u8, a, "--p99-complexity")) {
            opts.p99_complexity = true;
        } else if (try takeOptionalCountArg(argv, &i, a, "--top-complexity")) |n| {
            opts.top_complexity = n;
            opts.show_complexity = true;
        } else if (try takeValueArg(argv, &i, a, null, "--complexity-lang")) |v| {
            const previous_len = opts.complexity_langs.items.len;
            try splitCommaAppend(allocator, &opts.complexity_langs, v);
            if (opts.complexity_langs.items.len == previous_len) return ArgError.InvalidValue;
        } else if (try takeOptionalCountArg(argv, &i, a, "--top-lines")) |n| {
            opts.top_lines = n;
        } else if (std.mem.eql(u8, a, "--max-file-length")) {
            opts.max_file_length = true;
        } else if (try takeValueArg(argv, &i, a, null, "--files-over")) |v| {
            opts.files_over = std.fmt.parseUnsigned(u64, v, 10) catch return ArgError.InvalidValue;
        } else if (takeToggleFlag(a, "--length-tests", "--no-length-tests")) |v| {
            opts.length_tests = v;
        } else if (takeToggleFlag(a, "--length-comments", "--no-length-comments")) |v| {
            opts.length_comments = v;
        } else if (takeToggleFlag(a, "--type-groups", "--no-type-groups")) |v| {
            opts.type_groups = v;
        } else if (std.mem.eql(u8, a, "--version")) {
            opts.version = true;
        } else if (try takeValueArg(argv, &i, a, "-a", "--add")) |v| {
            try opts.add.append(allocator, v);
        } else if (try takeValueArg(argv, &i, a, "-e", "--exclude")) |v| {
            try opts.exclude.append(allocator, v);
        } else if (try takeValueArg(argv, &i, a, "-o", "--only")) |v| {
            try opts.only.append(allocator, v);
        } else if (try takeShortFlagBundle(a, &opts)) {} else {
            return ArgError.UnknownOption;
        }
    }
    return opts;
}

fn takeValueArg(
    argv: []const []const u8,
    i: *usize,
    a: []const u8,
    short: ?[]const u8,
    long: []const u8,
) !?[]const u8 {
    if (std.mem.eql(u8, a, long) or (short != null and std.mem.eql(u8, a, short.?))) {
        if (i.* + 1 >= argv.len or std.mem.startsWith(u8, argv[i.* + 1], "-")) return ArgError.MissingValue;
        i.* += 1;
        return argv[i.*];
    }
    // --long=value
    if (std.mem.startsWith(u8, a, long) and a.len > long.len and a[long.len] == '=') {
        return a[long.len + 1 ..];
    }
    // -sVALUE
    if (short) |flag| {
        if (a.len > flag.len and std.mem.startsWith(u8, a, flag)) return a[flag.len..];
    }
    return null;
}

fn takeOptionalCountArg(
    argv: []const []const u8,
    i: *usize,
    a: []const u8,
    long: []const u8,
) !?usize {
    if (std.mem.eql(u8, a, long)) {
        if (i.* + 1 < argv.len and !std.mem.startsWith(u8, argv[i.* + 1], "-")) {
            i.* += 1;
            const n = try parsePositiveUsize(argv[i.*]);
            return n;
        }
        return default_top_n;
    }
    if (std.mem.startsWith(u8, a, long) and a.len > long.len and a[long.len] == '=') {
        const n = try parsePositiveUsize(a[long.len + 1 ..]);
        return n;
    }
    return null;
}

fn parsePositiveUsize(text: []const u8) !usize {
    if (text.len == 0) return ArgError.InvalidValue;
    const n = std.fmt.parseUnsigned(usize, text, 10) catch return ArgError.InvalidValue;
    if (n == 0) return ArgError.InvalidValue;
    return n;
}

fn takeToggleFlag(a: []const u8, positive: []const u8, negative: []const u8) ?bool {
    if (std.mem.eql(u8, a, positive)) return true;
    if (std.mem.eql(u8, a, negative)) return false;
    return null;
}

fn applyShortFlag(flag: u8, opts: *Options) !void {
    switch (flag) {
        'h' => opts.help = true,
        'd' => opts.descending = true,
        's' => opts.summary = true,
        'v', 'V' => opts.version = true,
        'n' => opts.split_tests = false,
        'c' => opts.show_comments = false,
        'b' => opts.show_blanks = true,
        'p' => opts.count_symbol_only = true,
        'l' => opts.line_authors = true,
        'r' => opts.churn = true,
        'x' => opts.show_complexity = true,
        else => return ArgError.UnknownOption,
    }
}

fn takeShortFlagBundle(a: []const u8, opts: *Options) !bool {
    if (a.len < 2 or a[0] != '-' or a[1] == '-') return false;
    if (a[1] == 'a' or a[1] == 'e' or a[1] == 'o') return false;

    for (a[1..]) |flag| try applyShortFlag(flag, opts);
    return true;
}

fn printHelp(w: *std.Io.Writer) !void {
    try w.print("sloc {s}\n\n", .{build_options.version});
    try w.writeAll(
        \\Usage: sloc [-a ext1,ext2] [-e ext1,ext2] [-o ext1,ext2] [-d] [-s] [-n] [-c] [-b] [-p] [-l] [-r] [-x]
        \\            [--split-tests|--no-split-tests] [--comments|--no-comments]
        \\            [--blanks|--no-blanks] [--count-symbols|--no-count-symbols]
        \\            [--line-authors] [--churn] [--complexity]
        \\            [--top-complexity[=N]] [--complexity-lang LANG[,LANG...]] [--p99-complexity]
        \\            [--top-lines[=N]] [--max-file-length] [--files-over N]
        \\            [--no-length-tests] [--no-length-comments] [--no-type-groups] [-v|-V] [-h]
        \\Count code, test, and comment lines by default. Blank lines and symbol-only
        \\lines are excluded unless enabled.
        \\
        \\Options:
        \\  -a, --add ext1,ext2     Include additional file extensions
        \\  -e, --exclude ext1,ext2 Exclude specified file extensions
        \\  -o, --only ext1,ext2    Include ONLY the specified extensions (overrides -a and -e)
        \\  -d, --descending        Display results in descending order by line count
        \\  -s, --summary           Skip the file tree or flat file list
        \\  -n, --no-split-tests    Merge test lines into the main code/lines column
        \\  -c, --no-comments       Exclude comment lines from counts and output
        \\  -b, --blanks            Show blank-line counts (default: off)
        \\  -p, --count-symbols     Count symbol-only lines as code/test (default: off)
        \\  -l, --line-authors      Use git blame to color summary bars by line author
        \\  -r, --churn             Use git log to show added/deleted churn by file type
        \\  -x, --complexity        Show average cyclomatic complexity per function
        \\      --top-complexity[=N] List top files by average complexity (default: 5)
        \\      --complexity-lang LANG[,LANG...]  Filter --top-complexity by language or extension
        \\      --p99-complexity     Show the 99th percentile of file CX/FN in the summary
        \\      --top-lines[=N]      List top files by total line count (default: 5)
        \\      --max-file-length   Show the longest file by counted lines
        \\      --files-over N      List files with more than N counted lines
        \\      --[no-]length-tests     Include test lines in file length reports (default: on)
        \\      --[no-]length-comments  Include counted comments in file length reports (default: on)
        \\      --[no-]type-groups  Group the file-type summary by language or field (default: on)
        \\      --split-tests       Show separate code and test columns (default: on)
        \\      --comments          Show comment-line counts (default: on)
        \\      --no-blanks         Exclude blank lines from counts and output
        \\      --no-count-symbols  Exclude symbol-only lines from counts
        \\  -v, -V, --version       Display version information
        \\  -h, --help              Display this help message
        \\                          Short flags can be combined, e.g. -ncblrx
        \\
        \\Test detection:
        \\  - Path patterns: tests/, test/, spec/, specs/, __tests__/, e2e/,
        \\    cypress/, playwright/, testing/, fixtures/
        \\  - Filename patterns: *_test.*, *_spec.*, *_tests.*, *.test.*, *.spec.*,
        \\    test_*.*, tests_*.*, *Test.{java,kt,scala,groovy}, *Tests.*,
        \\    *IT.*, *ITCase.*, conftest.py, Zig test.zig/tests.zig
        \\  - Rust inline: lines inside #[cfg(test)] mod ... { } blocks
        \\  - Zig inline: lines inside test ... { } blocks
        \\
        \\Default extensions:
    );
    try w.writeByte(' ');
    for (default_exts, 0..) |e, idx| {
        if (idx > 0) try w.writeByte(' ');
        try w.writeAll(e);
    }
    try w.writeByte('\n');
}

fn printVersion(w: *std.Io.Writer) !void {
    try w.print("sloc {s}\n", .{build_options.version});
}

fn splitCommaAppend(
    allocator: std.mem.Allocator,
    out: *std.ArrayList([]const u8),
    spec: []const u8,
) !void {
    var it = std.mem.splitScalar(u8, spec, ',');
    while (it.next()) |part| {
        const trimmed = std.mem.trim(u8, part, " \t");
        if (trimmed.len == 0) continue;
        const normalized = if (trimmed[0] == '.' and trimmed.len > 1) trimmed[1..] else trimmed;
        if (normalized.len == 0) continue;
        try out.append(allocator, normalized);
    }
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

fn basenameMatchesExt(base: []const u8, ext: []const u8) bool {
    if (ext.len == 0) return false;
    if (base.len <= ext.len + 1) return false;

    const dot = base.len - ext.len - 1;
    if (dot == 0 or base[dot] != '.') return false;

    return asciiEqlIgnoreCase(base[dot + 1 ..], ext);
}

const ExtMatcher = struct {
    exact: std.StringHashMap([]const u8),
    suffixes: std.ArrayList([]const u8),

    const max_indexed_len = 256;

    fn init(allocator: std.mem.Allocator, allowed: []const []const u8) !ExtMatcher {
        var matcher = ExtMatcher{
            .exact = std.StringHashMap([]const u8).init(allocator),
            .suffixes = .empty,
        };
        for (allowed) |ext| {
            if (ext.len > max_indexed_len or std.mem.indexOfScalar(u8, ext, '.') != null) {
                try matcher.suffixes.append(allocator, ext);
                continue;
            }
            const normalized = try allocator.dupe(u8, ext);
            _ = std.ascii.lowerString(normalized, normalized);
            const entry = try matcher.exact.getOrPut(normalized);
            if (!entry.found_existing) entry.value_ptr.* = ext;
        }
        return matcher;
    }

    fn match(self: *const ExtMatcher, path: []const u8) ?[]const u8 {
        const base = std.fs.path.basename(path);

        var best: ?[]const u8 = null;
        for (self.suffixes.items) |ext| {
            if (!basenameMatchesExt(base, ext)) continue;
            if (best == null or ext.len > best.?.len) best = ext;
        }
        if (best != null) return best;

        const dot = std.mem.lastIndexOfScalar(u8, base, '.') orelse return null;
        if (dot == 0 or dot == base.len - 1) return null;
        const raw_ext = base[dot + 1 ..];
        var buf: [max_indexed_len]u8 = undefined;
        if (raw_ext.len > buf.len) return null;
        const normalized = buf[0..raw_ext.len];
        _ = std.ascii.lowerString(normalized, raw_ext);
        return self.exact.get(normalized);
    }
};

fn runGit(
    allocator: std.mem.Allocator,
    io: std.Io,
    argv: []const []const u8,
    max_bytes: usize,
) !?[]u8 {
    const result = std.process.run(allocator, io, .{
        .argv = argv,
        .stdout_limit = .limited(max_bytes),
        .stderr_limit = .limited(max_bytes),
    }) catch return null;
    defer allocator.free(result.stderr);
    switch (result.term) {
        .exited => |code| {
            if (code != 0) {
                allocator.free(result.stdout);
                return null;
            }
            return result.stdout;
        },
        else => {
            allocator.free(result.stdout);
            return null;
        },
    }
}

fn isInsideGitRepo(allocator: std.mem.Allocator, io: std.Io) bool {
    const stdout = runGit(allocator, io, &.{ "git", "rev-parse", "--is-inside-work-tree" }, 4096) catch return false;
    if (stdout == null) return false;
    allocator.free(stdout.?);
    return true;
}

const SourceFile = struct {
    path: []const u8,
    ext: []const u8,
    counts: ?lang_plugins.LineCount = null,
};

const git_list_limit = 128 * 1024 * 1024;
// `-z` everywhere: in line-based output git wraps paths with non-ASCII or
// special bytes in quotes and escapes them, which would hide their extension.
const git_tracked_argv = [_][]const u8{ "git", "ls-files", "-z" };
const git_untracked_argv = [_][]const u8{ "git", "ls-files", "-z", "--others", "--exclude-standard" };

/// Runs a `git ls-files` variant. Safe to call from any thread: the listing
/// is allocated straight from the OS and lives until the process exits.
fn listGitFiles(io: std.Io, argv: []const []const u8) ?[]u8 {
    return runGit(std.heap.page_allocator, io, argv, git_list_limit) catch null;
}

/// Appends the files of a NUL-separated git listing that have a counted
/// extension and were not listed before.
fn appendGitFiles(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(SourceFile),
    matcher: *const ExtMatcher,
    seen: *std.StringHashMap(void),
    listing: []const u8,
) !void {
    var it = std.mem.splitScalar(u8, listing, 0);
    while (it.next()) |path| {
        if (path.len == 0) continue;
        const ext = matcher.match(path) orelse continue;
        if ((try seen.getOrPut(path)).found_existing) continue;
        try out.append(allocator, .{ .path = path, .ext = ext });
    }
}

fn collectFilesWalk(
    allocator: std.mem.Allocator,
    io: std.Io,
    out: *std.ArrayList(SourceFile),
    matcher: *const ExtMatcher,
) !void {
    var dir = try std.Io.Dir.cwd().openDir(io, ".", .{ .iterate = true });
    defer dir.close(io);

    var walker = try dir.walk(allocator);
    defer walker.deinit();

    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const ext = matcher.match(entry.path) orelse continue;
        const copy = try allocator.dupe(u8, entry.path);
        try out.append(allocator, .{ .path = copy, .ext = ext });
    }
}

fn buildAllowedExts(
    allocator: std.mem.Allocator,
    opts: *const Options,
) !std.ArrayList([]const u8) {
    var list: std.ArrayList([]const u8) = .empty;

    if (opts.only.items.len > 0) {
        for (opts.only.items) |spec| try splitCommaAppend(allocator, &list, spec);
        return list;
    }

    for (default_exts) |e| try list.append(allocator, e);
    for (opts.add.items) |spec| try splitCommaAppend(allocator, &list, spec);

    if (opts.exclude.items.len > 0) {
        var excluded: std.ArrayList([]const u8) = .empty;
        for (opts.exclude.items) |spec| try splitCommaAppend(allocator, &excluded, spec);

        var filtered: std.ArrayList([]const u8) = .empty;
        outer: for (list.items) |e| {
            for (excluded.items) |x| {
                if (asciiEqlIgnoreCase(e, x)) continue :outer;
            }
            try filtered.append(allocator, e);
        }
        return filtered;
    }

    return list;
}

fn uniqExtensions(
    allocator: std.mem.Allocator,
    files: []const FileCount,
) !std.ArrayList([]const u8) {
    var list: std.ArrayList([]const u8) = .empty;
    var seen = std.StringHashMap(void).init(allocator);
    for (files) |f| {
        const ext = f.ext;
        if (seen.contains(ext)) continue;
        try seen.put(ext, {});
        try list.append(allocator, ext);
    }
    std.mem.sort([]const u8, list.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
    return list;
}

fn digitsU64(n: u64) usize {
    if (n == 0) return 1;
    var v = n;
    var d: usize = 0;
    while (v > 0) : (v /= 10) d += 1;
    return d;
}

fn commaWidth(n: u64) usize {
    const d = digitsU64(n);
    return d + (d - 1) / 3;
}

fn writeCommaU64(w: *std.Io.Writer, n: u64) !void {
    if (n == 0) {
        try w.writeByte('0');
        return;
    }
    var buf: [32]u8 = undefined;
    var i = buf.len;
    var v = n;
    var digits: usize = 0;
    while (v > 0) {
        if (digits > 0 and digits % 3 == 0) {
            i -= 1;
            buf[i] = ',';
        }
        i -= 1;
        buf[i] = @as(u8, @intCast('0' + (v % 10)));
        v /= 10;
        digits += 1;
    }
    try w.writeAll(buf[i..]);
}

fn padSpaces(w: *std.Io.Writer, n: usize) !void {
    var i: usize = 0;
    while (i < n) : (i += 1) try w.writeByte(' ');
}

fn pathDirname(path: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |idx| return path[0..idx];
    return ".";
}

fn lessByTotalDesc(_: void, a: FileCount, b: FileCount) bool {
    return a.total() > b.total();
}

const DisplayCount = struct {
    primary: u64,
    test_c: u64,
    comment: u64,
    blank: u64,

    fn total(self: DisplayCount) u64 {
        return self.primary + self.test_c + self.comment + self.blank;
    }
};

const ColumnWidths = struct {
    primary: usize,
    test_w: usize,
    comment: usize,
    blank: usize,
};

fn primaryLabel(opts: RenderOptions) []const u8 {
    return if (opts.split_tests) "CODE" else "LINES";
}

fn makeDisplayCount(
    code: u64,
    test_count: u64,
    comment: u64,
    blank: u64,
    opts: RenderOptions,
) DisplayCount {
    const shown_test = if (opts.split_tests) test_count else 0;
    const shown_comment = if (opts.show_comments) comment else 0;
    const shown_blank = if (opts.show_blanks) blank else 0;
    return .{
        .primary = code + if (opts.split_tests) 0 else test_count,
        .test_c = shown_test,
        .comment = shown_comment,
        .blank = shown_blank,
    };
}

fn visibleColumnWidth(widths: ColumnWidths, opts: RenderOptions) usize {
    var width = widths.primary;
    if (opts.split_tests) width += 2 + widths.test_w;
    if (opts.show_comments) width += 2 + widths.comment;
    if (opts.show_blanks) width += 2 + widths.blank;
    return width;
}

// ---------- styling ----------

const Color = struct {
    reset: []const u8 = "",
    bold: []const u8 = "",
    dim: []const u8 = "",
    cyan: []const u8 = "",
    blue: []const u8 = "",
    green: []const u8 = "",
    yellow: []const u8 = "",
    gray: []const u8 = "",
    magenta: []const u8 = "",

    fn init(enable: bool) Color {
        if (!enable) return .{};
        return .{
            .reset = "\x1b[0m",
            .bold = "\x1b[1m",
            .dim = "\x1b[2m",
            .cyan = "\x1b[36m",
            .blue = "\x1b[34m",
            .green = "\x1b[32m",
            .yellow = "\x1b[33m",
            .gray = "\x1b[90m",
            .magenta = "\x1b[35m",
        };
    }
};

fn colorEnabled(environ: std.process.Environ, io: std.Io) bool {
    if (environ.containsConstant("NO_COLOR")) return false;
    return std.Io.File.stdout().isTty(io) catch false;
}

fn writeCodeNum(w: *std.Io.Writer, n: u64, width: usize, color: Color) !void {
    const cw = commaWidth(n);
    if (width > cw) try padSpaces(w, width - cw);
    if (n == 0) {
        try w.writeAll(color.dim);
        try w.writeByte('0');
        try w.writeAll(color.reset);
    } else {
        try w.writeAll(color.green);
        try writeCommaU64(w, n);
        try w.writeAll(color.reset);
    }
}

fn writeTestNum(w: *std.Io.Writer, n: u64, width: usize, color: Color) !void {
    const cw = commaWidth(n);
    if (width > cw) try padSpaces(w, width - cw);
    if (n == 0) {
        try w.writeAll(color.dim);
        try w.writeByte('0');
        try w.writeAll(color.reset);
    } else {
        try w.writeAll(color.yellow);
        try writeCommaU64(w, n);
        try w.writeAll(color.reset);
    }
}

fn writeCommentNum(w: *std.Io.Writer, n: u64, width: usize, color: Color) !void {
    const cw = commaWidth(n);
    if (width > cw) try padSpaces(w, width - cw);
    if (n == 0) {
        try w.writeAll(color.dim);
        try w.writeByte('0');
        try w.writeAll(color.reset);
    } else {
        try w.writeAll(color.magenta);
        try writeCommaU64(w, n);
        try w.writeAll(color.reset);
    }
}

fn writeBlankNum(w: *std.Io.Writer, n: u64, width: usize, color: Color) !void {
    const cw = commaWidth(n);
    if (width > cw) try padSpaces(w, width - cw);
    if (n == 0) {
        try w.writeAll(color.dim);
        try w.writeByte('0');
        try w.writeAll(color.reset);
    } else {
        try w.writeAll(color.cyan);
        try writeCommaU64(w, n);
        try w.writeAll(color.reset);
    }
}

fn writePlainPadded(w: *std.Io.Writer, n: u64, width: usize) !void {
    const cw = commaWidth(n);
    if (width > cw) try padSpaces(w, width - cw);
    try writeCommaU64(w, n);
}

fn writeRightHeader(w: *std.Io.Writer, label: []const u8, width: usize, color: Color) !void {
    if (width > label.len) try padSpaces(w, width - label.len);
    try w.writeAll(color.bold);
    try w.writeAll(label);
    try w.writeAll(color.reset);
}

fn writeLeftHeader(w: *std.Io.Writer, label: []const u8, color: Color) !void {
    try w.writeAll(color.bold);
    try w.writeAll(label);
    try w.writeAll(color.reset);
}

fn writeRule(w: *std.Io.Writer, width: usize, color: Color) !void {
    try w.writeAll(color.dim);
    var i: usize = 0;
    while (i < width) : (i += 1) try w.writeAll("─");
    try w.writeAll(color.reset);
    try w.writeByte('\n');
}

fn writeBar(w: *std.Io.Writer, n: u64, max: u64, width: usize, color: Color) !void {
    if (max == 0 or width == 0 or n == 0) return;
    const units: u64 = (n * @as(u64, width) * 8) / max;
    const full = units / 8;
    const frac = units % 8;
    const partials = [_][]const u8{ "", "▏", "▎", "▍", "▌", "▋", "▊", "▉" };

    try w.writeAll(color.blue);
    var i: u64 = 0;
    while (i < full) : (i += 1) try w.writeAll("█");
    if (frac > 0) try w.writeAll(partials[@intCast(frac)]);
    try w.writeAll(color.reset);
}

fn scaledBlockWidth(n: u64, max: u64, width: usize) usize {
    if (max == 0 or width == 0 or n == 0) return 0;
    const scaled = (@as(u128, n) * @as(u128, width) + @as(u128, max) / 2) / @as(u128, max);
    return @max(1, @min(width, @as(usize, @intCast(scaled))));
}

fn segmentEnd(cumulative: u64, total: u64, width: usize) usize {
    if (total == 0 or width == 0) return 0;
    const scaled = (@as(u128, cumulative) * @as(u128, width) + @as(u128, total) / 2) / @as(u128, total);
    return @min(width, @as(usize, @intCast(scaled)));
}

fn authorColor(author: []const u8, color: Color) []const u8 {
    const palette = [_][]const u8{
        color.green,
        color.yellow,
        color.magenta,
        color.cyan,
        color.blue,
    };
    const hash = std.hash.Wyhash.hash(0, author);
    return palette[@intCast(hash % palette.len)];
}

fn writeBlockSegment(w: *std.Io.Writer, width: usize, segment_color: []const u8, color: Color) !void {
    if (width == 0) return;
    try w.writeAll(segment_color);
    var i: usize = 0;
    while (i < width) : (i += 1) try w.writeAll("█");
    try w.writeAll(color.reset);
}

fn authorRowsTotal(rows: []const AuthorRow, ext: []const u8) u64 {
    var total: u64 = 0;
    for (rows) |row| {
        if (std.mem.eql(u8, row.ext, ext)) total += row.total();
    }
    return total;
}

fn writeAuthorBar(
    w: *std.Io.Writer,
    rows: []const AuthorRow,
    ext: []const u8,
    row_total: u64,
    max_total: u64,
    width: usize,
    color: Color,
) !void {
    const graph_width = scaledBlockWidth(row_total, max_total, width);
    if (graph_width == 0) return;

    const author_total = authorRowsTotal(rows, ext);
    const segment_total = @max(row_total, author_total);
    var cumulative: u64 = 0;
    var previous_end: usize = 0;

    for (rows) |row| {
        if (!std.mem.eql(u8, row.ext, ext)) continue;
        const row_count = row.total();
        if (row_count == 0) continue;
        cumulative += row_count;
        const end = segmentEnd(cumulative, segment_total, graph_width);
        try writeBlockSegment(w, end - previous_end, authorColor(row.author, color), color);
        previous_end = end;
    }

    if (row_total > author_total) {
        cumulative += row_total - author_total;
        const end = segmentEnd(cumulative, segment_total, graph_width);
        try writeBlockSegment(w, end - previous_end, color.gray, color);
        previous_end = end;
    }

    if (previous_end < graph_width) {
        try writeBlockSegment(w, graph_width - previous_end, color.gray, color);
    }
}

fn writeAuthorLegend(
    w: *std.Io.Writer,
    rows: []const AuthorRow,
    ext: []const u8,
    row_total: u64,
    color: Color,
) !void {
    if (row_total == 0) return;

    const max_authors: usize = 5;
    var shown: usize = 0;
    var hidden: usize = 0;
    var hidden_total: u64 = 0;
    var author_total: u64 = 0;
    var wrote_any = false;

    for (rows) |row| {
        if (!std.mem.eql(u8, row.ext, ext)) continue;
        const row_count = row.total();
        if (row_count == 0) continue;
        author_total += row_count;
        if (shown >= max_authors) {
            hidden += 1;
            hidden_total += row_count;
            continue;
        }
        if (wrote_any) try w.writeAll(", ");
        try w.writeAll(authorColor(row.author, color));
        try w.writeAll(row.author);
        try w.writeAll(color.reset);
        try w.writeByte(' ');
        try writePercentCell(w, row_count, row_total, percentCellWidth(row_count, row_total));
        shown += 1;
        wrote_any = true;
    }

    if (hidden > 0) {
        if (wrote_any) try w.writeAll(", ");
        try w.print("+{d} more ", .{hidden});
        try writePercentCell(w, hidden_total, row_total, percentCellWidth(hidden_total, row_total));
        wrote_any = true;
    }

    if (row_total > author_total) {
        if (wrote_any) try w.writeAll(", ");
        try w.writeAll(color.gray);
        try w.writeAll("unattributed");
        try w.writeAll(color.reset);
        try w.writeByte(' ');
        try writePercentCell(w, row_total - author_total, row_total, percentCellWidth(row_total - author_total, row_total));
    }
}

fn writeVisibleHeaders(
    w: *std.Io.Writer,
    widths: ColumnWidths,
    opts: RenderOptions,
    color: Color,
) !void {
    try writeRightHeader(w, primaryLabel(opts), widths.primary, color);
    if (opts.split_tests) {
        try w.writeAll("  ");
        try writeRightHeader(w, "TEST", widths.test_w, color);
    }
    if (opts.show_comments) {
        try w.writeAll("  ");
        try writeRightHeader(w, "COMMENT", widths.comment, color);
    }
    if (opts.show_blanks) {
        try w.writeAll("  ");
        try writeRightHeader(w, "BLANK", widths.blank, color);
    }
}

fn writeVisibleNums(
    w: *std.Io.Writer,
    counts: DisplayCount,
    widths: ColumnWidths,
    opts: RenderOptions,
    color: Color,
) !void {
    try writeCodeNum(w, counts.primary, widths.primary, color);
    if (opts.split_tests) {
        try w.writeAll("  ");
        try writeTestNum(w, counts.test_c, widths.test_w, color);
    }
    if (opts.show_comments) {
        try w.writeAll("  ");
        try writeCommentNum(w, counts.comment, widths.comment, color);
    }
    if (opts.show_blanks) {
        try w.writeAll("  ");
        try writeBlankNum(w, counts.blank, widths.blank, color);
    }
}

fn writeVisiblePlainNums(
    w: *std.Io.Writer,
    counts: DisplayCount,
    widths: ColumnWidths,
    opts: RenderOptions,
) !void {
    try writePlainPadded(w, counts.primary, widths.primary);
    if (opts.split_tests) {
        try w.writeAll("  ");
        try writePlainPadded(w, counts.test_c, widths.test_w);
    }
    if (opts.show_comments) {
        try w.writeAll("  ");
        try writePlainPadded(w, counts.comment, widths.comment);
    }
    if (opts.show_blanks) {
        try w.writeAll("  ");
        try writePlainPadded(w, counts.blank, widths.blank);
    }
}

// ---------- tree ----------

const Node = struct {
    name: []const u8,
    is_dir: bool,
    code: u64,
    test_c: u64,
    comment_c: u64,
    blank_c: u64,
    decisions: u64,
    functions: u64,
    children: std.ArrayList(*Node),

    fn total(self: *const Node) u64 {
        return self.code + self.test_c + self.comment_c + self.blank_c;
    }

    fn complexityTenths(self: *const Node) ?u64 {
        return complexityTenthsFor(self.decisions, self.functions);
    }
};

fn newNode(
    allocator: std.mem.Allocator,
    name: []const u8,
    is_dir: bool,
) !*Node {
    const n = try allocator.create(Node);
    n.* = .{
        .name = name,
        .is_dir = is_dir,
        .code = 0,
        .test_c = 0,
        .comment_c = 0,
        .blank_c = 0,
        .decisions = 0,
        .functions = 0,
        .children = .empty,
    };
    return n;
}

fn addChild(allocator: std.mem.Allocator, parent: *Node, name: []const u8, is_dir: bool) !*Node {
    const child = try newNode(allocator, name, is_dir);
    try parent.children.append(allocator, child);
    return child;
}

fn buildTree(allocator: std.mem.Allocator, files: []const FileCount) !*Node {
    var dirs = std.StringHashMap(*Node).init(allocator);
    const root = try newNode(allocator, ".", true);
    for (files) |f| {
        root.code += f.code_count;
        root.test_c += f.test_count;
        root.comment_c += f.comment_count;
        root.blank_c += f.blank_count;
        if (f.functions > 0) {
            root.decisions += f.decisions;
            root.functions += f.functions;
        }

        var cursor = root;
        var end: usize = 0;
        var it = std.mem.splitScalar(u8, f.path, '/');
        var part_opt = it.next();
        while (part_opt) |part| {
            const next = it.next();
            const is_file = (next == null);
            end += part.len;
            const node = if (is_file) try addChild(allocator, cursor, part, false) else blk: {
                const entry = try dirs.getOrPut(f.path[0..end]);
                if (!entry.found_existing) entry.value_ptr.* = try addChild(allocator, cursor, part, true);
                break :blk entry.value_ptr.*;
            };
            end += 1;
            node.code += f.code_count;
            node.test_c += f.test_count;
            node.comment_c += f.comment_count;
            node.blank_c += f.blank_count;
            if (f.functions > 0) {
                node.decisions += f.decisions;
                node.functions += f.functions;
            }
            cursor = node;
            part_opt = next;
        }
    }
    return root;
}

fn sortTreeAlpha(node: *Node) void {
    std.mem.sort(*Node, node.children.items, {}, struct {
        fn lt(_: void, a: *Node, b: *Node) bool {
            // dirs first, then files; alphabetical within each group
            if (a.is_dir and !b.is_dir) return true;
            if (!a.is_dir and b.is_dir) return false;
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lt);
    for (node.children.items) |c| sortTreeAlpha(c);
}

fn sortTreeDesc(node: *Node) void {
    std.mem.sort(*Node, node.children.items, {}, struct {
        fn lt(_: void, a: *Node, b: *Node) bool {
            if (a.total() != b.total()) return a.total() > b.total();
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lt);
    for (node.children.items) |c| sortTreeDesc(c);
}

fn printTree(
    w: *std.Io.Writer,
    allocator: std.mem.Allocator,
    node: *const Node,
    prefix: []const u8,
    is_last: bool,
    is_root: bool,
    widths: ColumnWidths,
    complexity_width: usize,
    opts: RenderOptions,
    show_complexity: bool,
    color: Color,
) !void {
    const counts = makeDisplayCount(node.code, node.test_c, node.comment_c, node.blank_c, opts);
    try writeVisibleNums(w, counts, widths, opts, color);
    if (show_complexity) {
        try w.writeAll("  ");
        try writeComplexityCell(w, node.complexityTenths(), complexity_width);
    }
    try w.writeAll("  ");

    if (is_root) {
        try w.writeAll(color.bold);
        try w.writeAll(node.name);
        try w.writeAll(color.reset);
        try w.writeByte('\n');
    } else {
        try w.writeAll(color.gray);
        try w.writeAll(prefix);
        try w.writeAll(if (is_last) "└── " else "├── ");
        try w.writeAll(color.reset);
        if (node.is_dir) {
            try w.writeAll(color.cyan);
            try w.writeAll(node.name);
            try w.writeByte('/');
            try w.writeAll(color.reset);
        } else {
            try w.writeAll(node.name);
        }
        try w.writeByte('\n');
    }

    if (node.children.items.len == 0) return;
    const new_prefix = if (is_root)
        ""
    else blk: {
        const ext = if (is_last) "    " else "│   ";
        break :blk try std.mem.concat(allocator, u8, &.{ prefix, ext });
    };

    for (node.children.items, 0..) |child, i| {
        const child_last = (i == node.children.items.len - 1);
        try printTree(w, allocator, child, new_prefix, child_last, false, widths, complexity_width, opts, show_complexity, color);
    }
}

// ---------- summary ----------

const ExtRow = struct {
    ext: []const u8,
    /// Summary group; empty when the summary is not grouped.
    family: []const u8 = "",
    code: u64,
    test_c: u64,
    comment_c: u64,
    blank_c: u64,
    decisions: u64 = 0,
    functions: u64 = 0,
    p99_complexity: ?u64 = null,
    added: u64 = 0,
    deleted: u64 = 0,

    fn total(self: ExtRow) u64 {
        return self.code + self.test_c + self.comment_c + self.blank_c;
    }

    fn churnTotal(self: ExtRow) u64 {
        return self.added + self.deleted;
    }

    fn net(self: ExtRow) i128 {
        return @as(i128, @intCast(self.added)) - @as(i128, @intCast(self.deleted));
    }

    fn complexityTenths(self: ExtRow) ?u64 {
        return complexityTenthsFor(self.decisions, self.functions);
    }

    fn add(self: *ExtRow, other: ExtRow) void {
        self.code += other.code;
        self.test_c += other.test_c;
        self.comment_c += other.comment_c;
        self.blank_c += other.blank_c;
        self.decisions += other.decisions;
        self.functions += other.functions;
        self.added += other.added;
        self.deleted += other.deleted;
    }
};

const RowKey = struct {
    ext: []const u8,
    family: []const u8,
};

const RowKeyContext = struct {
    pub fn hash(_: RowKeyContext, key: RowKey) u64 {
        var h = std.hash.Wyhash.init(0);
        h.update(key.ext);
        h.update(&.{0});
        h.update(key.family);
        return h.final();
    }

    pub fn eql(_: RowKeyContext, a: RowKey, b: RowKey) bool {
        return std.mem.eql(u8, a.ext, b.ext) and std.mem.eql(u8, a.family, b.family);
    }
};

/// Returns each file's summary family. Mostly by extension, but an
/// extension with a sibling rule (a TLC `.cfg` beside its `.tla` model)
/// moves to the rule's family when its directory holds a sibling file.
fn fileFamilies(allocator: std.mem.Allocator, files: []const FileCount) ![]const []const u8 {
    const rules = lang_plugins.sibling_families;
    var dir_sets: [rules.len]std.StringHashMap(void) = undefined;
    for (&dir_sets, rules) |*set, rule| {
        set.* = .init(allocator);
        for (files) |f| {
            if (asciiEqlIgnoreCase(f.ext, rule.sibling_ext)) try set.put(pathDirname(f.path), {});
        }
    }
    var by_ext = std.StringHashMap([]const u8).init(allocator);
    const out = try allocator.alloc([]const u8, files.len);
    for (files, out) |f, *fam| {
        const cached = try by_ext.getOrPut(f.ext);
        if (!cached.found_existing) cached.value_ptr.* = lang_plugins.family(f.ext);
        fam.* = cached.value_ptr.*;
        for (dir_sets, rules) |set, rule| {
            if (asciiEqlIgnoreCase(f.ext, rule.ext) and set.contains(pathDirname(f.path))) {
                fam.* = rule.family;
                break;
            }
        }
    }
    return out;
}

/// One row per file type, or per (file type, family) when `file_families`
/// is given, so an extension split between families gets a row in each.
/// Churn is per extension: it goes to the extension's largest row, or to a
/// row of its own when no current file has that extension.
fn buildTypeRows(
    allocator: std.mem.Allocator,
    files: []const FileCount,
    file_families: ?[]const []const u8,
    churn_rows: []const ChurnRow,
    with_p99: bool,
) ![]ExtRow {
    var rows: std.ArrayList(ExtRow) = .empty;
    var scores: std.ArrayList(std.ArrayList(u64)) = .empty;
    var index = std.HashMap(RowKey, usize, RowKeyContext, std.hash_map.default_max_load_percentage).init(allocator);

    for (files, 0..) |f, i| {
        const fam = if (file_families) |list| list[i] else "";
        const slot = try index.getOrPut(.{ .ext = f.ext, .family = fam });
        if (!slot.found_existing) {
            slot.value_ptr.* = rows.items.len;
            try rows.append(allocator, .{ .ext = f.ext, .family = fam, .code = 0, .test_c = 0, .comment_c = 0, .blank_c = 0 });
            try scores.append(allocator, .empty);
        }
        const row = &rows.items[slot.value_ptr.*];
        row.code += f.code_count;
        row.test_c += f.test_count;
        row.comment_c += f.comment_count;
        row.blank_c += f.blank_count;
        if (f.functions > 0) {
            row.decisions += f.decisions;
            row.functions += f.functions;
            if (with_p99) try scores.items[slot.value_ptr.*].append(allocator, f.complexityTenths().?);
        }
    }

    for (churn_rows) |churn| {
        var best: ?usize = null;
        for (rows.items, 0..) |r, i| {
            if (!std.mem.eql(u8, r.ext, churn.ext)) continue;
            if (best == null or r.total() > rows.items[best.?].total()) best = i;
        }
        const i = best orelse new: {
            const fam = if (file_families != null) lang_plugins.family(churn.ext) else "";
            try rows.append(allocator, .{ .ext = churn.ext, .family = fam, .code = 0, .test_c = 0, .comment_c = 0, .blank_c = 0 });
            try scores.append(allocator, .empty);
            break :new rows.items.len - 1;
        };
        rows.items[i].added += churn.added;
        rows.items[i].deleted += churn.deleted;
    }

    if (with_p99) {
        for (rows.items, scores.items) |*r, list| r.p99_complexity = p99Complexity(list.items);
    }
    return rows.items;
}

fn p99Complexity(scores: []u64) ?u64 {
    if (scores.len == 0) return null;
    std.mem.sort(u64, scores, {}, std.sort.desc(u64));
    // The nearest rank is ceil(0.99 * len), counting from the lowest score.
    return scores[scores.len / 100];
}

fn printExtensionTable(
    w: *std.Io.Writer,
    allocator: std.mem.Allocator,
    files: []const FileCount,
    author_rows_opt: ?[]const AuthorRow,
    churn_rows_opt: ?[]const ChurnRow,
    total_code: u64,
    total_test: u64,
    total_comment: u64,
    total_blank: u64,
    descending: bool,
    opts: RenderOptions,
    show_complexity: bool,
    show_p99_complexity: bool,
    group_types: bool,
    color: Color,
) !void {
    const empty_author_rows = [_]AuthorRow{};
    const author_rows = author_rows_opt orelse empty_author_rows[0..];
    const show_author_bars = author_rows_opt != null;
    const empty_churn_rows = [_]ChurnRow{};
    const churn_rows = churn_rows_opt orelse empty_churn_rows[0..];

    const file_families = if (group_types) try fileFamilies(allocator, files) else null;
    const rows = try buildTypeRows(allocator, files, file_families, churn_rows, show_p99_complexity);

    const total_p99 = if (show_p99_complexity) total: {
        const scratch = try allocator.alloc(u64, files.len);
        var sample_count: usize = 0;
        for (files) |f| {
            const score = f.complexityTenths() orelse continue;
            scratch[sample_count] = score;
            sample_count += 1;
        }
        break :total p99Complexity(scratch[0..sample_count]);
    } else null;

    sortExtRows(rows, descending);
    const groups: []const ExtRow = if (file_families) |fams|
        try familyRows(allocator, files, fams, rows, show_p99_complexity, descending)
    else
        &.{};
    const indent: usize = if (group_types) 2 else 0;

    const total_counts = makeDisplayCount(total_code, total_test, total_comment, total_blank, opts);
    var widths = ColumnWidths{
        .primary = @max(commaWidth(total_counts.primary), primaryLabel(opts).len),
        .test_w = @max(commaWidth(total_counts.test_c), 4),
        .comment = @max(commaWidth(total_counts.comment), 7),
        .blank = @max(commaWidth(total_counts.blank), 5),
    };
    var max_label: usize = 4; // "TYPE"
    var total_row = ExtRow{
        .ext = "TOTAL",
        .code = total_code,
        .test_c = total_test,
        .comment_c = total_comment,
        .blank_c = total_blank,
        .p99_complexity = total_p99,
    };
    for (churn_rows) |row| {
        total_row.added += row.added;
        total_row.deleted += row.deleted;
    }
    for (rows) |r| {
        total_row.decisions += r.decisions;
        total_row.functions += r.functions;
        max_label = @max(max_label, indent + r.ext.len + 1); // +1 for leading '.'
    }
    for (groups) |g| max_label = @max(max_label, g.ext.len);
    for (rows) |r| {
        if (group_types and familyMemberCount(rows, r.family) == 1) {
            max_label = @max(max_label, r.family.len + 2 + r.ext.len);
        }
    }

    var layout = SummaryLayout{
        .widths = widths,
        .opts = opts,
        .color = color,
        .show_complexity = show_complexity,
        .show_p99_complexity = show_p99_complexity,
        .show_churn = churn_rows_opt != null,
        .added_width = @max(commaWidth(total_row.added), 5),
        .deleted_width = @max(commaWidth(total_row.deleted), 7),
        .net_width = @max(commaWidthI128(total_row.net()), 3),
        .churn_width = @max(percentCellWidth(total_row.deleted, total_row.added), 5),
        .complexity_width = @max(@as(usize, 5), complexityCellWidth(total_row.complexityTenths())),
        .p99_width = @max(SummaryLayout.p99_label.len, complexityCellWidth(total_p99)),
    };
    for ([_][]const ExtRow{ rows, groups }) |list| {
        for (list) |r| {
            const counts = makeDisplayCount(r.code, r.test_c, r.comment_c, r.blank_c, opts);
            widths.primary = @max(widths.primary, commaWidth(counts.primary));
            widths.test_w = @max(widths.test_w, commaWidth(counts.test_c));
            widths.comment = @max(widths.comment, commaWidth(counts.comment));
            widths.blank = @max(widths.blank, commaWidth(counts.blank));
            layout.added_width = @max(layout.added_width, commaWidth(r.added));
            layout.deleted_width = @max(layout.deleted_width, commaWidth(r.deleted));
            layout.net_width = @max(layout.net_width, commaWidthI128(r.net()));
            layout.churn_width = @max(layout.churn_width, percentCellWidth(r.deleted, r.added));
            layout.complexity_width = @max(layout.complexity_width, complexityCellWidth(r.complexityTenths()));
            layout.p99_width = @max(layout.p99_width, complexityCellWidth(r.p99_complexity));
        }
    }
    layout.widths = widths;
    const bar_width: usize = 20;

    // Bars share one scale. With groups it is the largest group, so the bars
    // of a group's file types add up to the group's own bar.
    var max_total: u64 = 0;
    for (if (groups.len > 0) groups else rows) |r| {
        const counts = makeDisplayCount(r.code, r.test_c, r.comment_c, r.blank_c, opts);
        max_total = @max(max_total, counts.total());
    }

    // Header row
    try writeVisibleHeaders(w, widths, opts, color);
    if (show_complexity) {
        try w.writeAll("  ");
        try writeRightHeader(w, "CX/FN", layout.complexity_width, color);
    }
    if (show_p99_complexity) {
        try w.writeAll("  ");
        try writeRightHeader(w, SummaryLayout.p99_label, layout.p99_width, color);
    }
    if (layout.show_churn) {
        try w.writeAll("  ");
        try writeRightHeader(w, "ADDED", layout.added_width, color);
        try w.writeAll("  ");
        try writeRightHeader(w, "DELETED", layout.deleted_width, color);
        try w.writeAll("  ");
        try writeRightHeader(w, "NET", layout.net_width, color);
        try w.writeAll("  ");
        try writeRightHeader(w, "CHURN", layout.churn_width, color);
    }
    try w.writeAll("  ");
    try writeLeftHeader(w, "TYPE", color);
    if (show_author_bars) {
        if (max_label > 4) try padSpaces(w, max_label - 4);
        try w.writeAll("  ");
        try writeLeftHeader(w, "AUTHORS", color);
    }
    try w.writeByte('\n');

    const cells_width = layout.cellsWidth();
    const header_rule_width = cells_width + 2 + max_label + 1 + bar_width +
        if (show_author_bars) @as(usize, 24) else @as(usize, 0);
    try writeRule(w, header_rule_width, color);

    const type_row = TypeRowStyle{
        .indent = indent,
        .max_label = max_label,
        .max_total = max_total,
        .bar_width = bar_width,
        .author_rows = if (show_author_bars) author_rows else null,
    };
    if (groups.len == 0) {
        for (rows) |r| try type_row.write(w, layout, r, null);
    } else {
        for (groups) |g| {
            const members = familyMemberCount(rows, g.ext);
            if (members == 1) {
                // A group of one file type is a single row: "zig .zig".
                for (rows) |r| {
                    if (std.mem.eql(u8, r.family, g.ext)) try type_row.write(w, layout, r, g.ext);
                }
                continue;
            }
            try layout.writeCells(w, g, true);
            try w.writeAll("  ");
            try w.writeAll(g.ext);
            try w.writeAll(color.reset);
            if (max_label > g.ext.len) try padSpaces(w, max_label - g.ext.len);
            try w.writeByte(' ');
            try writeBar(w, g.total(), max_total, bar_width, color);
            try w.writeByte('\n');
            for (rows) |r| {
                if (!std.mem.eql(u8, r.family, g.ext)) continue;
                try type_row.write(w, layout, r, null);
            }
        }
    }

    try writeRule(w, cells_width, color);
    try layout.writeCells(w, total_row, true);
    try w.writeAll("  TOTAL");
    try w.writeAll(color.reset);
    try w.writeByte('\n');
}

const SummaryLayout = struct {
    const p99_label = "P99 CX/FN";

    widths: ColumnWidths,
    opts: RenderOptions,
    color: Color,
    show_complexity: bool,
    show_p99_complexity: bool,
    show_churn: bool,
    complexity_width: usize,
    p99_width: usize,
    added_width: usize,
    deleted_width: usize,
    net_width: usize,
    churn_width: usize,

    fn cellsWidth(self: SummaryLayout) usize {
        var width = visibleColumnWidth(self.widths, self.opts);
        if (self.show_complexity) width += 2 + self.complexity_width;
        if (self.show_p99_complexity) width += 2 + self.p99_width;
        if (self.show_churn) width += 2 + self.added_width + 2 + self.deleted_width + 2 + self.net_width + 2 + self.churn_width;
        return width;
    }

    /// Writes the numeric columns. An emphasized row (a group subtotal or
    /// the total) is bold and uncolored, and the caller ends the bold.
    fn writeCells(self: SummaryLayout, w: *std.Io.Writer, r: ExtRow, emphasize: bool) !void {
        const color = self.color;
        const counts = makeDisplayCount(r.code, r.test_c, r.comment_c, r.blank_c, self.opts);
        if (emphasize) {
            try w.writeAll(color.bold);
            try writeVisiblePlainNums(w, counts, self.widths, self.opts);
        } else {
            try writeVisibleNums(w, counts, self.widths, self.opts, color);
        }
        if (self.show_complexity) {
            try w.writeAll("  ");
            try writeComplexityCell(w, r.complexityTenths(), self.complexity_width);
        }
        if (self.show_p99_complexity) {
            try w.writeAll("  ");
            try writeComplexityCell(w, r.p99_complexity, self.p99_width);
        }
        if (!self.show_churn) return;
        try w.writeAll("  ");
        if (emphasize) {
            try writePlainPadded(w, r.added, self.added_width);
            try w.writeAll("  ");
            try writePlainPadded(w, r.deleted, self.deleted_width);
            try w.writeAll("  ");
            if (self.net_width > commaWidthI128(r.net())) try padSpaces(w, self.net_width - commaWidthI128(r.net()));
            try writeCommaI128(w, r.net());
        } else {
            try writeCodeNum(w, r.added, self.added_width, color);
            try w.writeAll("  ");
            try writeCommentNum(w, r.deleted, self.deleted_width, color);
            try w.writeAll("  ");
            try writeNetNum(w, r.net(), self.net_width, color);
        }
        try w.writeAll("  ");
        try writePercentCell(w, r.deleted, r.added, self.churn_width);
    }
};

const TypeRowStyle = struct {
    indent: usize,
    max_label: usize,
    max_total: u64,
    bar_width: usize,
    author_rows: ?[]const AuthorRow,

    /// Writes a file-type row, indented under its group, or with `group`
    /// set, as the single row of a group that has no other types. Its
    /// numbers keep their colors; only the group name is bold.
    fn write(self: TypeRowStyle, w: *std.Io.Writer, layout: SummaryLayout, r: ExtRow, group: ?[]const u8) !void {
        const color = layout.color;
        try layout.writeCells(w, r, false);
        try w.writeAll("  ");
        var written = r.ext.len + 1;
        if (group) |name| {
            try w.writeAll(color.bold);
            try w.writeAll(name);
            try w.writeAll(color.reset);
            try w.writeByte(' ');
            written += name.len + 1;
        } else {
            try padSpaces(w, self.indent);
            written += self.indent;
        }
        try w.writeAll(color.dim);
        try w.writeByte('.');
        try w.writeAll(color.reset);
        try w.writeAll(r.ext);
        if (self.max_label > written) try padSpaces(w, self.max_label - written);
        try w.writeByte(' ');
        if (self.author_rows) |author_rows| {
            const total = makeDisplayCount(r.code, r.test_c, r.comment_c, r.blank_c, layout.opts).total();
            try writeAuthorBar(w, author_rows, r.ext, total, self.max_total, self.bar_width, color);
            try w.writeAll("  ");
            try writeAuthorLegend(w, author_rows, r.ext, total, color);
        } else {
            try writeBar(w, r.total(), self.max_total, self.bar_width, color);
        }
        try w.writeByte('\n');
    }
};

fn familyMemberCount(rows: []const ExtRow, family: []const u8) usize {
    var n: usize = 0;
    for (rows) |r| {
        if (std.mem.eql(u8, r.family, family)) n += 1;
    }
    return n;
}

fn sortExtRows(rows: []ExtRow, descending: bool) void {
    if (descending) {
        std.mem.sort(ExtRow, rows, {}, struct {
            fn lt(_: void, a: ExtRow, b: ExtRow) bool {
                if (a.total() != b.total()) return a.total() > b.total();
                if (a.churnTotal() != b.churnTotal()) return a.churnTotal() > b.churnTotal();
                return std.mem.lessThan(u8, a.ext, b.ext);
            }
        }.lt);
    } else {
        std.mem.sort(ExtRow, rows, {}, struct {
            fn lt(_: void, a: ExtRow, b: ExtRow) bool {
                return std.mem.lessThan(u8, a.ext, b.ext);
            }
        }.lt);
    }
}

/// Sums file-type rows into one row per language family, in display order:
/// groups of one file type first, then the rest; within each block
/// alphabetical with "other" last, or by size when `descending`.
fn familyRows(
    allocator: std.mem.Allocator,
    files: []const FileCount,
    file_families: []const []const u8,
    rows: []const ExtRow,
    with_p99: bool,
    descending: bool,
) ![]ExtRow {
    var groups: std.ArrayList(ExtRow) = .empty;
    for (rows) |r| {
        const name = r.family;
        for (groups.items) |*g| {
            if (std.mem.eql(u8, g.ext, name)) break g.add(r);
        } else {
            var g = ExtRow{ .ext = name, .code = 0, .test_c = 0, .comment_c = 0, .blank_c = 0 };
            g.add(r);
            try groups.append(allocator, g);
        }
    }

    if (with_p99) {
        const scores = try allocator.alloc(std.ArrayList(u64), groups.items.len);
        @memset(scores, .empty);
        for (files, file_families) |f, name| {
            const score = f.complexityTenths() orelse continue;
            for (groups.items, scores) |g, *list| {
                if (std.mem.eql(u8, g.ext, name)) break try list.append(allocator, score);
            }
        }
        for (groups.items, scores) |*g, list| g.p99_complexity = p99Complexity(list.items);
    }

    const SortContext = struct {
        rows: []const ExtRow,
        descending: bool,

        fn lessThan(ctx: @This(), a: ExtRow, b: ExtRow) bool {
            // Single-type groups print as one row each, so they go first:
            // mixed in with the others they read as members of the group above.
            const a_single = familyMemberCount(ctx.rows, a.ext) == 1;
            const b_single = familyMemberCount(ctx.rows, b.ext) == 1;
            if (a_single != b_single) return a_single;
            if (ctx.descending) {
                if (a.total() != b.total()) return a.total() > b.total();
                if (a.churnTotal() != b.churnTotal()) return a.churnTotal() > b.churnTotal();
            } else {
                const a_other = std.mem.eql(u8, a.ext, lang_plugins.other_family);
                const b_other = std.mem.eql(u8, b.ext, lang_plugins.other_family);
                if (a_other != b_other) return b_other;
            }
            return std.mem.lessThan(u8, a.ext, b.ext);
        }
    };
    std.mem.sort(ExtRow, groups.items, SortContext{ .rows = rows, .descending = descending }, SortContext.lessThan);
    return groups.items;
}

fn lessByComplexityDesc(_: void, a: FileCount, b: FileCount) bool {
    // The baseline of one per function cancels in the ratio comparison.
    const ac = @as(u128, a.decisions) * b.functions;
    const bc = @as(u128, b.decisions) * a.functions;
    if (ac != bc) return ac > bc;
    if (a.decisions != b.decisions) return a.decisions > b.decisions;
    if (a.functions != b.functions) return a.functions > b.functions;
    return std.mem.lessThan(u8, a.path, b.path);
}

fn matchesComplexityLanguage(ext: []const u8, filters: []const []const u8) bool {
    if (filters.len == 0) return true;
    const plugin = lang_plugins.resolve(ext);
    const aliases = .{
        .{ "javascript", &.{ "js", "jsx", "mjs", "cjs" } },
        .{ "typescript", &.{ "ts", "tsx" } },
        .{ "c++", &.{ "cc", "cpp", "cxx", "hh", "hpp", "hxx" } },
        .{ "c#", &.{ "cs", "csx" } },
        .{ "kotlin", &.{ "kt", "kts" } },
    };
    for (filters) |filter| {
        if (asciiEqlIgnoreCase(ext, filter)) return true;
        if (plugin) |lang| {
            if (asciiEqlIgnoreCase(lang.name, filter)) return true;
        }
        inline for (aliases) |alias| {
            if (asciiEqlIgnoreCase(alias[0], filter)) {
                for (@as([]const []const u8, alias[1])) |e| {
                    if (asciiEqlIgnoreCase(ext, e)) return true;
                }
            }
        }
    }
    return false;
}

fn writeTopHeading(w: *std.Io.Writer, title: []const u8, width: usize, color: Color) !void {
    try w.writeAll(color.bold);
    try w.writeAll(title);
    try w.writeAll(color.reset);
    try w.writeByte('\n');
    try writeRule(w, width, color);
}

fn printTopComplexity(
    w: *std.Io.Writer,
    allocator: std.mem.Allocator,
    files: []const FileCount,
    limit: usize,
    languages: []const []const u8,
    color: Color,
) !void {
    if (limit == 0) return;

    const rows = try allocator.alloc(FileCount, files.len);
    var row_count: usize = 0;
    for (files) |f| {
        if (f.functions == 0 or !matchesComplexityLanguage(f.ext, languages)) continue;
        rows[row_count] = f;
        row_count += 1;
    }
    const top = rows[0..row_count];
    std.mem.sort(FileCount, top, {}, lessByComplexityDesc);

    const shown = @min(limit, top.len);
    var score_width: usize = 5;
    var fn_width: usize = 2;
    var branch_width: usize = 2;
    var path_width: usize = 4;
    var max_score: u64 = 0;
    for (top[0..shown]) |f| {
        const score = f.complexityTenths().?;
        score_width = @max(score_width, complexityCellWidth(score));
        fn_width = @max(fn_width, commaWidth(f.functions));
        branch_width = @max(branch_width, commaWidth(f.decisions));
        path_width = @max(path_width, f.path.len);
        max_score = @max(max_score, score);
    }

    try writeTopHeading(w, "TOP COMPLEXITY (CX/FN)", score_width + 2 + path_width + 26, color);
    if (shown == 0) {
        try w.writeAll(color.dim);
        try w.writeAll(if (languages.len == 0)
            "No files with detected functions.\n"
        else
            "No files with detected functions in the selected languages.\n");
        try w.writeAll(color.reset);
        return;
    }

    const bar_width: usize = 20;
    for (top[0..shown]) |f| {
        const score = f.complexityTenths().?;
        try writeComplexityCell(w, score, score_width);
        try w.writeAll("  ");
        try w.writeAll(f.path);
        if (path_width > f.path.len) try padSpaces(w, path_width - f.path.len);
        try w.writeAll("  (");
        try writePlainPadded(w, f.functions, fn_width);
        try w.writeAll(" fn, ");
        try writePlainPadded(w, f.decisions, branch_width);
        try w.writeAll(" br)  ");
        try writeBar(w, score, max_score, bar_width, color);
        try w.writeByte('\n');
    }
}

const FileLength = struct {
    path: []const u8,
    lines: u64,

    fn lessThan(_: void, a: FileLength, b: FileLength) bool {
        if (a.lines != b.lines) return a.lines > b.lines;
        return std.mem.lessThan(u8, a.path, b.path);
    }
};

fn printFileLengths(
    w: *std.Io.Writer,
    allocator: std.mem.Allocator,
    files: []const FileCount,
    opts: Options,
    color: Color,
) !void {
    const list_lengths = opts.top_lines != null or opts.files_over != null;
    if (!list_lengths and !opts.max_file_length) return;

    const rows = if (list_lengths) try allocator.alloc(FileLength, files.len) else null;
    var longest: ?FileLength = null;
    for (files, 0..) |f, i| {
        const length = FileLength{
            .path = f.path,
            .lines = f.total() -
                (if (opts.length_tests) 0 else f.test_count) -
                (if (opts.length_comments) 0 else f.comment_count),
        };
        if (rows) |list| {
            list[i] = length;
        } else if (longest == null or FileLength.lessThan({}, length, longest.?)) {
            longest = length;
        }
    }
    if (rows) |list| {
        std.mem.sort(FileLength, list, {}, FileLength.lessThan);
        if (list.len > 0) longest = list[0];
    }

    if (opts.max_file_length) {
        try w.writeAll("\nMax file length: ");
        if (longest) |length| {
            try writeCommaU64(w, length.lines);
            try w.print(" {s}  {s}\n", .{ if (length.lines == 1) "line" else "lines", length.path });
        } else {
            try w.writeAll("n/a\n");
        }
    }

    const sorted = rows orelse return;
    if (opts.top_lines) |limit| {
        const shown = sorted[0..@min(limit, sorted.len)];
        if (shown.len > 0) try printFileLengthList(w, shown, "TOP FILES BY LINES", color);
    }
    if (opts.files_over) |threshold| {
        var end: usize = 0;
        while (end < sorted.len and sorted[end].lines > threshold) : (end += 1) {}
        const title = try std.fmt.allocPrint(allocator, "FILES OVER {d} {s}", .{ threshold, if (threshold == 1) "LINE" else "LINES" });
        try printFileLengthList(w, sorted[0..end], title, color);
    }
}

fn printFileLengthList(
    w: *std.Io.Writer,
    rows: []const FileLength,
    title: []const u8,
    color: Color,
) !void {
    const max_total = if (rows.len == 0) 0 else rows[0].lines;
    const total_width = @max(5, commaWidth(max_total));
    var path_width: usize = 4;
    for (rows) |row| {
        path_width = @max(path_width, row.path.len);
    }

    const bar_width: usize = 20;
    try w.writeByte('\n');
    try writeTopHeading(w, title, @max(title.len, total_width + 2 + path_width + 2 + bar_width), color);
    if (rows.len == 0) try w.writeAll("No files exceed the threshold.\n");
    for (rows) |row| {
        try writePlainPadded(w, row.lines, total_width);
        try w.writeAll("  ");
        try w.writeAll(row.path);
        try padSpaces(w, path_width - row.path.len);
        try w.writeAll("  ");
        try writeBar(w, row.lines, max_total, bar_width, color);
        try w.writeByte('\n');
    }
}

// ---------- git reports ----------

const AuthorRow = struct {
    ext: []const u8,
    author: []const u8,
    code: u64 = 0,
    test_c: u64 = 0,
    comment_c: u64 = 0,
    blank_c: u64 = 0,

    fn total(self: AuthorRow) u64 {
        return self.code + self.test_c + self.comment_c + self.blank_c;
    }
};

const KindCounts = struct {
    code: u64 = 0,
    test_c: u64 = 0,
    comment_c: u64 = 0,
    blank_c: u64 = 0,

    fn total(self: KindCounts) u64 {
        return self.code + self.test_c + self.comment_c + self.blank_c;
    }
};

const BlameContext = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    rows: std.ArrayList(AuthorRow) = .empty,
    index: std.StringHashMap(usize),
    mutex: std.Io.Mutex = .init,
    had_error: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    fn init(allocator: std.mem.Allocator, io: std.Io) BlameContext {
        return .{
            .allocator = allocator,
            .io = io,
            .index = std.StringHashMap(usize).init(allocator),
        };
    }
};

const ChurnRow = struct {
    ext: []const u8,
    added: u64 = 0,
    deleted: u64 = 0,
};

fn percentTenths(numerator: u64, denominator: u64) u64 {
    if (denominator == 0) return 0;
    const scaled = @as(u128, numerator) * 1000 + @as(u128, denominator) / 2;
    return @intCast(scaled / @as(u128, denominator));
}

fn percentWidthTenths(tenths: u64) usize {
    return digitsU64(tenths / 10) + 3; // integer part, '.', one decimal, '%'
}

fn percentCellWidth(numerator: u64, denominator: u64) usize {
    if (denominator == 0) return 3; // n/a
    return percentWidthTenths(percentTenths(numerator, denominator));
}

fn complexityTenthsFor(decisions: u64, functions: u64) ?u64 {
    if (functions == 0) return null;
    const total = @as(u128, functions) + @as(u128, decisions);
    const scaled = total * 10 + @as(u128, functions) / 2;
    return @intCast(scaled / @as(u128, functions));
}

fn complexityWidthTenths(tenths: u64) usize {
    return digitsU64(tenths / 10) + 2; // integer part, '.', one decimal
}

fn complexityCellWidth(tenths_opt: ?u64) usize {
    const tenths = tenths_opt orelse return 3; // n/a
    return complexityWidthTenths(tenths);
}

fn writeComplexityCell(
    w: *std.Io.Writer,
    tenths_opt: ?u64,
    width: usize,
) !void {
    const tenths = tenths_opt orelse {
        if (width > 3) try padSpaces(w, width - 3);
        try w.writeAll("n/a");
        return;
    };

    const cw = complexityWidthTenths(tenths);
    if (width > cw) try padSpaces(w, width - cw);
    try w.print("{d}.{d}", .{ tenths / 10, tenths % 10 });
}

fn writePercentCell(
    w: *std.Io.Writer,
    numerator: u64,
    denominator: u64,
    width: usize,
) !void {
    if (denominator == 0) {
        if (width > 3) try padSpaces(w, width - 3);
        try w.writeAll("n/a");
        return;
    }

    const tenths = percentTenths(numerator, denominator);
    const cw = percentWidthTenths(tenths);
    if (width > cw) try padSpaces(w, width - cw);
    try w.print("{d}.{d}%", .{ tenths / 10, tenths % 10 });
}

fn commaWidthI128(n: i128) usize {
    if (n < 0) return 1 + commaWidth(@intCast(-n));
    return commaWidth(@intCast(n));
}

fn writeCommaI128(w: *std.Io.Writer, n: i128) !void {
    if (n < 0) {
        try w.writeByte('-');
        try writeCommaU64(w, @intCast(-n));
    } else {
        try writeCommaU64(w, @intCast(n));
    }
}

fn writeNetNum(w: *std.Io.Writer, n: i128, width: usize, color: Color) !void {
    const cw = commaWidthI128(n);
    if (width > cw) try padSpaces(w, width - cw);
    if (n < 0) {
        try w.writeAll(color.magenta);
        try writeCommaI128(w, n);
        try w.writeAll(color.reset);
    } else if (n == 0) {
        try w.writeAll(color.dim);
        try w.writeByte('0');
        try w.writeAll(color.reset);
    } else {
        try w.writeAll(color.green);
        try writeCommaI128(w, n);
        try w.writeAll(color.reset);
    }
}

fn makePairKey(buf: []u8, ext: []const u8, author: []const u8) ?[]const u8 {
    const need = ext.len + 1 + author.len;
    if (need > buf.len) return null;
    @memcpy(buf[0..ext.len], ext);
    buf[ext.len] = 0x1f;
    @memcpy(buf[ext.len + 1 .. need], author);
    return buf[0..need];
}

fn dupePairKey(
    allocator: std.mem.Allocator,
    ext: []const u8,
    author: []const u8,
) ![]const u8 {
    const out = try allocator.alloc(u8, ext.len + 1 + author.len);
    @memcpy(out[0..ext.len], ext);
    out[ext.len] = 0x1f;
    @memcpy(out[ext.len + 1 ..], author);
    return out;
}

fn addKindToCounts(counts: *KindCounts, kind: lang_plugins.LineKind) void {
    switch (kind) {
        .skipped => {},
        .code => {
            counts.code += 1;
        },
        .test_line => {
            counts.test_c += 1;
        },
        .comment => {
            counts.comment_c += 1;
        },
        .blank => {
            counts.blank_c += 1;
        },
    }
}

fn addCountsToAuthorRow(row: *AuthorRow, counts: KindCounts) void {
    row.code += counts.code;
    row.test_c += counts.test_c;
    row.comment_c += counts.comment_c;
    row.blank_c += counts.blank_c;
}

fn countKindsRange(kinds: []const lang_plugins.LineKind, start_line: usize, line_count: usize) KindCounts {
    if (start_line == 0 or line_count == 0) return .{};
    const start = start_line - 1;
    if (start >= kinds.len) return .{};
    const end = @min(kinds.len, start + line_count);

    var counts = KindCounts{};
    for (kinds[start..end]) |kind| addKindToCounts(&counts, kind);
    return counts;
}

fn addAuthorCounts(
    allocator: std.mem.Allocator,
    rows: *std.ArrayList(AuthorRow),
    index: *std.StringHashMap(usize),
    ext: []const u8,
    author: []const u8,
    counts: KindCounts,
) !void {
    if (counts.total() == 0) return;

    var key_buf: [512]u8 = undefined;
    if (makePairKey(&key_buf, ext, author)) |key| {
        if (index.get(key)) |row_idx| {
            addCountsToAuthorRow(&rows.items[row_idx], counts);
            return;
        }
    } else {
        for (rows.items) |*row| {
            if (std.mem.eql(u8, row.ext, ext) and std.mem.eql(u8, row.author, author)) {
                addCountsToAuthorRow(row, counts);
                return;
            }
        }
    }

    const author_copy = try allocator.dupe(u8, author);
    const key_copy = try dupePairKey(allocator, ext, author_copy);
    try index.put(key_copy, rows.items.len);
    try rows.append(allocator, .{ .ext = ext, .author = author_copy });
    addCountsToAuthorRow(&rows.items[rows.items.len - 1], counts);
}

const BlameFileState = struct {
    path: []const u8,
    ext: []const u8,
    kinds: []const lang_plugins.LineKind,
};

const BlameGroup = struct {
    commit: []const u8,
    result_line: usize,
    line_count: usize,
};

fn parseBlameGroupHeader(line: []const u8) ?BlameGroup {
    var fields = std.mem.splitScalar(u8, line, ' ');
    const commit = fields.next() orelse return null;
    const source_line_s = fields.next() orelse return null;
    const result_line_s = fields.next() orelse return null;
    const line_count_s = fields.next() orelse return null;
    if (commit.len != 40 and commit.len != 64) return null;
    for (commit) |c| {
        if (!std.ascii.isHex(c)) return null;
    }
    _ = std.fmt.parseUnsigned(usize, source_line_s, 10) catch return null;
    const result_line = std.fmt.parseUnsigned(usize, result_line_s, 10) catch return null;
    const line_count = std.fmt.parseUnsigned(usize, line_count_s, 10) catch return null;
    return .{
        .commit = commit,
        .result_line = result_line,
        .line_count = line_count,
    };
}

fn addAuthorCountsLocked(ctx: *BlameContext, ext: []const u8, author: []const u8, counts: KindCounts) !void {
    if (counts.total() == 0) return;
    ctx.mutex.lockUncancelable(ctx.io);
    defer ctx.mutex.unlock(ctx.io);
    try addAuthorCounts(ctx.allocator, &ctx.rows, &ctx.index, ext, author, counts);
}

fn parseBlameIncrementalOutput(
    ctx: *BlameContext,
    state: *const BlameFileState,
    blame: []const u8,
) !void {
    var commit_authors = std.StringHashMap([]const u8).init(std.heap.page_allocator);
    defer commit_authors.deinit();

    var current_group: ?BlameGroup = null;
    var current_author: ?[]const u8 = null;

    var it = std.mem.splitScalar(u8, blame, '\n');
    while (it.next()) |line| {
        if (parseBlameGroupHeader(line)) |group| {
            current_group = group;
            current_author = commit_authors.get(group.commit);
        } else if (std.mem.startsWith(u8, line, "author ")) {
            current_author = line["author ".len..];
            if (current_group) |group| try commit_authors.put(group.commit, current_author.?);
        } else if (std.mem.startsWith(u8, line, "filename ")) {
            if (current_group) |group| {
                const author = current_author orelse "Unknown";
                const counts = countKindsRange(state.kinds, group.result_line, group.line_count);
                try addAuthorCountsLocked(ctx, state.ext, author, counts);
            }
            current_group = null;
            current_author = null;
        }
    }
}

fn runBlameFile(ctx: *BlameContext, state: *const BlameFileState) void {
    const blame_opt = runGit(
        std.heap.page_allocator,
        ctx.io,
        &.{ "git", "blame", "--incremental", "--", state.path },
        256 * 1024 * 1024,
    ) catch {
        ctx.had_error.store(true, .monotonic);
        return;
    };
    const blame = blame_opt orelse return;
    defer std.heap.page_allocator.free(blame);

    parseBlameIncrementalOutput(ctx, state, blame) catch {
        ctx.had_error.store(true, .monotonic);
    };
}

const BlameWorkerState = struct {
    states: []const BlameFileState,
    next: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
};

fn runBlameWorker(ctx: *BlameContext, work: *BlameWorkerState) void {
    while (true) {
        const idx = work.next.fetchAdd(1, .monotonic);
        if (idx >= work.states.len) return;
        runBlameFile(ctx, &work.states[idx]);
    }
}

const max_blame_jobs = 16;

fn jobCount(work_items: usize, max_jobs: usize) usize {
    if (work_items <= 1) return 1;
    const cpus = std.Thread.getCpuCount() catch 1;
    return @max(1, @min(work_items, @min(cpus, max_jobs)));
}

fn lessAuthorByExtTotalDesc(_: void, a: AuthorRow, b: AuthorRow) bool {
    if (!std.mem.eql(u8, a.ext, b.ext)) return std.mem.lessThan(u8, a.ext, b.ext);
    if (a.total() != b.total()) return a.total() > b.total();
    return std.mem.lessThan(u8, a.author, b.author);
}

fn collectTrackedFileSet(
    allocator: std.mem.Allocator,
    io: std.Io,
) !?std.StringHashMap(void) {
    const tracked_opt = try runGit(allocator, io, &git_tracked_argv, git_list_limit);
    const tracked = tracked_opt orelse return null;

    var set = std.StringHashMap(void).init(allocator);
    var it = std.mem.splitScalar(u8, tracked, 0);
    while (it.next()) |path| {
        if (path.len == 0) continue;
        try set.put(path, {});
    }
    return set;
}

fn collectLineAuthorRows(
    allocator: std.mem.Allocator,
    io: std.Io,
    files: []const FileCount,
    count_opts: CountOptions,
    content_allocator: std.mem.Allocator,
) ![]AuthorRow {
    const tracked_set_opt = try collectTrackedFileSet(allocator, io);
    var tracked_set = tracked_set_opt orelse return &[_]AuthorRow{};

    var states: std.ArrayList(BlameFileState) = .empty;
    for (files) |file| {
        if (!tracked_set.contains(file.path)) continue;
        if (file.total() == 0) continue;
        const content = std.Io.Dir.cwd().readFileAlloc(io, file.path, content_allocator, .limited(128 * 1024 * 1024)) catch continue;
        defer content_allocator.free(content);
        const plugin = lang_plugins.resolve(file.ext);
        const force_test = lang_plugins.isTestPath(file.path, plugin);
        const kinds = try lang_plugins.classifyFileLines(allocator, content, force_test, plugin, count_opts);
        try states.append(allocator, .{
            .path = file.path,
            .ext = file.ext,
            .kinds = kinds,
        });
    }

    if (states.items.len == 0) return &[_]AuthorRow{};

    var ctx = BlameContext.init(allocator, io);
    if (states.items.len == 1) {
        runBlameFile(&ctx, &states.items[0]);
    } else {
        var work = BlameWorkerState{ .states = states.items };
        const job_count = jobCount(states.items.len, max_blame_jobs);
        var thread_buf: [max_blame_jobs]std.Thread = undefined;
        const threads = thread_buf[0..job_count];
        for (threads) |*thread| {
            thread.* = try std.Thread.spawn(.{}, runBlameWorker, .{ &ctx, &work });
        }
        for (threads) |thread| thread.join();
    }

    std.mem.sort(AuthorRow, ctx.rows.items, {}, lessAuthorByExtTotalDesc);
    const slice = try ctx.rows.toOwnedSlice(allocator);
    return slice;
}

fn addChurnRow(
    rows: *std.ArrayList(ChurnRow),
    index: *std.StringHashMap(usize),
    allocator: std.mem.Allocator,
    ext: []const u8,
    added: u64,
    deleted: u64,
) !void {
    if (index.get(ext)) |row_idx| {
        rows.items[row_idx].added += added;
        rows.items[row_idx].deleted += deleted;
        return;
    }
    try index.put(ext, rows.items.len);
    try rows.append(allocator, .{ .ext = ext, .added = added, .deleted = deleted });
}

/// Adds one `git log --numstat -z` record: `added TAB deleted TAB path`.
fn parseChurnNumstatRecord(
    allocator: std.mem.Allocator,
    rows: *std.ArrayList(ChurnRow),
    index: *std.StringHashMap(usize),
    matcher: *const ExtMatcher,
    record: []const u8,
) !void {
    var fields = std.mem.splitScalar(u8, std.mem.trimStart(u8, record, "\n"), '\t');
    const added_s = fields.next() orelse return;
    const deleted_s = fields.next() orelse return;
    // The path is everything that is left; it may itself contain tabs.
    const path = fields.rest();
    if (added_s.len == 0 or deleted_s.len == 0) return;
    if (std.mem.eql(u8, added_s, "-") or std.mem.eql(u8, deleted_s, "-")) return;
    const ext = matcher.match(path) orelse return;
    const added = std.fmt.parseUnsigned(u64, added_s, 10) catch return;
    const deleted = std.fmt.parseUnsigned(u64, deleted_s, 10) catch return;
    try addChurnRow(rows, index, allocator, ext, added, deleted);
}

const max_churn_jobs = 16;

/// Commits handed to one `git log` as a run. Neighbouring commits share most
/// of their trees, which keeps git's object cache useful; dealing the runs out
/// in turn evens the load between the processes.
const churn_block_commits = 64;

const churn_log_argv = [_][]const u8{
    "git", "log", "-z", "--no-merges", "--numstat", "--no-renames", "--format=", "--no-walk", "--stdin",
};

/// One `git log` process and the churn it reported.
const ChurnShard = struct {
    io: std.Io,
    matcher: *const ExtMatcher,
    /// Newline-terminated commit ids for git's stdin.
    commits: []const u8,
    arena: std.heap.ArenaAllocator,
    rows: std.ArrayList(ChurnRow) = .empty,
    ok: bool = false,

    fn run(shard: *ChurnShard) void {
        shard.ok = shard.collect() catch false;
    }

    fn collect(shard: *ChurnShard) !bool {
        // Without revisions `git log` would fall back to HEAD.
        if (shard.commits.len == 0) return true;

        const io = shard.io;
        var child = std.process.spawn(io, .{
            .argv = &churn_log_argv,
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .ignore,
        }) catch return false;
        defer child.kill(io);

        // git reads every revision before it prints anything, so the whole
        // list can be written before the first read.
        const stdin = child.stdin orelse return false;
        const written = stdin.writeStreamingAll(io, shard.commits);
        stdin.close(io);
        child.stdin = null;
        written catch return false;

        const stdout = child.stdout orelse return false;
        var reader_buf: [64 * 1024]u8 = undefined;
        var reader = stdout.readerStreaming(io, &reader_buf);

        const allocator = shard.arena.allocator();
        var index = std.StringHashMap(usize).init(allocator);
        while (true) {
            const record = (reader.interface.takeDelimiter(0) catch return false) orelse break;
            try parseChurnNumstatRecord(allocator, &shard.rows, &index, shard.matcher, record);
        }

        const term = child.wait(io) catch return false;
        return switch (term) {
            .exited => |code| code == 0,
            else => false,
        };
    }
};

/// Sums added and deleted lines per file type over every non-merge commit.
///
/// The diffs are what takes the time, and git computes them on one thread, so
/// the commit list is split between several `git log` processes. Churn is a
/// sum over commits, which makes the split invisible in the result.
fn collectChurnRows(
    allocator: std.mem.Allocator,
    io: std.Io,
    matcher: *const ExtMatcher,
) !?[]ChurnRow {
    const listing = (try runGit(allocator, io, &.{ "git", "rev-list", "--all", "--no-merges" }, git_list_limit)) orelse return null;

    var commits: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, listing, '\n');
    while (lines.next()) |id| {
        if (id.len > 0) try commits.append(allocator, id);
    }
    const commit_count = commits.items.len;
    if (commit_count == 0) return &.{};

    const block_count = (commit_count + churn_block_commits - 1) / churn_block_commits;
    const shards = try allocator.alloc(ChurnShard, jobCount(block_count, max_churn_jobs));
    for (shards, 0..) |*shard, shard_index| {
        var input: std.ArrayList(u8) = .empty;
        var block = shard_index;
        while (block < block_count) : (block += shards.len) {
            const first = block * churn_block_commits;
            for (commits.items[first..@min(commit_count, first + churn_block_commits)]) |id| {
                try input.appendSlice(allocator, id);
                try input.append(allocator, '\n');
            }
        }
        shard.* = .{
            .io = io,
            .matcher = matcher,
            .commits = input.items,
            .arena = .init(std.heap.page_allocator),
        };
    }
    defer for (shards) |*shard| shard.arena.deinit();

    var threads: [max_churn_jobs]std.Thread = undefined;
    var started: usize = 0;
    for (shards[1..]) |*shard| {
        threads[started] = std.Thread.spawn(.{}, ChurnShard.run, .{shard}) catch break;
        started += 1;
    }
    shards[0].run();
    // Shards that could not get a thread of their own.
    for (shards[1 + started ..]) |*shard| shard.run();
    for (threads[0..started]) |thread| thread.join();

    var rows: std.ArrayList(ChurnRow) = .empty;
    var index = std.StringHashMap(usize).init(allocator);
    for (shards) |*shard| {
        if (!shard.ok) return null;
        for (shard.rows.items) |row| try addChurnRow(&rows, &index, allocator, row.ext, row.added, row.deleted);
    }
    const slice = try rows.toOwnedSlice(allocator);
    return slice;
}

// ---------- main ----------

/// Files this large or larger are skipped.
const max_file_bytes = 128 * 1024 * 1024;

/// A read buffer that one worker reuses for every file and that only grows,
/// so reading a file needs neither an allocation nor a size query.
const FileBuffer = struct {
    bytes: []u8 = &.{},

    /// Large enough that source files practically never force a regrow, which
    /// would remap memory under every other worker. Untouched pages of the
    /// reservation cost nothing.
    const initial_len = 8 * 1024 * 1024;
    const allocator = std.heap.page_allocator;

    fn deinit(self: *FileBuffer) void {
        if (self.bytes.len > 0) allocator.free(self.bytes);
    }

    /// Returns the contents of `path`, valid until the next call, or null if
    /// the file cannot be read or is too large.
    fn read(self: *FileBuffer, io: std.Io, path: []const u8) ?[]const u8 {
        const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch return null;
        defer file.close(io);

        var len: usize = 0;
        while (true) {
            if (len == self.bytes.len) {
                if (len >= max_file_bytes) return null;
                const grown = @min(max_file_bytes, @max(initial_len, len * 2));
                self.bytes = allocator.realloc(self.bytes, grown) catch return null;
            }
            const n = file.readPositional(io, &.{self.bytes[len..]}, len) catch return null;
            if (n == 0) return self.bytes[0..len];
            len += n;
        }
    }
};

const CountWork = struct {
    sources: []SourceFile,
    io: std.Io,
    options: CountOptions,
    /// On its own cache line: every worker writes it once per file.
    next: std.atomic.Value(usize) align(std.atomic.cache_line) = .init(0),

    fn run(work: *CountWork) void {
        var buffer = FileBuffer{};
        defer buffer.deinit();
        while (true) {
            const i = work.next.fetchAdd(1, .monotonic);
            if (i >= work.sources.len) return;
            const source = &work.sources[i];
            const content = buffer.read(work.io, source.path) orelse continue;
            const plugin = lang_plugins.resolve(source.ext);
            source.counts = lang_plugins.countFile(content, lang_plugins.isTestPath(source.path, plugin), plugin, work.options);
        }
    }
};

const max_count_jobs = 16;

fn countSources(io: std.Io, sources: []SourceFile, options: CountOptions) void {
    var work = CountWork{ .sources = sources, .io = io, .options = options };
    // Amortize thread startup across at least eight files per worker.
    const jobs = jobCount(sources.len / 8, max_count_jobs);
    var workers: [max_count_jobs - 1]std.Thread = undefined;
    var started: usize = 0;
    for (workers[0 .. jobs - 1]) |*thread| {
        thread.* = std.Thread.spawn(.{}, CountWork.run, .{&work}) catch break;
        started += 1;
    }
    work.run();
    for (workers[0..started]) |worker| worker.join();
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var stdout_buf: [8192]u8 = undefined;
    var stdout_file = std.Io.File.stdout().writer(io, &stdout_buf);
    const stdout = &stdout_file.interface;

    const argv = try init.minimal.args.toSlice(allocator);

    var invalid_arg: []const u8 = undefined;
    var opts = parseArgs(allocator, argv, &invalid_arg) catch |err| {
        const message = switch (err) {
            ArgError.UnknownOption => "unknown option",
            ArgError.MissingValue => "missing value for option",
            ArgError.InvalidValue => "invalid value for option",
            else => return err,
        };
        std.debug.print("sloc: {s}: {s}\n", .{ message, invalid_arg });
        std.process.exit(2);
    };

    if (opts.help) {
        try printHelp(stdout);
        try stdout.flush();
        return;
    }

    if (opts.version) {
        try printVersion(stdout);
        try stdout.flush();
        return;
    }

    const color = Color.init(colorEnabled(init.minimal.environ, io));
    const count_opts = CountOptions{
        .show_comments = opts.show_comments,
        .show_blanks = opts.show_blanks,
        .count_symbol_only = opts.count_symbol_only,
        .count_complexity = opts.show_complexity or opts.p99_complexity,
    };
    const render_opts = RenderOptions{
        .split_tests = opts.split_tests,
        .show_comments = opts.show_comments,
        .show_blanks = opts.show_blanks,
    };

    const allowed = try buildAllowedExts(allocator, &opts);
    const matcher = try ExtMatcher.init(allocator, allowed.items);

    // Listing untracked files makes git walk the whole work tree, which takes
    // far longer than reading the index. Start it first and count the tracked
    // files while it runs.
    var untracked_task: ?std.Io.Future(?[]u8) = io.concurrent(listGitFiles, .{ io, &git_untracked_argv }) catch null;
    const tracked = listGitFiles(io, &git_tracked_argv);

    var sources: std.ArrayList(SourceFile) = .empty;
    var seen = std.StringHashMap(void).init(allocator);
    if (tracked) |listing| try appendGitFiles(allocator, &sources, &matcher, &seen, listing);
    countSources(io, sources.items, count_opts);
    const tracked_count = sources.items.len;

    const untracked = if (untracked_task) |*task| task.await(io) else listGitFiles(io, &git_untracked_argv);
    // A tracked listing only succeeds inside a work tree; ask git otherwise.
    const inside_git = tracked != null or isInsideGitRepo(allocator, io);
    if (inside_git) {
        if (untracked) |listing| try appendGitFiles(allocator, &sources, &matcher, &seen, listing);
    } else {
        try collectFilesWalk(allocator, io, &sources, &matcher);
    }
    countSources(io, sources.items[tracked_count..], count_opts);

    var files: std.ArrayList(FileCount) = .empty;
    var total_code: u64 = 0;
    var total_test: u64 = 0;
    var total_comment: u64 = 0;
    var total_blank: u64 = 0;
    var total_decisions: u64 = 0;
    var total_functions: u64 = 0;

    try files.ensureTotalCapacity(allocator, sources.items.len);
    for (sources.items) |source| {
        const c = source.counts orelse continue;
        total_code += c.code_count;
        total_test += c.test_count;
        total_comment += c.comment_count;
        total_blank += c.blank_count;
        if (c.functions > 0) {
            total_decisions += c.decisions;
            total_functions += c.functions;
        }
        files.appendAssumeCapacity(.{
            .path = source.path,
            .ext = source.ext,
            .test_count = c.test_count,
            .comment_count = c.comment_count,
            .blank_count = c.blank_count,
            .code_count = c.code_count,
            .decisions = c.decisions,
            .functions = c.functions,
        });
    }

    var author_rows_opt: ?[]const AuthorRow = null;
    var author_note: ?[]const u8 = null;
    if (opts.line_authors) {
        if (!inside_git) {
            author_note = "line authors unavailable: not inside a git repository";
        } else {
            const author_rows = try collectLineAuthorRows(allocator, io, files.items, count_opts, init.gpa);
            if (author_rows.len == 0) {
                author_note = "line authors unavailable: git blame returned no tracked counted lines";
            } else {
                author_rows_opt = author_rows;
            }
        }
    }

    var churn_rows_opt: ?[]const ChurnRow = null;
    var churn_note: ?[]const u8 = null;
    if (opts.churn) {
        if (!inside_git) {
            churn_note = "churn unavailable: not inside a git repository";
        } else {
            if (try collectChurnRows(allocator, io, &matcher)) |churn_rows| {
                if (churn_rows.len == 0) {
                    churn_note = "churn unavailable: no matching file types in commit history";
                } else {
                    churn_rows_opt = churn_rows;
                }
            } else {
                churn_note = "churn unavailable: git log returned no numstat data";
            }
        }
    }

    if (files.items.len == 0 and churn_rows_opt == null and !opts.p99_complexity) {
        try w_noFiles(stdout, color);
        try printFileLengths(stdout, allocator, files.items, opts, color);
        try stdout.flush();
        return;
    }

    if (!opts.summary and files.items.len > 0) {
        const total_counts = makeDisplayCount(total_code, total_test, total_comment, total_blank, render_opts);
        var widths = ColumnWidths{
            .primary = @max(commaWidth(total_counts.primary), primaryLabel(render_opts).len),
            .test_w = @max(commaWidth(total_counts.test_c), 4),
            .comment = @max(commaWidth(total_counts.comment), 7),
            .blank = @max(commaWidth(total_counts.blank), 5),
        };
        for (files.items) |f| {
            const counts = makeDisplayCount(f.code_count, f.test_count, f.comment_count, f.blank_count, render_opts);
            widths.primary = @max(widths.primary, commaWidth(counts.primary));
            widths.test_w = @max(widths.test_w, commaWidth(counts.test_c));
            widths.comment = @max(widths.comment, commaWidth(counts.comment));
            widths.blank = @max(widths.blank, commaWidth(counts.blank));
        }
        var complexity_width: usize = @max(@as(usize, 5), complexityCellWidth(complexityTenthsFor(total_decisions, total_functions)));
        for (files.items) |f| {
            complexity_width = @max(complexity_width, complexityCellWidth(f.complexityTenths()));
        }

        try writeVisibleHeaders(stdout, widths, render_opts, color);
        if (opts.show_complexity) {
            try stdout.writeAll("  ");
            try writeRightHeader(stdout, "CX/FN", complexity_width, color);
        }
        try stdout.writeAll("  ");
        try writeLeftHeader(stdout, "PATH", color);
        try stdout.writeByte('\n');
        const complexity_rule_width = if (opts.show_complexity) @as(usize, 2) + complexity_width else @as(usize, 0);
        try writeRule(stdout, visibleColumnWidth(widths, render_opts) + complexity_rule_width + 2 + 32, color);

        if (opts.descending) {
            try writeVisibleNums(stdout, total_counts, widths, render_opts, color);
            if (opts.show_complexity) {
                try stdout.writeAll("  ");
                try writeComplexityCell(stdout, complexityTenthsFor(total_decisions, total_functions), complexity_width);
            }
            try stdout.writeAll("  ");
            try stdout.writeAll(color.bold);
            try stdout.writeAll(".");
            try stdout.writeAll(color.reset);
            try stdout.writeByte('\n');

            const sorted = try allocator.alloc(FileCount, files.items.len);
            @memcpy(sorted, files.items);
            std.mem.sort(FileCount, sorted, {}, lessByTotalDesc);
            for (sorted) |f| {
                const counts = makeDisplayCount(f.code_count, f.test_count, f.comment_count, f.blank_count, render_opts);
                try writeVisibleNums(stdout, counts, widths, render_opts, color);
                if (opts.show_complexity) {
                    try stdout.writeAll("  ");
                    try writeComplexityCell(stdout, f.complexityTenths(), complexity_width);
                }
                try stdout.writeAll("  ");
                if (lang_plugins.isTestPath(f.path, lang_plugins.resolve(f.ext))) {
                    try stdout.writeAll(color.yellow);
                    try stdout.writeAll(f.path);
                    try stdout.writeAll(color.reset);
                } else {
                    try stdout.writeAll(f.path);
                }
                try stdout.writeByte('\n');
            }
        } else {
            const root = try buildTree(allocator, files.items);
            sortTreeAlpha(root);
            try printTree(stdout, allocator, root, "", false, true, widths, complexity_width, render_opts, opts.show_complexity, color);
        }
        try stdout.writeByte('\n');
    }

    try printExtensionTable(
        stdout,
        allocator,
        files.items,
        author_rows_opt,
        churn_rows_opt,
        total_code,
        total_test,
        total_comment,
        total_blank,
        opts.descending,
        render_opts,
        opts.show_complexity,
        opts.p99_complexity,
        opts.type_groups,
        color,
    );

    if (opts.top_complexity) |limit| {
        try stdout.writeByte('\n');
        try printTopComplexity(stdout, allocator, files.items, limit, opts.complexity_langs.items, color);
    }

    try printFileLengths(stdout, allocator, files.items, opts, color);

    if (author_note) |note| {
        try stdout.writeAll(color.dim);
        try stdout.print("{s}\n", .{note});
        try stdout.writeAll(color.reset);
    }

    if (churn_note) |note| {
        try stdout.writeAll(color.dim);
        try stdout.print("{s}\n", .{note});
        try stdout.writeAll(color.reset);
    }

    try stdout.flush();
}

fn w_noFiles(w: *std.Io.Writer, color: Color) !void {
    try w.writeAll(color.dim);
    try w.writeAll("No matching files.\n");
    try w.writeAll(color.reset);
}

// ---------- tests ----------

test "ExtMatcher preserves first spelling and prefers longest extension" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const matcher = try ExtMatcher.init(arena.allocator(), &.{ "rs", "RS", "src", "app.src", "py" });

    try std.testing.expectEqualStrings("rs", matcher.match("src/LIB.RS").?);
    try std.testing.expectEqualStrings("app.src", matcher.match("src/demo.APP.SRC").?);
    try std.testing.expectEqualStrings("py", matcher.match("src/tool.Py").?);
    try std.testing.expect(matcher.match("src/.rs") == null);
}

test "splitCommaAppend - strips leading dot" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var list: std.ArrayList([]const u8) = .empty;
    try splitCommaAppend(arena.allocator(), &list, ".py, app.src, .RS");

    try std.testing.expectEqual(@as(usize, 3), list.items.len);
    try std.testing.expectEqualStrings("py", list.items[0]);
    try std.testing.expectEqualStrings("app.src", list.items[1]);
    try std.testing.expectEqualStrings("RS", list.items[2]);
}

test "commaWidth and writeCommaU64" {
    try std.testing.expectEqual(@as(usize, 1), commaWidth(0));
    try std.testing.expectEqual(@as(usize, 1), commaWidth(9));
    try std.testing.expectEqual(@as(usize, 3), commaWidth(999));
    try std.testing.expectEqual(@as(usize, 5), commaWidth(1000));
    try std.testing.expectEqual(@as(usize, 9), commaWidth(1000000));
}

test "parseArgs - version flag" {
    var invalid_arg: []const u8 = undefined;
    for ([_][]const u8{ "-v", "-V", "--version", "-sv" }) |flag| {
        const opts = try parseArgs(std.testing.allocator, &.{ "sloc", flag }, &invalid_arg);
        try std.testing.expect(opts.version);
    }
}

test "parseArgs - rejects unknown options before running any report" {
    var invalid_arg: []const u8 = undefined;
    for ([_][]const u8{ "--unknown", "-z", "-svz" }) |flag| {
        try std.testing.expectError(ArgError.UnknownOption, parseArgs(std.testing.allocator, &.{ "sloc", "-v", flag }, &invalid_arg));
        try std.testing.expectEqualStrings(flag, invalid_arg);
    }
    try std.testing.expectError(ArgError.MissingValue, parseArgs(std.testing.allocator, &.{ "sloc", "--only", "--unknown" }, &invalid_arg));
}

test "parseArgs - count toggles and short bundle" {
    var invalid_arg: []const u8 = undefined;
    const argv = [_][]const u8{ "sloc", "-ncbp", "--comments" };
    const opts = try parseArgs(std.testing.allocator, &argv, &invalid_arg);
    try std.testing.expect(!opts.split_tests);
    try std.testing.expect(opts.show_comments);
    try std.testing.expect(opts.show_blanks);
    try std.testing.expect(opts.count_symbol_only);
}

test "parseArgs - git report flags" {
    var invalid_arg: []const u8 = undefined;
    const argv = [_][]const u8{ "sloc", "-lr" };
    const opts = try parseArgs(std.testing.allocator, &argv, &invalid_arg);
    try std.testing.expect(opts.line_authors);
    try std.testing.expect(opts.churn);
}

test "parseArgs - complexity and top list flags" {
    var invalid_arg: []const u8 = undefined;
    const argv = [_][]const u8{ "sloc", "-x", "--top-complexity=10", "--top-lines", "7" };
    const opts = try parseArgs(std.testing.allocator, &argv, &invalid_arg);
    try std.testing.expect(opts.show_complexity);
    try std.testing.expectEqual(@as(?usize, 10), opts.top_complexity);
    try std.testing.expectEqual(@as(?usize, 7), opts.top_lines);
}

test "parseArgs - bare top complexity uses default and implies column" {
    var invalid_arg: []const u8 = undefined;
    const argv = [_][]const u8{ "sloc", "--top-complexity" };
    const opts = try parseArgs(std.testing.allocator, &argv, &invalid_arg);
    try std.testing.expect(opts.show_complexity);
    try std.testing.expectEqual(@as(?usize, default_top_n), opts.top_complexity);
}

test "parseArgs - file report options" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const argv = &.{
        "sloc",              "--max-file-length",    "--files-over=0",
        "--no-length-tests", "--no-length-comments", "--length-comments",
        "--complexity-lang", ".RS, javascript",      "--complexity-lang=python",
        "--p99-complexity",
    };
    var invalid_arg: []const u8 = undefined;
    const opts = try parseArgs(arena.allocator(), argv, &invalid_arg);
    try std.testing.expect(opts.max_file_length);
    try std.testing.expectEqual(@as(?u64, 0), opts.files_over);
    try std.testing.expect(!opts.length_tests);
    try std.testing.expect(opts.length_comments);
    try std.testing.expect(opts.p99_complexity);
    try std.testing.expect(!opts.show_complexity);
    try std.testing.expect(matchesComplexityLanguage("rs", opts.complexity_langs.items));
    try std.testing.expect(matchesComplexityLanguage("PYI", opts.complexity_langs.items));
    try std.testing.expect(matchesComplexityLanguage("jsx", opts.complexity_langs.items));
    try std.testing.expect(!matchesComplexityLanguage("tsx", opts.complexity_langs.items));
    try std.testing.expectError(ArgError.InvalidValue, parseArgs(arena.allocator(), &.{ "sloc", "--files-over=-1" }, &invalid_arg));
    try std.testing.expectError(ArgError.MissingValue, parseArgs(arena.allocator(), &.{ "sloc", "--files-over" }, &invalid_arg));
}

test "p99Complexity uses the nearest rank" {
    var scores: [100]u64 = undefined;
    @memset(scores[0..98], 10);
    scores[98] = 23;
    scores[99] = 50;
    try std.testing.expectEqual(@as(?u64, 50), p99Complexity(scores[1..]));
    try std.testing.expectEqual(@as(?u64, 23), p99Complexity(&scores));
    try std.testing.expectEqual(@as(?u64, null), p99Complexity(&.{}));
}

test "appendGitFiles - NUL-separated paths keep special bytes and are deduplicated" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const matcher = try ExtMatcher.init(allocator, &.{ "rs", "py" });

    var sources: std.ArrayList(SourceFile) = .empty;
    var seen = std.StringHashMap(void).init(allocator);
    try appendGitFiles(allocator, &sources, &matcher, &seen, "caf\xc3\xa9.rs\x00a \"b\"\tc.py\x00notes.txt\x00");
    try appendGitFiles(allocator, &sources, &matcher, &seen, "caf\xc3\xa9.rs\x00new\nline.rs\x00");

    try std.testing.expectEqual(@as(usize, 3), sources.items.len);
    try std.testing.expectEqualStrings("caf\xc3\xa9.rs", sources.items[0].path);
    try std.testing.expectEqualStrings("a \"b\"\tc.py", sources.items[1].path);
    try std.testing.expectEqualStrings("py", sources.items[1].ext);
    try std.testing.expectEqualStrings("new\nline.rs", sources.items[2].path);
}

test "parseChurnNumstatRecord - sums per extension and skips binary entries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const matcher = try ExtMatcher.init(allocator, &.{ "rs", "py" });

    var rows: std.ArrayList(ChurnRow) = .empty;
    var index = std.StringHashMap(usize).init(allocator);
    for ([_][]const u8{ "2\t1\tcaf\xc3\xa9.rs", "3\t0\ttab\there.rs", "\n5\t4\ta b.py", "-\t-\tlogo.rs", "7\t7\tREADME", "" }) |record| {
        try parseChurnNumstatRecord(allocator, &rows, &index, &matcher, record);
    }

    try std.testing.expectEqual(@as(usize, 2), rows.items.len);
    try std.testing.expectEqualStrings("rs", rows.items[0].ext);
    try std.testing.expectEqual(@as(u64, 5), rows.items[0].added);
    try std.testing.expectEqual(@as(u64, 1), rows.items[0].deleted);
    try std.testing.expectEqual(@as(u64, 5), rows.items[1].added);
    try std.testing.expectEqual(@as(u64, 4), rows.items[1].deleted);
}

test "summary groups split .cfg by sibling .tla and keep churn on the largest row" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_]FileCount{
        .{ .path = "spec/Raft.tla", .ext = "tla", .test_count = 0, .comment_count = 0, .blank_count = 0, .code_count = 4 },
        .{ .path = "spec/Raft.cfg", .ext = "cfg", .test_count = 0, .comment_count = 0, .blank_count = 0, .code_count = 2 },
        .{ .path = "setup.cfg", .ext = "cfg", .test_count = 0, .comment_count = 0, .blank_count = 0, .code_count = 5 },
        .{ .path = "a.brs", .ext = "brs", .test_count = 0, .comment_count = 0, .blank_count = 0, .code_count = 1 },
        .{ .path = "a.ts", .ext = "ts", .test_count = 0, .comment_count = 0, .blank_count = 0, .code_count = 3 },
    };
    const churn = [_]ChurnRow{
        .{ .ext = "cfg", .added = 10, .deleted = 1 },
        .{ .ext = "lean", .added = 7, .deleted = 7 },
    };
    const fams = try fileFamilies(a, &files);
    try std.testing.expectEqualStrings("formal", fams[1]);
    try std.testing.expectEqualStrings("data", fams[2]);

    const rows = try buildTypeRows(a, &files, fams, &churn, false);
    try std.testing.expectEqual(@as(usize, 6), rows.len);
    for (rows) |r| {
        if (std.mem.eql(u8, r.ext, "cfg") and std.mem.eql(u8, r.family, "data")) {
            try std.testing.expectEqual(@as(u64, 10), r.added);
        } else if (std.mem.eql(u8, r.ext, "cfg")) {
            try std.testing.expectEqual(@as(u64, 0), r.added);
        } else if (std.mem.eql(u8, r.ext, "lean")) {
            // Churn without current files still lands in the extension's group.
            try std.testing.expectEqualStrings("formal", r.family);
            try std.testing.expectEqual(@as(u64, 7), r.deleted);
        }
    }

    const groups = try familyRows(a, &files, fams, rows, false, false);
    // Single-type groups first, then the rest; "other" last within its block.
    const names = [_][]const u8{ "data", "web", "other", "formal" };
    try std.testing.expectEqual(names.len, groups.len);
    for (names, groups) |name, g| try std.testing.expectEqualStrings(name, g.ext);
    try std.testing.expectEqual(@as(u64, 6), groups[3].code);

    const flat = try buildTypeRows(a, &files, null, &churn, false);
    try std.testing.expectEqual(@as(usize, 5), flat.len);
}
