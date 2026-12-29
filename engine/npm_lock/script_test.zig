//! `script.plan` on scripts of docs/design/npm-from-package-lock.md, section 4 (Running a script in the tree): the commands of
//! `npm run <name>` with their `pre` and `post` scripts, held word for word to the program, arguments and assignments each runs with, or the
//! one refusal, held word for word to its message; `script.read` on one script's text, and `script.lifecycle` on the install scripts of
//! a package.json (section 5).

const std = @import("std");
const npm = @import("npm_lock.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// A package.json whose `scripts` holds `scripts`, each name and text written as JSON strings.
fn packageJson(a: Allocator, scripts: []const [2][]const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "{\"name\": \"app\", \"version\": \"1.0.0\", \"scripts\": {");
    for (scripts, 0..) |s, i| {
        if (i > 0) try out.appendSlice(a, ", ");
        try out.appendSlice(a, try std.json.Stringify.valueAlloc(a, s[0], .{}));
        try out.appendSlice(a, ": ");
        try out.appendSlice(a, try std.json.Stringify.valueAlloc(a, s[1], .{}));
    }
    try out.appendSlice(a, "}}");
    return out.items;
}

/// A command as a test writes it.
const Want = struct {
    script: []const u8,
    env: []const [2][]const u8 = &.{},
    argv: []const []const u8,
};

fn expectPlan(scripts: []const [2][]const u8, name: []const u8, want: []const Want) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = switch (try npm.script.plan(a, try packageJson(a, scripts), name)) {
        .commands => |c| c,
        .refused => |m| {
            std.debug.print("refused: {s}\n", .{m});
            return error.TestUnexpectedResult;
        },
    };
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try t.expectEqualStrings(w.script, g.script);
        try t.expectEqual(w.env.len, g.env.len);
        for (w.env, g.env) |we, ge| {
            try t.expectEqualStrings(we[0], ge.key);
            try t.expectEqualStrings(we[1], ge.value);
        }
        try t.expectEqual(w.argv.len, g.argv.len);
        for (w.argv, g.argv) |wa, ga| try t.expectEqualStrings(wa, ga);
    }
}

/// The plan of the one script `test`, whose text is `text`.
fn expectCommands(text: []const u8, want: []const Want) !void {
    return expectPlan(&.{.{ "test", text }}, "test", want);
}

fn expectRefusedJson(package_json: []const u8, name: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    switch (try npm.script.plan(arena.allocator(), package_json, name)) {
        .commands => return error.TestExpectedRefusal,
        .refused => |m| try t.expectEqualStrings(want, m),
    }
}

/// The script `test` with the text `text` is refused for `why` at byte `at`.
fn expectRefused(text: []const u8, why: []const u8, at: usize) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const want = try std.fmt.allocPrint(a, "the script \"{s}\" cannot be run without a shell: {s} at byte {d}", .{ text, why, at });
    return expectRefusedJson(try packageJson(a, &.{.{ "test", text }}), "test", want);
}

// ---- pre, the script, post -------------------------------------------------------------------------------------------------------------

test "script: pre<name>, <name> and post<name> run in that order, whatever their order in package.json, each read on its own" {
    try expectPlan(&.{
        .{ "posttest", "node report.js" },
        .{ "test", "jest --ci" },
        .{ "pretest", "tsc && eslint lib" },
    }, "test", &.{
        .{ .script = "pretest", .argv = &.{"tsc"} },
        .{ .script = "pretest", .argv = &.{ "eslint", "lib" } },
        .{ .script = "test", .argv = &.{ "jest", "--ci" } },
        .{ .script = "posttest", .argv = &.{ "node", "report.js" } },
    });
}

test "script: a script with no pre or post script is its own commands; the pre and post scripts of other names are not run" {
    try expectPlan(&.{
        .{ "pretest", "node a.js" },
        .{ "build", "tsc" },
        .{ "prebuilds", "node b.js" },
        .{ "postbuild:x", "node c.js" },
    }, "build", &.{
        .{ .script = "build", .argv = &.{"tsc"} },
    });
}

test "script: a pre script alone, and a post script alone, run beside the script" {
    try expectPlan(&.{ .{ "build", "tsc" }, .{ "prebuild", "node gen.js" } }, "build", &.{
        .{ .script = "prebuild", .argv = &.{ "node", "gen.js" } },
        .{ .script = "build", .argv = &.{"tsc"} },
    });
    try expectPlan(&.{ .{ "build", "tsc" }, .{ "postbuild", "node copy.js" } }, "build", &.{
        .{ .script = "build", .argv = &.{"tsc"} },
        .{ .script = "postbuild", .argv = &.{ "node", "copy.js" } },
    });
}

// ---- words, && and quotes --------------------------------------------------------------------------------------------------------------

test "script: && joins commands with or without blanks around it, and spaces and tabs split words" {
    try expectCommands("a  x&&b\ty  &&  c\t", &.{
        .{ .script = "test", .argv = &.{ "a", "x" } },
        .{ .script = "test", .argv = &.{ "b", "y" } },
        .{ .script = "test", .argv = &.{"c"} },
    });
}

test "script: single quotes keep every byte, double quotes keep all but their escapes, and quoted pieces join one word" {
    try expectCommands(
        "node -e 'console.log(\"a b\") | x; $y *' \"two words\" a\\ b \"x\\\"y\\\\z\\$w\\`v\" \"c\\d\" 'it''s' pre'mid'\"post\" '' \"\"",
        &.{.{ .script = "test", .argv = &.{
            "node", "-e", "console.log(\"a b\") | x; $y *", "two words", "a b", "x\"y\\z$w`v", "c\\d", "its", "premidpost", "", "",
        } }},
    );
}

test "script: quoted bytes a shell would act on are plain bytes, a newline among them too" {
    try expectCommands("node x.js '&&' \"a && b\" '#' '!' '~' \"(x)\" 'l1\nl2' \"l3\nl4\"", &.{
        .{ .script = "test", .argv = &.{ "node", "x.js", "&&", "a && b", "#", "!", "~", "(x)", "l1\nl2", "l3\nl4" } },
    });
}

test "script: a backslash before a newline joins the lines, outside and inside double quotes" {
    try expectCommands("tsc \\\n--noEmit \"a\\\nb\"", &.{
        .{ .script = "test", .argv = &.{ "tsc", "--noEmit", "ab" } },
    });
    // Between blanks, at the start of a command, after an assignment and at the end, a continuation is no word: no empty argument and no
    // empty program; `''` still is one.
    try expectCommands("tsc \\\n --noEmit \\\n", &.{.{ .script = "test", .argv = &.{ "tsc", "--noEmit" } }});
    try expectCommands("\\\nnode x && A=1 \\\n node y", &.{
        .{ .script = "test", .argv = &.{ "node", "x" } },
        .{ .script = "test", .env = &.{.{ "A", "1" }}, .argv = &.{ "node", "y" } },
    });
    try expectCommands("node '' \\\n", &.{.{ .script = "test", .argv = &.{ "node", "" } }});
    try expectRefused("\\\n", "an empty command", 0);
}

test "script: leading NAME=value words set variables of their command alone; after the program, and in other shapes, they are arguments" {
    try expectCommands("A=1 B='two words' _c9= node x C=3 && node y", &.{
        .{ .script = "test", .env = &.{ .{ "A", "1" }, .{ "B", "two words" }, .{ "_c9", "" } }, .argv = &.{ "node", "x", "C=3" } },
        .{ .script = "test", .argv = &.{ "node", "y" } },
    });
    // A quoted name, a name that starts with a digit, a name with a dash and an empty name are no assignment: each is the program.
    try expectCommands("\"A\"=1 x", &.{.{ .script = "test", .argv = &.{ "A=1", "x" } }});
    try expectCommands("1A=b x", &.{.{ .script = "test", .argv = &.{ "1A=b", "x" } }});
    try expectCommands("A-B=c x", &.{.{ .script = "test", .argv = &.{ "A-B=c", "x" } }});
    try expectCommands("=x y", &.{.{ .script = "test", .argv = &.{ "=x", "y" } }});
    // The first `=` ends the name; one after it is part of the value.
    try expectCommands("NODE_OPTIONS=--x=1 node a", &.{
        .{ .script = "test", .env = &.{.{ "NODE_OPTIONS", "--x=1" }}, .argv = &.{ "node", "a" } },
    });
}

// ---- What needs a shell ----------------------------------------------------------------------------------------------------------------

test "script: a pipe, ||, ;, & and a redirection are refused, each at its byte" {
    try expectRefused("a | b", "a pipe", 2);
    try expectRefused("a |", "a pipe", 2);
    try expectRefused("a || b", "`||`", 2);
    try expectRefused("a; b", "`;`", 1);
    try expectRefused("a &", "`&` (a command in the background)", 2);
    try expectRefused("a &&& b", "`&` (a command in the background)", 4);
    try expectRefused("a > out", "a redirection", 2);
    try expectRefused("a 2>&1", "a redirection", 3);
    try expectRefused("a < in", "a redirection", 2);
}

test "script: $ and a backtick are refused, outside and inside double quotes" {
    try expectRefused("echo $HOME", "`$` (a variable or a substitution)", 5);
    try expectRefused("a `b`", "a backtick (a command substitution)", 2);
    try expectRefused("a \"x $b\"", "`$` (a variable or a substitution)", 5);
    try expectRefused("a \"x `b`\"", "a backtick (a command substitution)", 5);
}

test "script: a glob or a brace, a subshell, ~, # and ! are refused, each at its byte" {
    const glob = "a glob or a brace (quote it to pass it to the program)";
    try expectRefused("rm *.js", glob, 3);
    try expectRefused("ls a?", glob, 4);
    try expectRefused("ls [ab]", glob, 3);
    try expectRefused("x ]", glob, 2);
    try expectRefused("cp {a,b}", glob, 3);
    try expectRefused("x }", glob, 2);
    try expectRefused("(a)", "a subshell", 0);
    try expectRefused("a )", "a subshell", 2);
    try expectRefused("a ~/x", "`~` (a home directory)", 2);
    try expectRefused("a # note", "`#` (a comment)", 2);
    try expectRefused("!a", "`!`", 0);
}

test "script: an unquoted newline is refused, and so are an unterminated quote and a backslash at the end" {
    try expectRefused("a\nb", "a newline", 1);
    try expectRefused("a\r\nb", "a newline", 1);
    try expectRefused("a 'b", "an unterminated single quote", 2);
    try expectRefused("a \"b", "an unterminated double quote", 2);
    try expectRefused("a \"b\\", "an unterminated double quote", 2);
    try expectRefused("a \\", "a backslash at the end", 2);
}

test "script: an empty command, assignments with no command and an empty program name are refused where they are" {
    try expectRefused("", "an empty command", 0);
    try expectRefused(" \t", "an empty command", 0);
    try expectRefused("&& a", "an empty command", 0);
    try expectRefused("a &&", "an empty command", 2);
    try expectRefused("a && && b", "an empty command", 5);
    try expectRefused("A=1", "assignments with no command", 0);
    try expectRefused("A=1 && b", "assignments with no command", 4);
    try expectRefused("'' x", "an empty command name ('' or \"\" where the program goes)", 0);
    try expectRefused("A=1 \"\" x", "an empty command name ('' or \"\" where the program goes)", 4);
}

test "script: npx, npm, and npm run of another script are refused at the program, with the fix" {
    try expectRefused("npx tsc", "`npx` (an action has no npx: name the package's bin, which node_modules/.bin holds)", 0);
    try expectRefused("A=1 npx tsc", "`npx` (an action has no npx: name the package's bin, which node_modules/.bin holds)", 4);
    try expectRefused("npm run lint", "`npm run lint` (give the script \"lint\" a target of its own)", 0);
    try expectRefused("tsc && npm run-script --silent lint", "`npm run-script lint` (give the script \"lint\" a target of its own)", 7);
    try expectRefused("npm ci", "`npm` (an action has no npm)", 0);
    try expectRefused("npm run --silent", "`npm` (an action has no npm)", 0);
    try expectRefused("npm", "`npm` (an action has no npm)", 0);
    // A word npm or npx that is not the program is an argument.
    try expectCommands("node npm npx", &.{.{ .script = "test", .argv = &.{ "node", "npm", "npx" } }});
}

test "script: a refusal in the post script names its own text and byte, and none of the commands before it is given" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const json = try packageJson(a, &.{ .{ "pretest", "tsc" }, .{ "test", "jest" }, .{ "posttest", "cat log | tail" } });
    try expectRefusedJson(json, "test", "the script \"cat log | tail\" cannot be run without a shell: a pipe at byte 8");
    const pre = try packageJson(a, &.{ .{ "pretest", "rm -rf dist; tsc" }, .{ "test", "a | b" } });
    try expectRefusedJson(pre, "test", "the script \"rm -rf dist; tsc\" cannot be run without a shell: `;` at byte 11");
}

// ---- package.json ----------------------------------------------------------------------------------------------------------------------

test "script: a package.json that is not JSON or not an object, or whose scripts are not strings, is refused" {
    try expectRefusedJson("{", "test", "package.json is not JSON (UnexpectedEndOfInput)");
    try expectRefusedJson("{\"scripts\": {\"a\": \"x\", \"a\": \"y\"}}", "a", "package.json is not JSON (DuplicateField)");
    try expectRefusedJson("[]", "test", "package.json is not a JSON object");
    try expectRefusedJson("{\"scripts\": [\"jest\"]}", "test", "package.json: \"scripts\" is not an object of strings");
    try expectRefusedJson("{\"scripts\": {\"test\": \"jest\", \"n\": 1}}", "test", "package.json: \"scripts\" is not an object of strings");
}

test "script: a script package.json does not have is refused by its name, even when its pre or post script is there" {
    try expectRefusedJson("{\"name\": \"app\"}", "test", "package.json has no script \"test\"");
    try expectRefusedJson("{\"scripts\": {\"pretest\": \"tsc\", \"posttest\": \"x\"}}", "test", "package.json has no script \"test\"");
    try expectRefusedJson("{\"scripts\": {\"test\": \"jest\"}}", "Test", "package.json has no script \"Test\"");
}

/// Plans `name` of `package_json` with each allocation failing in turn, from the first, until a plan needs no more: each failing plan gives
/// OutOfMemory, and the last gives what an unfailing plan gives.
fn expectEveryAllocationFails(package_json: []const u8, name: []const u8) !void {
    var whole = std.heap.ArenaAllocator.init(t.allocator);
    defer whole.deinit();
    const want = try npm.script.plan(whole.allocator(), package_json, name);
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = fail_index });
        if (npm.script.plan(failing.allocator(), package_json, name)) |got| {
            try t.expect(!failing.has_induced_failure);
            try t.expectEqualDeep(want, got);
            return;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}

test "script: every allocation that fails, in a plan and in each refusal, is OutOfMemory, and the plan with none failing is the same" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectEveryAllocationFails(try packageJson(a, &.{
        .{ "pretest", "A=1 tsc 'x y' \"a\\\"b\\q c\" d\\ e x=y && f" },
        .{ "test", "jest" },
        .{ "posttest", "node r.js" },
    }), "test");
    try expectEveryAllocationFails(try packageJson(a, &.{.{ "test", "npm run lint" }}), "test");
    try expectEveryAllocationFails(try packageJson(a, &.{.{ "test", "a | b" }}), "test");
    try expectEveryAllocationFails("{\"scripts\": {}}", "test");
    try expectEveryAllocationFails("{", "test");
}

test "script: npm run with an empty word before the script's name names the script" {
    try expectRefused("npm run '' lint", "`npm run lint` (give the script \"lint\" a target of its own)", 0);
}

test "script: read gives the commands of one script's text, or its refusal in the words plan gives (defect: an install script read otherwise than npm run's)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = (try npm.script.read(a, "postinstall", "A=1 node 'x y' && tool")).commands;
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualStrings("postinstall", got[0].script);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "node", "x y" }), got[0].argv);
    try t.expectEqualStrings("A", got[0].env[0].key);
    try t.expectEqualDeep(@as([]const []const u8, &.{"tool"}), got[1].argv);
    try t.expectEqualStrings(
        "the script \"node a.js | b\" cannot be run without a shell: a pipe at byte 10",
        (try npm.script.read(a, "install", "node a.js | b")).refused,
    );
}

test "script: lifecycle gives the scripts asked for in their order, an empty one as none, and refuses a package.json it cannot read (defect: a script run that npm skips, or one missed)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try npm.script.lifecycle(a,
        \\{"scripts": {"test": "jest", "postinstall": "node post.js", "prepare": "", "preinstall": "node pre.js"}}
    , &npm.script.root_events);
    try t.expectEqual(@as(usize, 2), got.scripts.len);
    try t.expectEqualStrings("preinstall", got.scripts[0].key);
    try t.expectEqualStrings("node pre.js", got.scripts[0].value);
    try t.expectEqualStrings("postinstall", got.scripts[1].key);
    try t.expectEqual(@as(usize, 0), (try npm.script.lifecycle(a, "{\"name\": \"x\"}", &npm.script.install_events)).scripts.len);
    // A script npm does not run at an install is not read, whatever it is.
    try t.expectEqual(@as(usize, 0), (try npm.script.lifecycle(a, "{\"scripts\": {\"test\": 1}}", &npm.script.install_events)).scripts.len);
    const cases = [_][2][]const u8{
        .{ "{", "is not JSON" },
        .{ "[]", "is not a JSON object" },
        .{ "{\"scripts\": []}", "has a \"scripts\" that is not an object" },
        .{ "{\"scripts\": {\"install\": true}}", "has a script \"install\" that is not a string" },
    };
    for (cases) |c| try t.expectEqualStrings(c[1], (try npm.script.lifecycle(a, c[0], &npm.script.install_events)).refused);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "preinstall", "install", "postinstall", "prepare" }), @as([]const []const u8, &npm.script.root_events));
}

test "script: an allocation that fails while one script or a package.json's lifecycle scripts are read is OutOfMemory, not a shorter answer" {
    const Sweep = struct {
        fn run(a: Allocator) !void {
            _ = try npm.script.read(a, "install", "A=1 node 'x y' && tool");
            _ = try npm.script.read(a, "install", "a | b");
            _ = try npm.script.lifecycle(a, "{\"scripts\": {\"install\": \"node i.js\", \"postinstall\": \"node p.js\"}}", &npm.script.install_events);
            _ = try npm.script.lifecycle(a, "{\"scripts\": {\"install\": 1}}", &npm.script.install_events);
        }
    };
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = fail_index });
        if (Sweep.run(failing.allocator())) |_| {
            try t.expect(!failing.has_induced_failure);
            return;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}
