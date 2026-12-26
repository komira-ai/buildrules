//! A package.json script read without a shell (script.zig): the commands it gives, each refused shape by its words and the byte it stands
//! at, and the lifecycle scripts of a package.json.

const std = @import("std");
const script = @import("script.zig");
const t = std.testing;

/// The commands of `text`, which must be read.
fn commands(a: std.mem.Allocator, text: []const u8) ![]const script.Command {
    return switch (try script.parse(a, text)) {
        .commands => |c| c,
        .refused => |r| {
            std.debug.print("refused: {s} at {d}\n", .{ r.why, r.at });
            return error.TestUnexpectedResult;
        },
    };
}

/// The message `text` is refused with.
fn refusal(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    return switch (try script.parse(a, text)) {
        .commands => error.TestUnexpectedResult,
        .refused => |r| script.message(a, text, r),
    };
}

test "script: commands joined by && are read in order, each with its arguments and its leading assignments (defect: a command or a word lost)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try commands(a, "node install.js --fast &&FOO=1 BAR= tsc -p .&&\tnode\t'post.js'");
    try t.expectEqual(@as(usize, 3), c.len);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "node", "install.js", "--fast" }), c[0].argv);
    try t.expectEqual(@as(usize, 0), c[0].env.len);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "tsc", "-p", "." }), c[1].argv);
    try t.expectEqualStrings("FOO", c[1].env[0].key);
    try t.expectEqualStrings("1", c[1].env[0].value);
    try t.expectEqualStrings("BAR", c[1].env[1].key);
    try t.expectEqualStrings("", c[1].env[1].value);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "node", "post.js" }), c[2].argv);
}

test "script: quotes and backslashes pass on what a shell passes on, and a metacharacter in quotes is a letter (defect: a quoted word split or changed)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try commands(a,
        \\node -e 'a | b; $x' "it's \"q\" \\ \$ \` \n" a\ b \&\& '' x"y"z
    );
    try t.expectEqualDeep(@as([]const []const u8, &.{ "node", "-e", "a | b; $x", "it's \"q\" \\ $ ` \\n", "a b", "&&", "", "xyz" }), c[0].argv);
    // A word that looks like an assignment but whose name is not one is the program; an assignment after the program is an argument.
    const d = try commands(a, "1X=2 node A=b");
    try t.expectEqualDeep(@as([]const []const u8, &.{ "1X=2", "node", "A=b" }), d[0].argv);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "=x", "y" }), (try commands(a, "=x y"))[0].argv);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "a-b=c", "node" }), (try commands(a, "a-b=c node"))[0].argv);
    const u = (try commands(a, "MY_VAR=1 node x"))[0];
    try t.expectEqualStrings("MY_VAR", u.env[0].key);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "node", "x" }), u.argv);
}

test "script: what a shell would act on is refused with the words of the design and the byte it stands at (defect: a pipe, a glob or npm read as words)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][2][]const u8{
        .{ "a | b", "a pipe or `||` at byte 2" },
        .{ "a || b", "a pipe or `||` at byte 2" },
        .{ "a ; b", "`;` at byte 2" },
        .{ "a > out", "a redirection at byte 2" },
        .{ "a <in", "a redirection at byte 2" },
        .{ "a &", "`&` (a background job) at byte 2" },
        .{ "(a)", "a subshell at byte 0" },
        .{ "echo $HOME", "a variable or command substitution at byte 5" },
        .{ "echo \"x$HOME\"", "a variable or command substitution at byte 7" },
        .{ "echo `x`", "a command substitution at byte 5" },
        .{ "echo \"`x`\"", "a command substitution at byte 6" },
        .{ "rm *.js", "a glob or brace pattern (quote it to pass it to the program) at byte 3" },
        .{ "a {b}", "a glob or brace pattern (quote it to pass it to the program) at byte 2" },
        .{ "cd ~", "`~` at byte 3" },
        .{ "! a", "`!` at byte 0" },
        .{ "a # c", "a comment at byte 2" },
        .{ "a\nb", "a newline at byte 1" },
        .{ "a\rb", "a newline at byte 1" },
        .{ "a \"b\nc\"", "a newline at byte 4" },
        .{ "'abc", "an unterminated single quote at byte 0" },
        .{ "a \"bc", "an unterminated double quote at byte 5" },
        .{ "a \\", "a backslash at the end at byte 2" },
        .{ "a \"\\", "a backslash at the end at byte 3" },
        .{ "", "an empty command (or only assignments) around `&&` at byte 0" },
        .{ "a && && b", "an empty command (or only assignments) around `&&` at byte 5" },
        .{ "&& a", "an empty command (or only assignments) around `&&` at byte 0" },
        .{ "a &&", "an empty command (or only assignments) around `&&` at byte 4" },
        .{ "FOO=1", "an empty command (or only assignments) around `&&` at byte 5" },
        .{ "X=1 '' a", "an empty command name (`''` or `\"\"` where the program goes) at byte 4" },
        .{ "npm run build", "`npm` or `npx`, which no action runs (name the script in a target of its own) at byte 0" },
        .{ "node a.js && CI=1 npx tsc", "`npm` or `npx`, which no action runs (name the script in a target of its own) at byte 18" },
    };
    for (cases) |c| {
        errdefer std.debug.print("script: {s}\n", .{c[0]});
        const want = try std.fmt.allocPrint(a, "the script \"{s}\" cannot be run without a shell: {s}", .{ c[0], c[1] });
        try t.expectEqualStrings(want, try refusal(a, c[0]));
    }
}

test "script: lifecycle gives the scripts asked for in their order, an empty one as none, and refuses a package.json it cannot read (defect: a script run that npm skips, or one missed)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try script.lifecycle(a,
        \\{"scripts": {"test": "jest", "postinstall": "node post.js", "prepare": "", "preinstall": "node pre.js"}}
    , &script.root_events);
    try t.expectEqual(@as(usize, 2), got.scripts.len);
    try t.expectEqualStrings("preinstall", got.scripts[0].key);
    try t.expectEqualStrings("node pre.js", got.scripts[0].value);
    try t.expectEqualStrings("postinstall", got.scripts[1].key);
    try t.expectEqual(@as(usize, 0), (try script.lifecycle(a, "{\"name\": \"x\"}", &script.install_events)).scripts.len);
    // A script npm does not run at an install is not read, whatever it is.
    try t.expectEqual(@as(usize, 0), (try script.lifecycle(a, "{\"scripts\": {\"test\": 1}}", &script.install_events)).scripts.len);
    const cases = [_][2][]const u8{
        .{ "{", "is not JSON" },
        .{ "[]", "is not a JSON object" },
        .{ "{\"scripts\": []}", "has a \"scripts\" that is not an object" },
        .{ "{\"scripts\": {\"install\": true}}", "has a script \"install\" that is not a string" },
    };
    for (cases) |c| try t.expectEqualStrings(c[1], (try script.lifecycle(a, c[0], &script.install_events)).refused);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "preinstall", "install", "postinstall", "prepare" }), @as([]const []const u8, &script.root_events));
}

test "script: an allocation that fails while a script or a package.json is read is OutOfMemory, not a shorter answer" {
    const Sweep = struct {
        fn run(a: std.mem.Allocator) !void {
            _ = try script.parse(a, "A=1 node 'x y' \"z\\\"\" a\\ b && tsc -p .");
            _ = try script.parse(a, "a && npm x");
            // Words whose first byte is an escape: a quote escaped in double quotes, a backslash kept there, a backslash outside quotes.
            _ = try script.parse(a, "\"\\\"x\" \"\\n\" \\ x");
            _ = try script.message(a, "a | b", .{ .at = 2, .why = "a pipe or `||`" });
            _ = try script.lifecycle(a, "{\"scripts\": {\"install\": \"node i.js\", \"postinstall\": \"node p.js\"}}", &script.install_events);
            _ = try script.lifecycle(a, "{\"scripts\": {\"install\": 1}}", &script.install_events);
        }
    };
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        defer saturateCounters();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = fail_index });
        if (Sweep.run(failing.allocator())) |_| {
            try t.expect(!failing.has_induced_failure);
            return;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}

/// A coverage build counts how often each block ran in one byte that wraps, so a block a sweep runs 256 times reads as one that did not
/// run: a counter that is not zero is set to one after each run of a sweep (as engine/job's kit does). In a build without the counters
/// this does nothing.
fn saturateCounters() void {
    @disableInstrumentation();
    if (!@import("builtin").fuzz) return;
    const cs = @extern([*]u8, .{ .name = "__start___sancov_cntrs", .linkage = .weak }) orelse return;
    const ce = @extern([*]u8, .{ .name = "__stop___sancov_cntrs", .linkage = .weak }) orelse return;
    for (cs[0 .. ce - cs]) |*b| {
        if (b.* != 0) b.* = 1;
    }
}
