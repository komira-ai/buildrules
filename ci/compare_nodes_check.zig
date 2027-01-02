//! The compare-nodes workflow (.github/workflows/compare-nodes.yml, docs/side-by-side.md) is what its header says it is: every day, by hand, and when a
//! repository that runs the two build systems side by side calls it, one job on a hosted linux runner queries Buck2's targets of the checkout and has
//! `buildrules check-corpus` compare the engine's with them, its report in the log and its summary on the check's page. A pure function of the text, so each
//! rule is tested against an edited copy of the file as well as against the real files (the zig_test's `data`, under BUILDRULES_TEST_WORK). The rules
//! shared with the other workflows are workflow_check.zig's.
//!
//! What the rules catch:
//!  - a trigger that a change can start: the triggers are exactly `schedule` (one daily cron), `workflow_dispatch` and `workflow_call` with the two optional
//!    string inputs `buildrules-version` and `buildrules-sha256`, and the file never names a pull request or a push (the pull request's own comparison is the
//!    cli_checks job of ci.yml);
//!  - a token with more than it needs: `contents: read` at the top and in the one job, no write scope, no id-token (nothing joins the farm), no secret, no
//!    environment;
//!  - a runner that is not hosted linux x86_64, an action not pinned by commit or not GitHub's own, a checkout that keeps its credentials, a
//!    `continue-on-error`;
//!  - a step that is not one command, or a `${{ }}` expression inside a `run:` (an input a caller gives would be code; every value reaches a script through
//!    `env:`);
//!  - a buck2 that is not the release pinned in tools/buck2, one not written over a `./buck2` the caller's checkout holds, a buck2 command outside local mode,
//!    or a build other than the command line's and, in this repository, the program's that compares the actions;
//!  - the command line from anywhere else: built from this checkout exactly when no version is given, and, exactly when one is, downloaded from this
//!    repository's release of that version, refused unless its sha256 is the one the caller gives, and unpacked;
//!  - a prelude other than the one Buck2 bundles: the archive downloaded and checked is the one engine/rules_toml/BUCK pins (url and sha256), of the commit
//!    RULES.toml pins for the cell `prelude`, and its `prelude/` is the `--cell-dir` of the comparison;
//!  - the comparison changed: Buck2's query of `//...` in local mode, then `check-corpus` against it with the repository's page of listed differences, the
//!    summary to the check's page naming the repository, and buck2 stopped whatever happened;
//!  - the comparison of the actions changed or moved: after the nodes, in this repository only and whatever the nodes' comparison ended with, the program
//!    `audit-actions` built (engine/audit_actions) and made executable, the BXL script over `//...` it prints, Buck2's actions in local mode, and the program
//!    against them with docs/action-differences.md, its summary on the check's page.
const std = @import("std");
const wc = @import("workflow_check.zig");
const rc = @import("release_check.zig");
const t = std.testing;

const Findings = wc.Findings;
const add = wc.add;

const file = "compare-nodes.yml";

/// The inputs of the call: the release whose command line compares, and the sha256 of its tarball; both optional, empty in this repository.
const call_inputs =
    "  workflow_call:\n" ++
    "    inputs:\n" ++
    "      buildrules-version:\n" ++
    "        description: the buildrules release (MAJOR.MINOR.PATCH) whose command line compares the nodes; empty in buildrules itself, which builds its own\n" ++
    "        type: string\n" ++
    "        required: false\n" ++
    "        default: \"\"\n" ++
    "      buildrules-sha256:\n" ++
    "        description: the sha256 of that release's buildrules-cli-<version>-linux-x86_64.tar.gz\n" ++
    "        type: string\n" ++
    "        required: false\n" ++
    "        default: \"\"\n\n";

/// The values the scripts read, each through `env:`.
const env_lines = [_][]const u8{
    "      BUILDRULES_VERSION: ${{ inputs.buildrules-version }}\n",
    "      BUILDRULES_SHA256: ${{ inputs.buildrules-sha256 }}\n",
    "      REPOSITORY: ${{ github.repository }}\n",
};

/// The two ways to the command line, each under its condition.
const own_if = "        if: ${{ inputs.buildrules-version == '' }}\n";
const release_if = "        if: ${{ inputs.buildrules-version != '' }}\n";
const decompress = "        run: zstd --decompress --quiet --force buck2.zst -o buck2\n";
const build_cli = "        run: ./buck2 build --console simple -c buildrules_re.mode=local --out \"$RUNNER_TEMP/buildrules\" //cli:buildrules_linux_x86_64\n";
const release_steps = [_][]const u8{
    "        run: curl --fail --silent --show-error --location --retry 3 --output \"$RUNNER_TEMP/buildrules-cli.tar.gz\" \"https://github.com/komira-ai/buildrules/releases/download/v$BUILDRULES_VERSION/buildrules-cli-$BUILDRULES_VERSION-linux-x86_64.tar.gz\"\n",
    "        run: test \"$(sha256sum \"$RUNNER_TEMP/buildrules-cli.tar.gz\")\" = \"$BUILDRULES_SHA256  $RUNNER_TEMP/buildrules-cli.tar.gz\"\n",
    "        run: tar --extract --gzip --file \"$RUNNER_TEMP/buildrules-cli.tar.gz\" --directory \"$RUNNER_TEMP\" --strip-components 1 \"buildrules-cli-$BUILDRULES_VERSION-linux-x86_64/buildrules\"\n",
};
const chmod_cli = "      - run: chmod +x \"$RUNNER_TEMP/buildrules\"\n";
const query = "        run: ./buck2 uquery -c buildrules_re.mode=local --output-all-attributes --json '//...' > \"$RUNNER_TEMP/nodes.json\"\n";
const kill = "        if: always()\n        run: ./buck2 kill\n";

/// The comparison of the actions: in this repository only (no version given), whatever the comparison of the nodes ended with.
const actions_if = "        if: ${{ !cancelled() && inputs.buildrules-version == '' }}\n";
const actions_build = actions_if ++ "        run: ./buck2 build --console simple -c buildrules_re.mode=local --out ci-audit-actions //engine/audit_actions:audit-actions\n";
const actions_chmod = actions_if ++ "        run: chmod +x ci-audit-actions\n";
const actions_bxl = actions_if ++ "        run: ./ci-audit-actions --bxl > ci/audit_actions.bxl\n";
const actions_buck2 = actions_if ++ "        run: ./buck2 bxl -c buildrules_re.mode=local //ci:audit_actions.bxl:main > \"$RUNNER_TEMP/actions.txt\"\n";

fn has(hay: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, hay, needle) != null;
}

fn sameSet(got: []const []const u8, want: []const []const u8) bool {
    if (got.len != want.len) return false;
    for (want) |w| {
        var seen = false;
        for (got) |g| {
            if (std.mem.eql(u8, g, w)) seen = true;
        }
        if (!seen) return false;
    }
    return true;
}

/// The value of `key = "..."` in a Starlark or TOML text (the first one), or null.
fn quoted(text: []const u8, key: []const u8) ?[]const u8 {
    var buf: [64]u8 = undefined;
    const open = std.fmt.bufPrint(&buf, "{s} = \"", .{key}) catch return null;
    return wc.between(text, open, "\"");
}

/// The pins the workflow's prelude must equal: the archive of engine/rules_toml/BUCK and the commit RULES.toml pins for the cell `prelude`.
pub const Pins = struct { archive_url: []const u8, archive_sha256: []const u8, commit: []const u8 };

pub fn pins(archive_buck: []const u8, rules_toml: []const u8) ?Pins {
    const section = std.mem.indexOf(u8, rules_toml, "[external_cells.prelude]") orelse return null;
    return .{
        .archive_url = quoted(archive_buck, "url") orelse return null,
        .archive_sha256 = quoted(archive_buck, "_SHA256") orelse return null,
        .commit = quoted(rules_toml[section..], "commit") orelse return null,
    };
}

/// The steps of the text `wf`, each from its `- ` line to the next.
fn steps(a: std.mem.Allocator, wf: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).init(a);
    var from: ?usize = null;
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, wf, pos, "\n      - ")) |i| {
        if (from) |s| try out.append(wf[s..i]);
        from = i;
        pos = i + 1;
    }
    if (from) |s| try out.append(wf[s..]);
    return out.toOwnedSlice();
}

/// Every `run:` is one command on its line (rule B4) with no `${{ }}` in it.
fn runLines(a: std.mem.Allocator, f: *Findings, wf: []const u8) !void {
    var it = std.mem.splitScalar(u8, wf, '\n');
    while (it.next()) |raw| {
        var l = std.mem.trimLeft(u8, raw, " ");
        if (std.mem.startsWith(u8, l, "- ")) l = std.mem.trimLeft(u8, l[2..], " ");
        if (!std.mem.startsWith(u8, l, "run:")) continue;
        const v = std.mem.trim(u8, l["run:".len..], " \r");
        if (v.len == 0 or v[0] == '|' or v[0] == '>') {
            try add(a, f, "{s}: a `run:` is a block of lines, not one command: {s}", .{ file, std.mem.trim(u8, raw, " ") });
            continue;
        }
        for ([_][]const u8{ "&&", "||", ";", " | " }) |join| {
            if (has(v, join)) try add(a, f, "{s}: a `run:` joins commands with `{s}`: {s}", .{ file, join, v });
        }
        if (has(v, "${{")) try add(a, f, "{s}: a `run:` expands an expression into the script (pass it through `env:`): {s}", .{ file, v });
    }
}

/// Everything wrong with `raw` (compare-nodes.yml), given tools/buck2 (the dotslash file), engine/rules_toml/BUCK and RULES.toml.
pub fn check(a: std.mem.Allocator, raw: []const u8, dotslash: []const u8, archive_buck: []const u8, rules_toml: []const u8) !Findings {
    var f = Findings.init(a);
    const wf = try rc.body(a, raw);

    try wc.noContinueOnError(a, &f, wf);
    try wc.noInlineContext(a, &f, wf);
    try runLines(a, &f, wf);
    try wc.prRunners(a, &f, wf);
    if ((try wc.pinnedUses(a, &f, wf, &.{})) == 0) try add(a, &f, "{s}: no `uses:` line found (this parser is blind)", .{file});
    var uit = std.mem.splitScalar(u8, wf, '\n');
    while (uit.next()) |line| {
        if (rc.usesRepo(line)) |repo| {
            if (!std.mem.startsWith(u8, repo, "actions/")) try add(a, &f, "{s}: the action `{s}` is not allowed (GitHub's own `actions/` actions only)", .{ file, repo });
        }
    }
    if (std.mem.count(u8, wf, "actions/checkout@") != std.mem.count(u8, wf, "persist-credentials: false"))
        try add(a, &f, "{s}: a checkout keeps its credentials (every `actions/checkout` has `persist-credentials: false`)", .{file});

    // Triggers: a day, a person, and a caller's call; nothing a change can start.
    const trig = try rc.triggers(a, wf);
    if (!sameSet(trig, &.{ "schedule", "workflow_dispatch", "workflow_call" })) try add(a, &f, "{s}: the triggers are not exactly `schedule`, `workflow_dispatch` and `workflow_call` (got {d})", .{ file, trig.len });
    for ([_][]const u8{ "pull_request", "workflow_run", "\n  push:", "secrets.", "write-all", "environment:", "id-token" }) |bad| {
        if (has(wf, bad)) try add(a, &f, "{s}: `{s}` is present", .{ file, std.mem.trim(u8, bad, "\n ") });
    }
    const cron = wc.between(wf, "  schedule:\n    - cron: \"", "\"") orelse "";
    var fields = std.mem.tokenizeScalar(u8, cron, ' ');
    var n: usize = 0;
    var daily = true;
    while (fields.next()) |fld| : (n += 1) {
        if (n >= 2 and !std.mem.eql(u8, fld, "*")) daily = false;
    }
    if (n != 5 or !daily or std.mem.count(u8, wf, "- cron: ") != 1) try add(a, &f, "{s}: the schedule is not one daily cron (day of month, month and day of week `*`): `{s}`", .{ file, cron });
    if (!has(wf, call_inputs)) try add(a, &f, "{s}: the call does not take exactly the two optional string inputs `buildrules-version` and `buildrules-sha256`", .{file});

    // The token: the contents, read, at the top and in the one job.
    if (!has(wf, "\npermissions:\n  contents: read\n\n")) try add(a, &f, "{s}: the top-level permissions are not `contents: read` alone", .{file});
    if (has(wf, ": write")) try add(a, &f, "{s}: a write scope is granted", .{file});
    const jobs = try rc.parseJobs(a, wf);
    if (jobs.len != 1 or rc.jobNamed(jobs, "nodes") == null) try add(a, &f, "{s}: the workflow has {d} jobs, not exactly `nodes`", .{ file, jobs.len });
    for (jobs) |*j| {
        if (!j.has_perms) try add(a, &f, "{s}: the job `{s}` does not state its permissions", .{ file, j.name });
        if (j.if_expr != null) try add(a, &f, "{s}: the job `{s}` has a condition that could skip it", .{ file, j.name });
    }
    for (env_lines) |e| {
        if (!has(wf, e)) try add(a, &f, "{s}: the job does not set `{s}`", .{ file, std.mem.trim(u8, e, " \n") });
    }

    // buck2: the pinned release, over any `./buck2` of the checkout, in local mode; the two builds are the command line's and the program's
    // that compares the actions (each held to its place and condition by `order` below).
    try wc.buck2Install(a, &f, wf, dotslash);
    if (!has(wf, decompress)) try add(a, &f, "{s}: buck2 is not decompressed over the checkout's `./buck2` (`{s}`)", .{ file, std.mem.trim(u8, decompress, " \n") });
    if ((try wc.localMode(a, &f, wf)) != 2) try add(a, &f, "{s}: a `./buck2 build` other than the one of the command line and the one of the program that compares the actions", .{file});

    // The command line: this checkout's when no version is given, else the release's, checked and unpacked. Each step of a way holds its condition.
    var own: usize = 0;
    var released: usize = 0;
    for (try steps(a, wf)) |s| {
        const is_own = has(s, "buck-out-${{ runner.os }}-cli-") or has(s, build_cli);
        const is_release = has(s, "BUILDRULES_VERSION/") or has(s, "buildrules-cli.tar.gz");
        if (is_own and !has(s, own_if)) try add(a, &f, "{s}: a step that builds this checkout's command line does not run exactly when no version is given: {s}", .{ file, std.mem.trim(u8, s, "\n ") });
        if (is_release and !has(s, release_if)) try add(a, &f, "{s}: a step that fetches the release does not run exactly when a version is given: {s}", .{ file, std.mem.trim(u8, s, "\n ") });
        own += @intFromBool(is_own);
        released += @intFromBool(is_release);
        if (has(s, own_if) and !is_own) try add(a, &f, "{s}: a step runs only when no version is given, and is not a part of the build of the command line: {s}", .{ file, std.mem.trim(u8, s, "\n ") });
        if (has(s, release_if) and !is_release) try add(a, &f, "{s}: a step runs only when a version is given, and is not a part of the release's download: {s}", .{ file, std.mem.trim(u8, s, "\n ") });
    }
    if (own != 2) try add(a, &f, "{s}: this checkout's command line is not the cache restored and the one build ({d} steps)", .{ file, own });
    if (released != release_steps.len) try add(a, &f, "{s}: the release is not downloaded, checked and unpacked in {d} steps ({d})", .{ file, release_steps.len, released });

    // The prelude: the archive engine/rules_toml/BUCK pins, of the commit RULES.toml pins.
    const p = pins(archive_buck, rules_toml) orelse {
        try add(a, &f, "{s}: engine/rules_toml/BUCK or RULES.toml holds no prelude pin (this parser is blind)", .{file});
        return f;
    };
    if (!has(p.archive_url, p.commit)) try add(a, &f, "{s}: the archive engine/rules_toml/BUCK pins is not of the commit RULES.toml pins for `prelude`", .{file});
    const prelude = try std.fmt.allocPrint(a, "buck2-{s}/prelude", .{p.commit});
    const prelude_steps = [_][]const u8{
        try std.fmt.allocPrint(a, "        run: curl --fail --silent --show-error --location --retry 3 --output \"$RUNNER_TEMP/buck2-source.tar.gz\" {s}\n", .{p.archive_url}),
        try std.fmt.allocPrint(a, "        run: test \"$(sha256sum \"$RUNNER_TEMP/buck2-source.tar.gz\")\" = \"{s}  $RUNNER_TEMP/buck2-source.tar.gz\"\n", .{p.archive_sha256}),
        try std.fmt.allocPrint(a, "        run: tar --extract --gzip --file \"$RUNNER_TEMP/buck2-source.tar.gz\" --directory \"$RUNNER_TEMP\" {s}\n", .{prelude}),
    };
    // actions_if is not a format string: its `${{` and `}}` would print as single braces.
    const actions_compare = try std.mem.concat(a, u8, &.{ actions_if, try std.fmt.allocPrint(a, "        run: ./ci-audit-actions --repo . --against \"$RUNNER_TEMP/actions.txt\" --listed docs/action-differences.md --config buildrules_re.mode=local --cell-dir prelude=\"$RUNNER_TEMP/{s}\" --summary \"$GITHUB_STEP_SUMMARY\" --name \"$REPOSITORY\"\n", .{prelude}) });
    const compare = try std.fmt.allocPrint(a, "        run: '\"$RUNNER_TEMP/buildrules\" check-corpus --repo . --against \"$RUNNER_TEMP/nodes.json\" --listed docs/corpus-differences.md --config buildrules_re.mode=local --cell-dir prelude=\"$RUNNER_TEMP/{s}\" --summary \"$GITHUB_STEP_SUMMARY\" --name \"$REPOSITORY\"'\n", .{prelude});

    // The steps in their order: buck2, the command line (this checkout's, then the release's), the prelude, the query, the comparison, the actions, buck2 stopped.
    const order = [_][]const u8{ decompress, own_if, build_cli, release_if ++ release_steps[0], release_if ++ release_steps[1], release_if ++ release_steps[2], chmod_cli, prelude_steps[0], prelude_steps[1], prelude_steps[2], query, compare, actions_build, actions_chmod, actions_bxl, actions_buck2, actions_compare, kill };
    var at: usize = 0;
    for (order) |m| {
        const i = std.mem.indexOfPos(u8, wf, at, m) orelse {
            try add(a, &f, "{s}: no `{s}` after the step before it (order: buck2, this checkout's command line, the release's, the prelude, the query, the comparison, the actions, buck2 stopped)", .{ file, std.mem.trim(u8, m, " \n") });
            break;
        };
        at = i + m.len;
    }
    if (std.mem.count(u8, wf, " check-corpus ") != 1) try add(a, &f, "{s}: the comparison does not run exactly once", .{file});
    if (std.mem.count(u8, wf, "./ci-audit-actions ") != 2) try add(a, &f, "{s}: the comparison of the actions does not print its script and compare exactly once each", .{file});
    if (std.mem.count(u8, wf, actions_if) != 5) try add(a, &f, "{s}: a step other than the five of the comparison of the actions runs under its condition, or one of them under another", .{file});
    return f;
}

// ---- tests -----------------------------------------------------------------------------------------------------------------------------

fn work(a: std.mem.Allocator, sub: []const u8) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const p = try std.fs.path.join(a, &.{ w, sub });
    return std.fs.cwd().readFileAlloc(a, p, 1 << 20);
}

const Real = struct { wf: []const u8, ds: []const u8, archive: []const u8, rules: []const u8 };

fn real(a: std.mem.Allocator) !Real {
    return .{
        .wf = try work(a, ".github/workflows/compare-nodes.yml"),
        .ds = try work(a, "tools/buck2"),
        .archive = try work(a, "engine/rules_toml/BUCK"),
        .rules = try work(a, "RULES.toml"),
    };
}

fn mutate(a: std.mem.Allocator, text: []const u8, from: []const u8, to: []const u8) ![]u8 {
    const i = std.mem.indexOf(u8, text, from) orelse return error.DefectDidNotApply;
    return std.mem.concat(a, u8, &.{ text[0..i], to, text[i + from.len ..] });
}

fn expectFindingIn(a: std.mem.Allocator, r: Real, wf: []const u8, needle: []const u8) !void {
    const f = try check(a, wf, r.ds, r.archive, r.rules);
    var seen: []const u8 = "";
    for (f.items) |m| {
        if (has(m, needle)) seen = needle;
    }
    if (seen.len == 0) for (f.items) |m| std.debug.print("  finding: {s}\n", .{m});
    try t.expectEqualStrings(needle, seen);
}

fn expectDefect(a: std.mem.Allocator, r: Real, from: []const u8, to: []const u8, needle: []const u8) !void {
    try expectFindingIn(a, r, try mutate(a, r.wf, from, to), needle);
}

test "the real workflow has no findings" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    const f = try check(a, r.wf, r.ds, r.archive, r.rules);
    for (f.items) |m| std.debug.print("compare-nodes.yml finding: {s}\n", .{m});
    try t.expectEqual(@as(usize, 0), f.items.len);
}

test "the parsers are not blind: the real files have the triggers, the job, the steps and the pins the rules read" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    const wf = try rc.body(a, r.wf);
    try t.expectEqual(@as(usize, 3), (try rc.triggers(a, wf)).len);
    try t.expectEqual(@as(usize, 1), (try rc.parseJobs(a, wf)).len);
    try t.expect((try steps(a, wf)).len > 10);
    const p = pins(r.archive, r.rules).?;
    try t.expect(std.mem.startsWith(u8, p.archive_url, "https://github.com/facebook/buck2/archive/"));
    try t.expectEqual(@as(usize, 64), p.archive_sha256.len);
    try t.expect(wc.isHex40(p.commit));
    try t.expect(pins(r.archive, "[cells]\n") == null);
    try t.expect(pins("x = 1\n", r.rules) == null);
    try t.expectEqual(@as(usize, 0), (try steps(a, "    runs-on: ubuntu-latest\n")).len);
}

test "a trigger a change can start, a schedule that is not one daily cron, or a call's inputs changed, is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    try expectDefect(a, r, "on:\n  schedule:", "on:\n  pull_request:\n  schedule:", "triggers are not exactly");
    try expectDefect(a, r, "on:\n  schedule:", "on:\n  pull_request:\n  schedule:", "`pull_request` is present");
    try expectDefect(a, r, "on:\n  schedule:", "on:\n  push:\n    branches: [main]\n  schedule:", "`push:` is present");
    try expectDefect(a, r, "  workflow_dispatch:\n", "  workflow_run:\n", "triggers are not exactly");
    try expectDefect(a, r, "    - cron: \"41 4 * * *\"", "    - cron: \"41 4 * * 1\"", "not one daily cron");
    try expectDefect(a, r, "    - cron: \"41 4 * * *\"", "    - cron: \"41 4 * *\"", "not one daily cron");
    try expectDefect(a, r, "    - cron: \"41 4 * * *\"\n", "    - cron: \"41 4 * * *\"\n    - cron: \"41 16 * * *\"\n", "not one daily cron");
    try expectDefect(a, r, "  schedule:\n    - cron: \"", "  schedule:\n    - crons: \"", "not one daily cron");
    try expectDefect(a, r, "        required: false\n        default: \"\"\n      buildrules-sha256:", "        required: true\n      buildrules-sha256:", "two optional string inputs");
    try expectDefect(a, r, "      buildrules-sha256:\n", "      sha256:\n", "two optional string inputs");
}

test "a token with more than it needs, a job added or skipped, or a value not passed through env, is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    try expectDefect(a, r, "permissions:\n  contents: read\n\njobs", "permissions:\n  contents: write\n\njobs", "top-level permissions are not");
    try expectDefect(a, r, "permissions:\n  contents: read\n\njobs", "permissions:\n  contents: write\n\njobs", "a write scope is granted");
    try expectDefect(a, r, "    permissions:\n      contents: read\n    env:", "    permissions:\n      contents: read\n      id-token: write\n    env:", "`id-token` is present");
    try expectDefect(a, r, "    permissions:\n      contents: read\n    env:", "    env:", "does not state its permissions");
    try expectDefect(a, r, "    timeout-minutes: 180\n", "    timeout-minutes: 180\n    environment: farm\n", "`environment:` is present");
    try expectDefect(a, r, "    timeout-minutes: 180\n", "    timeout-minutes: 180\n    if: ${{ github.ref == 'refs/heads/main' }}\n", "condition that could skip it");
    try expectDefect(a, r, "\njobs:\n", "\njobs:\n  other:\n    runs-on: ubuntu-latest\n    permissions:\n      contents: read\n    steps:\n      - run: true\n", "not exactly `nodes`");
    try expectDefect(a, r, "      REPOSITORY: ${{ github.repository }}\n", "      REPOSITORY: ${{ secrets.NAME }}\n", "`secrets.` is present");
    try expectDefect(a, r, "      BUILDRULES_SHA256: ${{ inputs.buildrules-sha256 }}\n", "", "does not set `BUILDRULES_SHA256");
    try expectDefect(a, r, "--name \"$REPOSITORY\"", "--name \"${{ github.repository }}\"", "expands an expression into the script");
}

test "a runner that is not hosted linux x86_64, an action not pinned or not allowed, a checkout with credentials, or a continue-on-error is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    try expectDefect(a, r, "    runs-on: ubuntu-latest\n", "    runs-on: macos-15\n", "macos-15");
    try expectDefect(a, r, "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1", "actions/checkout@v7", "not pinned to a full commit");
    try expectDefect(a, r, "uses: actions/checkout@", "uses: someone/checkout@", "is not allowed");
    try expectDefect(a, r, "        with:\n          persist-credentials: false\n", "", "keeps its credentials");
    try expectDefect(a, r, "    timeout-minutes: 180\n", "    timeout-minutes: 180\n    continue-on-error: true\n", "`continue-on-error` is set");
    try expectFindingIn(a, r, "name: x\n", "no `uses:` line found");
}

test "a step that is not one command is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    try expectDefect(a, r, "        run: chmod +x buck2\n", "        run: |\n          chmod +x buck2\n", "is a block of lines");
    try expectDefect(a, r, "        run: chmod +x buck2\n", "        run: chmod +x buck2 && ./buck2 --version\n", "joins commands with `&&`");
    try expectDefect(a, r, "        run: chmod +x buck2\n", "        run: chmod +x buck2 || true\n", "joins commands with `||`");
    try expectDefect(a, r, "        run: chmod +x buck2\n", "        run: chmod +x buck2; true\n", "joins commands with `;`");
    try expectDefect(a, r, "        run: chmod +x buck2\n", "        run: sha256sum buck2.zst | tee x\n", "joins commands with ` | `");
}

test "a buck2 that is not the pinned release, not written over the checkout's, outside local mode, or a second build, is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    try expectDefect(a, r, "51d209f834c3", "41d209f834c3", "sha256 pinned");
    try expectDefect(a, r, "download/2026-11-15/", "download/2026-11-16/", "url pinned");
    try expectDefect(a, r, "--quiet --force buck2.zst", "--quiet buck2.zst", "not decompressed over the checkout's");
    try expectDefect(a, r, "uquery -c buildrules_re.mode=local --output-all-attributes", "uquery --output-all-attributes", "does not pass `-c buildrules_re.mode=local`");
    try expectDefect(a, r, "--config buildrules_re.mode=local --cell-dir", "--cell-dir", "evaluates the packages without");
    try expectDefect(a, r, query, query ++ "      - run: ./buck2 build --console simple -c buildrules_re.mode=local //engine/rules_toml:buck2\n", "other than the one of the command line");
}

test "the command line from anywhere else, or a step of one way under the other's condition, is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    // this checkout's build without its condition, under the other's, or of another target
    try expectDefect(a, r, own_if ++ build_cli, build_cli, "does not run exactly when no version is given");
    try expectDefect(a, r, own_if ++ build_cli, release_if ++ build_cli, "does not run exactly when no version is given");
    try expectDefect(a, r, own_if ++ "        uses: actions/cache/restore@", "        uses: actions/cache/restore@", "does not run exactly when no version is given");
    try expectDefect(a, r, "//cli:buildrules_linux_x86_64", "//cli:buildrules", "the cache restored and the one build");
    // the release without its condition, from another address, without its sha256, or not unpacked
    try expectDefect(a, r, release_if ++ release_steps[0], release_steps[0], "does not run exactly when a version is given");
    try expectDefect(a, r, release_if ++ release_steps[1], own_if ++ release_steps[1], "does not run exactly when a version is given");
    try expectDefect(a, r, "https://github.com/komira-ai/buildrules/releases/download/", "https://example.invalid/buildrules/releases/download/", "no `if: ${{ inputs.buildrules-version != '' }}\n        run: curl");
    try expectDefect(a, r, "= \"$BUILDRULES_SHA256  $RUNNER_TEMP", "= \"$(cat \"$RUNNER_TEMP/buildrules-cli.tar.gz.sha256\")  $RUNNER_TEMP", "no `if: ${{ inputs.buildrules-version != '' }}\n        run: test");
    try expectDefect(a, r, release_if ++ release_steps[2], "", "downloaded, checked and unpacked in 3 steps");
    // a step of neither way under one of the conditions
    try expectDefect(a, r, chmod_cli, "      - name: x\n" ++ release_if ++ "        run: true\n" ++ chmod_cli, "is not a part of the release's download");
    try expectDefect(a, r, chmod_cli, "      - name: x\n" ++ own_if ++ "        run: true\n" ++ chmod_cli, "is not a part of the build of the command line");
    try expectDefect(a, r, chmod_cli, "", "no `- run: chmod +x");
}

test "a prelude other than the one Buck2 bundles, or the comparison changed or moved, is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    const p = pins(r.archive, r.rules).?;
    try expectDefect(a, r, p.archive_sha256, "0" ** 64, "no `run: test \"$(sha256sum \"$RUNNER_TEMP/buck2-source.tar.gz\")");
    try expectDefect(a, r, p.archive_url, "https://example.invalid/buck2.tar.gz", "no `run: curl --fail --silent --show-error --location --retry 3 --output \"$RUNNER_TEMP/buck2-source.tar.gz\"");
    try expectDefect(a, r, "buck2-5b3b13d3eacefe325bf971369197e33c5f4b3968/prelude\n", "buck2-5b3b13d3eacefe325bf971369197e33c5f4b3968\n", "no `run: tar --extract --gzip --file \"$RUNNER_TEMP/buck2-source.tar.gz\"");
    // the pins disagree: an archive of another commit than RULES.toml's
    try expectFindingIn(a, .{ .wf = r.wf, .ds = r.ds, .archive = try mutate(a, r.archive, p.commit, "0" ** 40), .rules = r.rules }, r.wf, "not of the commit RULES.toml pins");
    try expectFindingIn(a, .{ .wf = r.wf, .ds = r.ds, .archive = r.archive, .rules = "" }, r.wf, "holds no prelude pin");
    // the comparison without the page, the summary or the name, or with another prelude
    try expectDefect(a, r, " --listed docs/corpus-differences.md", "", "no `run: '\"$RUNNER_TEMP/buildrules\" check-corpus");
    try expectDefect(a, r, " --summary \"$GITHUB_STEP_SUMMARY\"", "", "no `run: '\"$RUNNER_TEMP/buildrules\" check-corpus");
    try expectDefect(a, r, " --name \"$REPOSITORY\"", "", "no `run: '\"$RUNNER_TEMP/buildrules\" check-corpus");
    try expectDefect(a, r, "--cell-dir prelude=\"$RUNNER_TEMP/buck2-", "--cell-dir prelude=\"$RUNNER_TEMP/other-", "no `run: '\"$RUNNER_TEMP/buildrules\" check-corpus");
    try expectDefect(a, r, "--json '//...' >", "--json '//ci/...' >", "no `run: ./buck2 uquery");
    // twice, or before the query, or buck2 left running
    try expectDefect(a, r, kill, "        run: '\"$RUNNER_TEMP/buildrules\" check-corpus --repo .'\n" ++ kill, "does not run exactly once");
    const q_at = std.mem.indexOf(u8, r.wf, "      - name: Buck2's targets of this checkout\n").?;
    const c_at = std.mem.indexOf(u8, r.wf, "      # The count is the last line").?;
    const k_at = std.mem.indexOf(u8, r.wf, "      - name: Stop buck2\n").?;
    const swapped = try std.mem.concat(a, u8, &.{ r.wf[0..q_at], r.wf[c_at..k_at], r.wf[q_at..c_at], r.wf[k_at..] });
    try expectFindingIn(a, r, swapped, "no `run: '\"$RUNNER_TEMP/buildrules\" check-corpus");
    try expectDefect(a, r, kill, "        run: ./buck2 kill\n", "no `if: always()");
}

test "the comparison of the actions changed, moved, run twice, run in a caller's repository or after the nodes' comparison only when it passed, is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    const compare_run = "./ci-audit-actions --repo . --against";
    // without the page, the summary or the name, with another prelude, or the engine in another mode than Buck2's analysis
    try expectDefect(a, r, " --listed docs/action-differences.md", "", "no `if: ${{ !cancelled() && inputs.buildrules-version == '' }}\n        run: ./ci-audit-actions --repo .");
    try expectDefect(a, r, "--listed docs/action-differences.md --config buildrules_re.mode=local", "--listed docs/action-differences.md", "./ci-audit-actions --repo .");
    try expectDefect(a, r, compare_run, "./ci-audit-actions --repo x --against", "./ci-audit-actions --repo .");
    // Buck2's side over part of the checkout, or outside local mode
    try expectDefect(a, r, "./ci-audit-actions --bxl >", "./ci-audit-actions --bxl --sample engine/audit_actions/action_sample.txt >", "no `if: ${{ !cancelled() && inputs.buildrules-version == '' }}\n        run: ./ci-audit-actions --bxl");
    // the program not built, built from another target, or not made executable before it runs
    try expectDefect(a, r, actions_build, "", "no `if: ${{ !cancelled() && inputs.buildrules-version == '' }}\n        run: ./buck2 build --console simple -c buildrules_re.mode=local --out ci-audit-actions");
    try expectDefect(a, r, "--out ci-audit-actions //engine/audit_actions:audit-actions", "--out ci-audit-actions //cli:buildrules_linux_x86_64", "no `if: ${{ !cancelled() && inputs.buildrules-version == '' }}\n        run: ./buck2 build --console simple -c buildrules_re.mode=local --out ci-audit-actions");
    try expectDefect(a, r, actions_chmod, "", "no `if: ${{ !cancelled() && inputs.buildrules-version == '' }}\n        run: chmod +x ci-audit-actions");
    try expectDefect(a, r, "./buck2 bxl -c buildrules_re.mode=local //ci:audit_actions", "./buck2 bxl //ci:audit_actions", "does not pass `-c buildrules_re.mode=local`");
    // under the condition of this checkout's command line (skipped when the nodes' comparison fails), or in a caller's repository too
    try expectDefect(a, r, "        if: ${{ !cancelled() && inputs.buildrules-version == '' }}\n        run: ./buck2 bxl", own_if ++ "        run: ./buck2 bxl", "is not a part of the build of the command line");
    try expectDefect(a, r, "        if: ${{ !cancelled() && inputs.buildrules-version == '' }}\n        run: ./buck2 bxl", "        if: ${{ !cancelled() }}\n        run: ./buck2 bxl", "runs under its condition, or one of them under another");
    // the condition on another step
    try expectDefect(a, r, "      - name: Stop buck2\n", "      - name: Stop buck2\n" ++ actions_if, "runs under its condition, or one of them under another");
    // twice, or after buck2 is stopped
    try expectDefect(a, r, kill, "        run: ./ci-audit-actions --repo .\n" ++ kill, "does not print its script and compare exactly once each");
    const s_at = std.mem.indexOf(u8, r.wf, "      # The actions of every target").?;
    const k_at = std.mem.indexOf(u8, r.wf, "      - name: Stop buck2\n").?;
    const e_at = std.mem.indexOf(u8, r.wf[k_at..], "./buck2 kill\n").? + k_at + "./buck2 kill\n".len;
    const swapped = try std.mem.concat(a, u8, &.{ r.wf[0..s_at], r.wf[k_at..e_at], "\n", r.wf[s_at..k_at], r.wf[e_at..] });
    try expectFindingIn(a, r, swapped, "no `if: always()");
}
