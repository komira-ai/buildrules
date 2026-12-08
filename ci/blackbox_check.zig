//! The blackbox workflow (.github/workflows/blackbox.yml) is what its header says it is: every day, by hand, and when release.yml calls it before the archive of a
//! release (never on a pull request or a push), on a linux runner, it joins the farm with its macOS workers and `stage blackbox` runs the tests labelled
//! `blackbox-scheduled` there; while the farm or those workers are not configured it tests nothing and FAILS, naming the variables, so that no release is made
//! untested and no day's run is quietly green. A pure function of the text, so each rule is tested against an edited copy of the file as well as against the real
//! files (the zig_test's `data`, under BUILDRULES_TEST_WORK). The rules shared with the other workflows are workflow_check.zig's.
//!
//! What the rules catch:
//!  - a trigger that a change can start: the triggers are exactly `schedule` (one daily cron), `workflow_dispatch` and `workflow_call` (with the one string input
//!    `number`, required), and the file never names a pull request or a push;
//!  - a token with more than it needs: `contents: read` at the top, `id-token: write` in the farm job alone (the farm's network trusts that token), no secret, no
//!    environment;
//!  - a runner that is not hosted linux x86_64, an action not pinned by commit or not GitHub's own, a buck2 that is not the release pinned in tools/buck2, a
//!    buck2 command of this file outside local mode (the tests are the stage tool's, on the farm; nothing is tested on the runner);
//!  - the farm joined some other way: the farm-connect action checked out of the repository and commit FARM_CONNECT_REPO and FARM_CONNECT_REF name, its own
//!    directory alone, checked by `stage action-ref` before it runs, given the macOS worker set and host identities;
//!  - the two runs: `stage blackbox` with the pins exactly when no release number is given, and, exactly when one is, `stage blackbox` told the release's number
//!    (`--release-version "$NUMBER"`), so the command lines under test are the ones built in the same build with that version stamped in; no artifact is
//!    downloaded and no candidate or release address is passed, because nothing published is needed before the release;
//!  - a step that is not one command (a `run:` block, or commands joined by `&&`, `||`, `;` or a pipe);
//!  - the switch: the farm job runs exactly when its four variables are set, the other job exactly when one is not, and that one says so with an error and then
//!    fails, in two steps with no condition of their own, and builds nothing: a farm-less configuration never skips.
const std = @import("std");
const wc = @import("workflow_check.zig");
const rc = @import("release_check.zig");
const t = std.testing;

const Findings = wc.Findings;
const add = wc.add;

const file = "blackbox.yml";
const farm_action = "./farm-action/.github/actions/farm-connect";

/// The four variables the farm job needs, set and not set.
const configured = "${{ vars.FARM_ADDRESS != '' && vars.FARM_CONNECT_REF != '' && vars.FARM_DARWIN_ARM64_PROPERTIES != '' && vars.FARM_DARWIN_MACOS_HOSTS != '' }}";
const not_configured = "${{ vars.FARM_ADDRESS == '' || vars.FARM_CONNECT_REF == '' || vars.FARM_DARWIN_ARM64_PROPERTIES == '' || vars.FARM_DARWIN_MACOS_HOSTS == '' }}";
/// The two runs: the pins (every day, by hand), and the release's number (called by release.yml with the number it planned).
const daily_if = "        if: ${{ inputs.number == '' }}\n";
const release_if = "        if: ${{ inputs.number != '' }}\n";

/// The input of the call, as release.yml gives it.
const call_inputs =
    "  workflow_call:\n" ++
    "    inputs:\n" ++
    "      number:\n" ++
    "        description: the version release.yml planned (MAJOR.MINOR.PATCH); the tests run the command lines built with it stamped in\n" ++
    "        type: string\n" ++
    "        required: true\n\n";

/// The stage command of both runs, and what only the release's run adds: the version the command lines under test are stamped with.
const stage_run = "run: '\"$RUNNER_TEMP/stage\" blackbox --root \"$GITHUB_WORKSPACE\" --buck2 \"$GITHUB_WORKSPACE/buck2\" --farm-config \"$HOME/.buckconfig.d/farm.buckconfig\" --summary \"$GITHUB_STEP_SUMMARY\"";
const release_args = " --release-version \"$NUMBER\"'";
/// The step that tells what is wrong, and the step that fails the job; no other step of `not_configured` is allowed.
const error_notice = "::error title=blackbox::";
const fail_line = "        run: exit 1";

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

/// The text of the job `name` as it is written (its lines keep their indentation), from its header to the next job's, or "" when there is none.
fn jobBlock(wf: []const u8, name: []const u8) []const u8 {
    var buf: [64]u8 = undefined;
    const header = std.fmt.bufPrint(&buf, "\n  {s}:\n", .{name}) catch return "";
    const s = std.mem.indexOf(u8, wf, header) orelse return "";
    var pos = s + header.len;
    while (std.mem.indexOfPos(u8, wf, pos, "\n  ")) |i| {
        const c = if (i + 3 < wf.len) wf[i + 3] else ' ';
        if (c != ' ' and c != '\n' and c != '#') return wf[s..i];
        pos = i + 1;
    }
    return wf[s..];
}

/// The steps of a job's text, each from its `- ` line to the next.
fn steps(a: std.mem.Allocator, jt: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).init(a);
    var from: ?usize = null;
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, jt, pos, "\n      - ")) |i| {
        if (from) |s| try out.append(jt[s..i]);
        from = i;
        pos = i + 1;
    }
    if (from) |s| try out.append(jt[s..]);
    return out.toOwnedSlice();
}

/// The steps that hold `needle`.
fn stepsWith(a: std.mem.Allocator, jt: []const u8, needle: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).init(a);
    for (try steps(a, jt)) |s| {
        if (has(s, needle)) try out.append(s);
    }
    return out.toOwnedSlice();
}

/// Every `run:` of the workflow is one command on its line: no block (`|`, `>`), and no `&&`, `||`, `;` or ` | ` joining commands (rule B4).
fn oneCommandSteps(a: std.mem.Allocator, f: *Findings, wf: []const u8) !void {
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
    }
}

/// Everything wrong with `raw` (blackbox.yml), given tools/buck2 (the dotslash file).
pub fn check(a: std.mem.Allocator, raw: []const u8, dotslash: []const u8) !Findings {
    var f = Findings.init(a);
    const wf = try rc.body(a, raw);

    try wc.noContinueOnError(a, &f, wf);
    try wc.noInlineContext(a, &f, wf);
    try oneCommandSteps(a, &f, wf);
    try wc.prRunners(a, &f, wf);
    const uses = try wc.pinnedUses(a, &f, wf, &.{farm_action});
    if (uses == 0) try add(a, &f, "{s}: no `uses:` line found (this parser is blind)", .{file});
    var uit = std.mem.splitScalar(u8, wf, '\n');
    while (uit.next()) |line| {
        if (rc.usesRepo(line)) |repo| {
            if (!std.mem.startsWith(u8, repo, "actions/") and !std.mem.eql(u8, repo, farm_action))
                try add(a, &f, "{s}: the action `{s}` is not allowed (GitHub's own `actions/` actions and the farm-connect action checked out at FARM_CONNECT_REF)", .{ file, repo });
        }
    }
    if (std.mem.count(u8, wf, "actions/checkout@") != std.mem.count(u8, wf, "persist-credentials: false"))
        try add(a, &f, "{s}: a checkout keeps its credentials (every `actions/checkout` has `persist-credentials: false`)", .{file});

    // Triggers: a day, a person, and the release's call; nothing a change can start.
    const trig = try rc.triggers(a, wf);
    if (!sameSet(trig, &.{ "schedule", "workflow_dispatch", "workflow_call" })) try add(a, &f, "{s}: the triggers are not exactly `schedule`, `workflow_dispatch` and `workflow_call` (got {d}): the farm's tests are not a change's", .{ file, trig.len });
    for ([_][]const u8{ "pull_request", "workflow_run", "\n  push:", "secrets.", "write-all", "environment:" }) |bad| {
        if (has(wf, bad)) try add(a, &f, "{s}: `{s}` is present", .{ file, std.mem.trim(u8, bad, "\n ") });
    }
    if (!has(wf, "  schedule:\n    - cron: \"")) {
        try add(a, &f, "{s}: no `schedule` with a cron entry", .{file});
    } else {
        const cron = wc.between(wf, "- cron: \"", "\"") orelse "";
        var fields = std.mem.tokenizeScalar(u8, cron, ' ');
        var n: usize = 0;
        var daily = true;
        while (fields.next()) |fld| : (n += 1) {
            if (n >= 2 and !std.mem.eql(u8, fld, "*")) daily = false;
        }
        if (n != 5 or !daily) try add(a, &f, "{s}: the cron `{s}` is not daily (day of month, month and day of week must be `*`)", .{ file, cron });
        if (std.mem.count(u8, wf, "- cron: ") != 1) try add(a, &f, "{s}: the schedule has other than one cron", .{file});
    }
    if (!has(wf, call_inputs)) try add(a, &f, "{s}: the call does not take exactly the one input `number`, a required string, as release.yml gives it", .{file});
    // Nothing published is needed before a release: no artifact is downloaded, no candidate or release address is passed.
    for ([_][]const u8{ "download-artifact", "--candidate", "--release-url", "inputs.dist" }) |bad| {
        if (has(wf, bad)) try add(a, &f, "{s}: `{s}` is present: before a release nothing published exists, the tests run the command lines built with the planned version", .{ file, bad });
    }

    // The token: the contents at the top; the id-token in the farm job alone.
    if (!has(wf, "\npermissions:\n  contents: read\n\n")) try add(a, &f, "{s}: the top-level permissions are not `contents: read` alone", .{file});
    if (std.mem.count(u8, wf, ": write") != 1 or std.mem.count(u8, wf, "id-token: write") != 1) try add(a, &f, "{s}: a write scope other than the farm job's one `id-token: write`", .{file});

    // Two jobs, each under the exact condition of the variables.
    const jobs = try rc.parseJobs(a, wf);
    if (jobs.len != 2) try add(a, &f, "{s}: the workflow has {d} jobs, not exactly `not_configured` and `blackbox`", .{ file, jobs.len });
    for (jobs) |*j| {
        if (!j.has_perms) try add(a, &f, "{s}: the job `{s}` does not state its permissions", .{ file, j.name });
    }
    if (rc.jobNamed(jobs, "not_configured")) |j| {
        const jt = jobBlock(wf, "not_configured");
        if (j.if_expr == null or !std.mem.eql(u8, j.if_expr.?, not_configured)) try add(a, &f, "{s}: the job `not_configured` does not run exactly when one of the four variables is empty (`if: {s}`)", .{ file, not_configured });
        if (rc.permLevel(j, "id-token") != null) try add(a, &f, "{s}: the job `not_configured` holds an id-token", .{file});
        // A farm-less configuration fails: one step says what is not set (an error, not a notice), the next one fails the job, and neither has a condition that
        // could skip it.
        const nc_steps = try steps(a, jt);
        const says = try stepsWith(a, jt, error_notice);
        // The failing step is the one whose last line is `run: exit 1` (a step's text ends where the next one begins, with no newline).
        var fails_list = std.ArrayList([]const u8).init(a);
        for (nc_steps) |st| {
            if (std.mem.endsWith(u8, std.mem.trimRight(u8, st, "\n"), fail_line)) try fails_list.append(st);
        }
        const fails = fails_list.items;
        if (says.len != 1) try add(a, &f, "{s}: the job `not_configured` does not say in one `::error title=blackbox::` step that nothing was tested", .{file});
        if (fails.len != 1) try add(a, &f, "{s}: the job `not_configured` has no step `run: exit 1` that fails it", .{file});
        if (says.len == 1 and fails.len == 1 and (nc_steps.len != 2 or !std.mem.eql(u8, nc_steps[0], says[0]) or !std.mem.eql(u8, nc_steps[1], fails[0])))
            try add(a, &f, "{s}: the job `not_configured` is not exactly the step that says what is not set and then the step that fails", .{file});
        if (has(jt, "::notice") or has(jt, "::warning")) try add(a, &f, "{s}: the job `not_configured` only notices: a farm-less configuration must fail, not skip", .{file});
        if (has(jt, "        if:") or has(jt, "continue-on-error")) try add(a, &f, "{s}: a step of the job `not_configured` has a condition that could skip the failure", .{file});
        if (has(jt, "./buck2") or has(jt, "stage\"")) try add(a, &f, "{s}: the job `not_configured` builds or tests something", .{file});
    } else try add(a, &f, "{s}: the job `not_configured` is missing", .{file});

    if (rc.jobNamed(jobs, "blackbox")) |j| {
        const jt = jobBlock(wf, "blackbox");
        if (j.if_expr == null or !std.mem.eql(u8, j.if_expr.?, configured)) try add(a, &f, "{s}: the job `blackbox` does not run exactly when the four variables are set (`if: {s}`)", .{ file, configured });
        const idt = rc.permLevel(j, "id-token");
        if (idt == null or !std.mem.eql(u8, idt.?, "write")) try add(a, &f, "{s}: the job `blackbox` does not hold `id-token: write`, which joining the farm's network needs", .{file});
        // the farm is joined as farm-macos.yml joins it, then the pins' run, then the release's run, in this order
        const markers = [_][]const u8{
            "--out \"$RUNNER_TEMP/stage\" //tools/stage:stage\n",
            "repository: ${{ vars.FARM_CONNECT_REPO }}\n          ref: ${{ vars.FARM_CONNECT_REF }}\n          path: farm-action\n          sparse-checkout: .github/actions/farm-connect\n          sparse-checkout-cone-mode: false\n",
            "\"$RUNNER_TEMP/stage\" action-ref --dir farm-action --ref \"$CONNECT_REF\"",
            "uses: " ++ farm_action ++ "\n",
            daily_if ++ "        " ++ stage_run ++ "'\n",
            release_if ++ "        " ++ stage_run ++ release_args ++ "\n",
        };
        var at: usize = 0;
        for (markers) |m| {
            const i = std.mem.indexOfPos(u8, jt, at, m);
            if (i == null) {
                try add(a, &f, "{s}: the job `blackbox` has no `{s}` after the step before it (order: the stage tool, the checkout of the action's directory alone, action-ref, farm-connect, the run with the pins when no number is given, the run with the release's version when one is)", .{ file, std.mem.trimRight(u8, m, "\n") });
                break;
            }
            at = i.?;
        }
        if ((try stepsWith(a, jt, "\"$RUNNER_TEMP/stage\" blackbox ")).len != 2) try add(a, &f, "{s}: the job `blackbox` does not run `stage blackbox` exactly twice, once with the pins and once with the release's version", .{file});
        if (!has(jt, "      CONNECT_REF: ${{ vars.FARM_CONNECT_REF }}\n")) try add(a, &f, "{s}: the job `blackbox` does not give action-ref the commit FARM_CONNECT_REF names", .{file});
        if (!has(jt, "      NUMBER: ${{ inputs.number }}\n")) try add(a, &f, "{s}: the job `blackbox` does not give the release's run the number release.yml passed (`NUMBER: ${{{{ inputs.number }}}}`)", .{file});
        for ([_][]const u8{
            "farm-properties: ${{ vars.FARM_LINUX_X86_64_PROPERTIES }}\n",
            "darwin-properties: ${{ vars.FARM_DARWIN_ARM64_PROPERTIES }}\n",
            "darwin-macos-hosts: ${{ vars.FARM_DARWIN_MACOS_HOSTS }}\n",
        }) |input| {
            if (!has(jt, input)) try add(a, &f, "{s}: the farm-connect step is not given `{s}`", .{ file, std.mem.trimRight(u8, input, "\n") });
        }
    } else try add(a, &f, "{s}: the job `blackbox` is missing", .{file});

    // The buck2 of this file builds the stage tool on the runner, in local mode, with the pinned release; the tests are the stage tool's, on the farm.
    if ((try wc.localMode(a, &f, wf)) == 0) try add(a, &f, "{s}: no `./buck2 build` command found", .{file});
    try wc.buck2Install(a, &f, wf, dotslash);
    return f;
}

// ---- tests -----------------------------------------------------------------------------------------------------------------------------

fn work(a: std.mem.Allocator, sub: []const u8) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const p = try std.fs.path.join(a, &.{ w, sub });
    return std.fs.cwd().readFileAlloc(a, p, 1 << 20);
}

const Real = struct { wf: []const u8, ds: []const u8 };

fn real(a: std.mem.Allocator) !Real {
    return .{ .wf = try work(a, ".github/workflows/blackbox.yml"), .ds = try work(a, "tools/buck2") };
}

fn mutate(a: std.mem.Allocator, text: []const u8, from: []const u8, to: []const u8) ![]u8 {
    const i = std.mem.indexOf(u8, text, from) orelse return error.DefectDidNotApply;
    return std.mem.concat(a, u8, &.{ text[0..i], to, text[i + from.len ..] });
}

fn expectFinding(a: std.mem.Allocator, r: Real, wf: []const u8, needle: []const u8) !void {
    const f = try check(a, wf, r.ds);
    // a finding that holds the needle, else the test fails and prints the needle against the empty string
    var seen: []const u8 = "";
    for (f.items) |m| {
        if (has(m, needle)) seen = needle;
    }
    if (seen.len == 0) for (f.items) |m| std.debug.print("  finding: {s}\n", .{m});
    try t.expectEqualStrings(needle, seen);
}

fn expectDefect(a: std.mem.Allocator, r: Real, from: []const u8, to: []const u8, needle: []const u8) !void {
    try expectFinding(a, r, try mutate(a, r.wf, from, to), needle);
}

test "the real workflow has no findings" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    const f = try check(a, r.wf, r.ds);
    for (f.items) |m| std.debug.print("blackbox.yml finding: {s}\n", .{m});
    try t.expectEqual(@as(usize, 0), f.items.len);
}

test "the parsers are not blind: the real file has the triggers, the jobs and the steps the rules read" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    const wf = try rc.body(a, r.wf);
    try t.expectEqual(@as(usize, 3), (try rc.triggers(a, wf)).len);
    try t.expectEqual(@as(usize, 2), (try rc.parseJobs(a, wf)).len);
    const nc = jobBlock(wf, "not_configured");
    try t.expectEqual(@as(usize, 2), (try steps(a, nc)).len);
    try t.expectEqual(@as(usize, 1), (try stepsWith(a, nc, error_notice)).len);
    try t.expectEqual(@as(usize, 1), (try stepsWith(a, nc, fail_line ++ "\n")).len);
    const bb = jobBlock(wf, "blackbox");
    try t.expect(std.mem.startsWith(u8, bb, "\n  blackbox:\n"));
    try t.expectEqual(@as(usize, 2), (try stepsWith(a, bb, "\"$RUNNER_TEMP/stage\" blackbox ")).len);
    try t.expectEqual(@as(usize, 1), (try stepsWith(a, bb, release_args)).len);
    try t.expectEqualStrings("", jobBlock(wf, "none"));
    try t.expectEqual(@as(usize, 0), (try steps(a, "    runs-on: ubuntu-latest\n")).len);
}

test "a trigger a change can start, a schedule that is not one daily cron, or a call's input other than the one `number`, is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    try expectDefect(a, r, "on:\n  schedule:", "on:\n  pull_request:\n  schedule:", "triggers are not exactly");
    try expectDefect(a, r, "on:\n  schedule:", "on:\n  pull_request:\n  schedule:", "`pull_request` is present");
    try expectDefect(a, r, "on:\n  schedule:", "on:\n  push:\n    branches: [main]\n  schedule:", "`push:` is present");
    try expectDefect(a, r, "  workflow_dispatch:\n", "  workflow_run:\n", "triggers are not exactly");
    try expectDefect(a, r, "  workflow_dispatch:\n", "  workflow_dispatch:\n  workflow_run:\n    workflows: [release]\n", "`workflow_run` is present");
    try expectDefect(a, r, "  workflow_call:\n    inputs:", "  other_call:\n    inputs:", "triggers are not exactly");
    try expectDefect(a, r, "  schedule:\n    - cron: \"", "  schedule:\n    - crons: \"", "no `schedule` with a cron entry");
    try expectDefect(a, r, "    - cron: \"23 6 * * *\"", "    - cron: \"23 6 * * 1\"", "is not daily");
    try expectDefect(a, r, "    - cron: \"23 6 * * *\"", "    - cron: \"23 6 * *\"", "is not daily");
    try expectDefect(a, r, "    - cron: \"23 6 * * *\"\n", "    - cron: \"23 6 * * *\"\n    - cron: \"23 18 * * *\"\n", "other than one cron");
    try expectDefect(a, r, "        type: string\n        required: true\n\npermissions", "        type: string\n        required: false\n\npermissions", "the one input `number`");
    try expectDefect(a, r, "      number:\n", "      version:\n", "the one input `number`");
    try expectDefect(a, r, "        type: string\n        required: true\n\npermissions", "        type: string\n        required: true\n      dist:\n        type: string\n        required: true\n\npermissions", "the one input `number`");
}

test "a token with more than it needs, or a farm job without its id-token, is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    try expectDefect(a, r, "permissions:\n  contents: read\n\njobs", "permissions:\n  contents: write\n\njobs", "top-level permissions are not");
    try expectDefect(a, r, "      contents: read\n    steps:", "      contents: read\n      id-token: write\n    steps:", "other than the farm job's one");
    try expectDefect(a, r, "      id-token: write\n", "", "does not hold `id-token: write`");
    try expectDefect(a, r, "    timeout-minutes: 120\n", "    timeout-minutes: 120\n    environment: farm\n", "`environment:` is present");
    try expectDefect(a, r, "    timeout-minutes: 5\n    permissions:\n      contents: read\n", "    timeout-minutes: 5\n", "does not state its permissions");
    try expectDefect(a, r, "          ts-client-id: ${{ vars.TS_CLIENT_ID }}\n", "          ts-client-id: ${{ secrets.TS_CLIENT_ID }}\n", "`secrets.` is present");
    try expectDefect(a, r, "      contents: read\n    steps:", "      contents: read\n      id-token: read\n    steps:", "`not_configured` holds an id-token");
}

test "a runner that is not hosted linux x86_64, an action not pinned or not allowed, a checkout with credentials, or a continue-on-error is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    try expectDefect(a, r, "    runs-on: ubuntu-latest\n    timeout-minutes: 120\n", "    runs-on: macos-15\n    timeout-minutes: 120\n", "macos-15");
    try expectDefect(a, r, "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1", "actions/checkout@v7", "not pinned to a full commit");
    try expectDefect(a, r, "uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1", "uses: someone/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1", "is not allowed");
    try expectDefect(a, r, "uses: " ++ farm_action ++ "\n", "uses: ./other/farm-connect\n", "not pinned to a full commit");
    try expectDefect(a, r, "        with:\n          persist-credentials: false\n", "", "keeps its credentials");
    try expectDefect(a, r, "    timeout-minutes: 120\n", "    timeout-minutes: 120\n    continue-on-error: true\n", "`continue-on-error` is set");
    try expectFinding(a, r, "name: x\n", "no `uses:` line found");
}

test "the switch: either job under another condition, a farm-less configuration that does not fail, a test on the runner, or a job renamed or added, is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    try expectDefect(a, r, "    if: " ++ configured ++ "\n", "    if: ${{ vars.FARM_ADDRESS != '' }}\n", "does not run exactly when the four variables are set");
    try expectDefect(a, r, "    if: " ++ not_configured ++ "\n", "", "does not run exactly when one of the four variables is empty");
    try expectDefect(a, r, "::error title=blackbox::", "::warning title=blackbox::", "does not say in one `::error title=blackbox::` step");
    try expectDefect(a, r, "      - name: the farm's workers are not configured\n", "      - run: ./buck2 test --console simple -c buildrules_re.mode=local //rules/blackbox/tests:toy\n      - name: the farm's workers are not configured\n", "`not_configured` builds or tests something");
    // a farm-less configuration fails: a job that only notices (the notice and no failing step), or only errors, or whose failing step can be skipped, is found
    const fail_step = "      - name: and the job fails\n        run: exit 1\n";
    try expectDefect(a, r, fail_step, "", "has no step `run: exit 1`");
    try expectDefect(a, r, "::error title=blackbox::", "::notice title=blackbox::", "only notices");
    try expectDefect(a, r, "::error title=blackbox::", "::notice title=blackbox::", "does not say in one `::error title=blackbox::` step");
    try expectDefect(a, r, "        run: exit 1\n", "        run: exit 0\n", "has no step `run: exit 1`");
    try expectDefect(a, r, "        run: exit 1\n", "        run: exit 10\n", "has no step `run: exit 1`");
    try expectDefect(a, r, fail_step, "      - name: and the job fails\n        if: ${{ vars.MACOS_ON_FARM == 'true' }}\n        run: exit 1\n", "has a condition that could skip the failure");
    try expectDefect(a, r, "      - name: the farm's workers are not configured\n", "      - name: the farm's workers are not configured\n        if: ${{ github.event_name == 'schedule' }}\n", "has a condition that could skip the failure");
    try expectDefect(a, r, "        run: exit 1\n", "        run: exit 1\n        continue-on-error: true\n", "`continue-on-error` is set");
    try expectDefect(a, r, "        run: exit 1\n", "        run: exit 1\n      - name: and then it says it is fine\n        run: echo fine\n", "is not exactly the step that says what is not set and then the step that fails");
    // the failing step before the one that says why
    const says_at = std.mem.indexOf(u8, r.wf, "      - name: the farm's workers are not configured\n").?;
    const fails_at = std.mem.indexOf(u8, r.wf, fail_step).?;
    const end_at = std.mem.indexOf(u8, r.wf, "\n  blackbox:\n").?;
    const reordered = try std.mem.concat(a, u8, &.{ r.wf[0..says_at], r.wf[fails_at..end_at], r.wf[says_at..fails_at], r.wf[end_at..] });
    try expectFinding(a, r, reordered, "is not exactly the step that says what is not set and then the step that fails");
    try expectDefect(a, r, "\n  not_configured:\n", "\n  unconfigured:\n", "the job `not_configured` is missing");
    try expectDefect(a, r, "\n  blackbox:\n", "\n  tests:\n", "the job `blackbox` is missing");
    try expectDefect(a, r, "\njobs:\n", "\njobs:\n  other:\n    runs-on: ubuntu-latest\n    permissions:\n      contents: read\n    steps:\n      - run: true\n", "not exactly `not_configured` and `blackbox`");
}

test "the farm joined another way, or the stage tool not given what it needs, is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    try expectDefect(a, r, "          sparse-checkout: .github/actions/farm-connect\n", "", "has no `repository:");
    try expectDefect(a, r, "repository: ${{ vars.FARM_CONNECT_REPO }}", "repository: someone/farm", "has no `repository:");
    try expectDefect(a, r, "action-ref --dir farm-action --ref \"$CONNECT_REF\"", "action-ref --dir farm-action --ref main", "action-ref --dir farm-action");
    try expectDefect(a, r, "      CONNECT_REF: ${{ vars.FARM_CONNECT_REF }}\n", "      CONNECT_REF: main\n", "does not give action-ref the commit");
    try expectDefect(a, r, "--out \"$RUNNER_TEMP/stage\" //tools/stage:stage", "--out \"$RUNNER_TEMP/stage\" //tools/stage:stage_unit", "//tools/stage:stage` after");
    try expectDefect(a, r, "          darwin-properties: ${{ vars.FARM_DARWIN_ARM64_PROPERTIES }}\n", "", "not given `darwin-properties");
    try expectDefect(a, r, "          darwin-macos-hosts: ${{ vars.FARM_DARWIN_MACOS_HOSTS }}\n", "", "not given `darwin-macos-hosts");
    try expectDefect(a, r, "          farm-properties: ${{ vars.FARM_LINUX_X86_64_PROPERTIES }}\n", "", "not given `farm-properties");
    // the farm-connect step before action-ref
    const connect_at = std.mem.indexOf(u8, r.wf, "      - name: connect to the farm").?;
    const ref_at = std.mem.indexOf(u8, r.wf, "      - name: the action that joins the farm").?;
    const after = std.mem.indexOf(u8, r.wf, "      # Every day, and by hand").?;
    const swapped = try std.mem.concat(a, u8, &.{ r.wf[0..ref_at], r.wf[connect_at..after], r.wf[ref_at..connect_at], r.wf[after..] });
    try expectFinding(a, r, swapped, "uses: " ++ farm_action);
}

test "the two runs: the pins when no number is given, the release's version stamped in when one is, and nothing downloaded or passed as a candidate" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    // the pins' run under another condition, or with a version or a candidate
    try expectDefect(a, r, daily_if, "", "if: ${{ inputs.number == '' }}");
    try expectDefect(a, r, daily_if, release_if, "if: ${{ inputs.number == '' }}");
    try expectDefect(a, r, "--summary \"$GITHUB_STEP_SUMMARY\"'\n", "--summary \"$GITHUB_STEP_SUMMARY\" --candidate x=y'\n", "if: ${{ inputs.number == '' }}");
    try expectDefect(a, r, "--summary \"$GITHUB_STEP_SUMMARY\"'\n", "--summary \"$GITHUB_STEP_SUMMARY\" --release-version 1.2.3'\n", "if: ${{ inputs.number == '' }}");
    // the release's run without its condition, its version, or with another one
    try expectDefect(a, r, release_if ++ "        run:", "        run:", "--release-version \"$NUMBER\"");
    try expectDefect(a, r, " --release-version \"$NUMBER\"'", "'", "--release-version \"$NUMBER\"");
    try expectDefect(a, r, "--release-version \"$NUMBER\"", "--release-version 0.0.1", "--release-version \"$NUMBER\"");
    try expectDefect(a, r, "--release-version \"$NUMBER\"", "--release-version \"$GITHUB_RUN_NUMBER\"", "--release-version \"$NUMBER\"");
    try expectDefect(a, r, "      NUMBER: ${{ inputs.number }}\n", "      NUMBER: 0.0.1\n", "does not give the release's run the number");
    // a candidate or a release address, a download of the published files, or the old `dist` input: nothing published exists before the release
    try expectDefect(a, r, " --release-version \"$NUMBER\"'", " --release-version \"$NUMBER\" --candidate x=y'", "`--candidate` is present");
    try expectDefect(a, r, " --release-version \"$NUMBER\"'", " --release-version \"$NUMBER\" --release-url https://example.invalid'", "`--release-url` is present");
    try expectDefect(a, r, "\n      # Before a release", "\n      - uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2\n        with:\n          name: release-dist\n          path: dist\n      # Before a release", "`download-artifact` is present");
    try expectDefect(a, r, "      NUMBER: ${{ inputs.number }}\n", "      NUMBER: ${{ inputs.number }}\n      DIST: ${{ inputs.dist }}\n", "`inputs.dist` is present");
    // a third run, or one of the two gone
    try expectDefect(a, r, "\n      # Every day, and by hand", "\n      - run: '\"$RUNNER_TEMP/stage\" blackbox --root x'\n      # Every day, and by hand", "exactly twice");
    const last = std.mem.indexOf(u8, r.wf, "      - name: The blackbox-scheduled tests, run on the farm with the release's version stamped in").?;
    try expectFinding(a, r, r.wf[0..last], "exactly twice");
}

test "a step that is not one command is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    try expectDefect(a, r, "        run: chmod +x buck2\n", "        run: |\n          chmod +x buck2\n          ./buck2 --version\n", "is a block of lines");
    try expectDefect(a, r, "        run: chmod +x buck2\n", "        run: chmod +x buck2 && ./buck2 --version\n", "joins commands with `&&`");
    try expectDefect(a, r, "        run: chmod +x buck2\n", "        run: chmod +x buck2 || true\n", "joins commands with `||`");
    try expectDefect(a, r, "        run: chmod +x buck2\n", "        run: chmod +x buck2; true\n", "joins commands with `;`");
    try expectDefect(a, r, "        run: chmod +x buck2\n", "        run: sha256sum buck2.zst | tee x\n", "joins commands with ` | `");
}

test "a buck2 that is not the pinned release, a build outside local mode, or a value expanded into a script is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    try expectDefect(a, r, "51d209f834c3", "41d209f834c3", "sha256 pinned");
    try expectDefect(a, r, "build --console simple -c buildrules_re.mode=local --out", "build --console simple --out", "does not pass `-c buildrules_re.mode=local`");
    try expectDefect(a, r, "        run: ./buck2 build --console simple -c buildrules_re.mode=local --out \"$RUNNER_TEMP/stage\" //tools/stage:stage\n", "        run: \"$RUNNER_TEMP/stage\" version --buildrules x\n", "no `./buck2 build` command found");
    try expectDefect(a, r, "action-ref --dir farm-action --ref \"$CONNECT_REF\"", "action-ref --dir farm-action --ref \"${{ vars.FARM_CONNECT_REF }}\"", "expands `vars.` inline");
}
