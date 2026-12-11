// SPDX-License-Identifier: Apache-2.0
//! The text of the held script `docsite publish-script` writes, publish_<name>.sh (publish.zig): `template` with each `%NAME%` the name
//! of the site. The text is here, not in a file of its own, because it is a build output: what the owner runs is the copy in a bundle,
//! written beside the manifest it publishes. Its comment says what it does; tools/docs/README.md, "docsite publish-script", says the
//! same. publish_bash_test.zig runs it with the pinned bash and a fake `aws`; publish_test.zig scans its text.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The script, the site's name `%NAME%`. It runs nothing but bash's builtins and the program of `--aws`.
pub const template =
    \\#!/usr/bin/env bash
    \\# publish_%NAME%.sh: publishes the site %NAME% (the files manifest.tsv beside this script lists, each under site/ beside it) to the S3
    \\# bucket and the CloudFront distribution a target file names. `docsite publish-script` wrote it (tools/docs/README.md, "docsite
    \\# publish-script"): to change it, change that and write it again.
    \\#
    \\#     publish_%NAME%.sh --target FILE [--aws PROGRAM] [--manifest FILE] [--first] [--go]
    \\#
    \\#     --target FILE    the lines bucket=NAME and distribution=ID (a line that starts with # is a comment), in a file kept outside
    \\#                      every repository
    \\#     --aws PROGRAM    the AWS command line (default: aws, found on PATH); it finds the account's credentials itself
    \\#     --manifest FILE  publish the tree this manifest lists, from site/ beside it: the manifest of an earlier bundle puts its site back
    \\#     --first          the bucket has no live manifest yet: every file is added, none is deleted, and /* is invalidated
    \\#     --go             act; without it the run is a dry run, which reads the live manifest, prints the plan and changes nothing
    \\#
    \\# The plan holds the manifest against the live one, s3://BUCKET/_publish/manifest.tsv, which the last run that finished recorded: a
    \\# path only the manifest lists is added, one whose size or sha256 differs is replaced, and one only the live manifest lists is
    \\# deleted. --go runs the steps in this order, each only when every one before it succeeded:
    \\#     1. upload the assets: assets/, examples/ and each file of no group below
    \\#     2. upload the HTML pages, *.html
    \\#     3. upload the raw pages, *.md
    \\#     4. upload the llms files and the skills: llms.txt, llms-full.txt, robots.txt, sitemap.xml and skills/
    \\#     5. delete the files only the live manifest lists
    \\#     6. invalidate each path replaced or deleted, and the URL of its page (/ for index.html); /* past 3000 paths
    \\#     7. record the manifest as the live one
    \\# A step that fails stops the run with exit 1, and nothing after it runs: no file is deleted and no path invalidated before every
    \\# upload has succeeded, so a page served is the old one or a new one whose assets are all there. A second run finishes what the
    \\# first began. No command is given a flag that overrides a check. Exit status: 0 published, or the plan printed; 1 a step failed, or
    \\# the live manifest cannot be read; 2 bad usage, or a target file or manifest that cannot be read or is malformed.
    \\
    \\set -euo pipefail
    \\LC_ALL=C
    \\me=publish_%NAME%
    \\key=_publish/manifest.tsv
    \\
    \\say() { printf '%s\n' "$1"; }
    \\die() {
    \\  printf '%s: %s\n' "$me" "$1" >&2
    \\  exit "$2"
    \\}
    \\usage() {
    \\  die "$1
    \\usage: $me.sh --target FILE [--aws PROGRAM] [--manifest FILE] [--first] [--go]" 2
    \\}
    \\
    \\if ((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1] < 404)); then
    \\  die "needs bash 4.4 or later, not $BASH_VERSION" 2
    \\fi
    \\
    \\target='' aws=aws manifest='' first=0 go=0 seen=' '
    \\# once FLAG: refuses FLAG given a second time.
    \\once() {
    \\  case $seen in *" $1 "*) usage "$1 given twice" ;; esac
    \\  seen+="$1 "
    \\}
    \\while (($# > 0)); do
    \\  flag=$1
    \\  shift
    \\  case $flag in
    \\    --go) once "$flag"; go=1 ;;
    \\    --first) once "$flag"; first=1 ;;
    \\    --target | --aws | --manifest)
    \\      once "$flag"
    \\      if (($# == 0)) || [[ -z $1 ]]; then usage "$flag needs a value"; fi
    \\      case $flag in
    \\        --target) target=$1 ;;
    \\        --aws) aws=$1 ;;
    \\        *) manifest=$1 ;;
    \\      esac
    \\      shift
    \\      ;;
    \\    *) usage "unknown argument $flag" ;;
    \\  esac
    \\done
    \\if [[ -z $target ]]; then usage "--target is required"; fi
    \\if [[ -z $manifest ]]; then
    \\  manifest=manifest.tsv
    \\  if [[ ${BASH_SOURCE[0]} == */* ]]; then manifest=${BASH_SOURCE[0]%/*}/manifest.tsv; fi
    \\fi
    \\site=site
    \\if [[ $manifest == */* ]]; then site=${manifest%/*}/site; fi
    \\
    \\# The target file: bucket=NAME and distribution=ID, each once.
    \\if [[ ! -f $target || ! -r $target ]]; then die "cannot read the target file $target" 2; fi
    \\bucket='' distribution='' n=0
    \\while IFS= read -r line || [[ -n $line ]]; do
    \\  n=$((n + 1))
    \\  if [[ -z $line || $line == '#'* ]]; then continue; fi
    \\  if [[ $line != *=* ]]; then die "$target:$n: not KEY=VALUE" 2; fi
    \\  k=${line%%=*}
    \\  v=${line#*=}
    \\  case $k in
    \\    bucket | distribution)
    \\      if [[ -n ${!k} ]]; then die "$target:$n: $k given twice" 2; fi
    \\      printf -v "$k" '%s' "$v"
    \\      ;;
    \\    *) die "$target:$n: unknown key $k (the keys are bucket and distribution)" 2 ;;
    \\  esac
    \\done <"$target"
    \\bucket_re='^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$'
    \\if [[ ! $bucket =~ $bucket_re ]]; then die "$target: no bucket=NAME, or not the name of a bucket: '$bucket'" 2; fi
    \\distribution_re='^[A-Z0-9]{1,128}$'
    \\if [[ ! $distribution =~ $distribution_re ]]; then die "$target: no distribution=ID, or not the id of a distribution: '$distribution'" 2; fi
    \\
    \\# read_rows WHERE <TEXT: the rows of a manifest, PATH<TAB>SIZE<TAB>SHA256, into paths (in their order) and sums (PATH to SIZE:SHA256).
    \\row_re=$'^([A-Za-z0-9._~-]+(/[A-Za-z0-9._~-]+)*)\t([0-9]+)\t([0-9a-f]{64})$'
    \\declare -A sums=() new_sums=() live_sums=() change=()
    \\paths=()
    \\read_rows() {
    \\  local n=0 l p
    \\  paths=()
    \\  sums=()
    \\  while IFS= read -r l || [[ -n $l ]]; do
    \\    n=$((n + 1))
    \\    if [[ ! $l =~ $row_re ]]; then die "$1:$n: not PATH<TAB>SIZE<TAB>SHA256" 2; fi
    \\    p=${BASH_REMATCH[1]}
    \\    case /$p/ in */./* | */../* | /_publish/*) die "$1:$n: $p is not a path of a site" 2 ;; esac
    \\    if [[ -n ${sums[$p]+x} ]]; then die "$1:$n: $p is listed twice" 2; fi
    \\    paths+=("$p")
    \\    sums[$p]=${BASH_REMATCH[3]}:${BASH_REMATCH[4]}
    \\  done
    \\  if ((${#paths[@]} == 0)); then die "$1: lists no file" 2; fi
    \\}
    \\
    \\if [[ ! -f $manifest || ! -r $manifest ]]; then die "cannot read the manifest $manifest" 2; fi
    \\read_rows "$manifest" <"$manifest"
    \\new_paths=("${paths[@]}")
    \\for p in "${paths[@]}"; do
    \\  if [[ ! -f $site/$p ]]; then die "$manifest: $site/$p is not there" 2; fi
    \\  new_sums[$p]=${sums[$p]}
    \\done
    \\
    \\live_paths=()
    \\if ((!first)); then
    \\  live=$("$aws" s3 cp "s3://$bucket/$key" -) || die "cannot read the live manifest s3://$bucket/$key; give --first to publish to a bucket that has none" 1
    \\  read_rows "s3://$bucket/$key" <<<"$live"
    \\  live_paths=("${paths[@]}")
    \\  for p in "${paths[@]}"; do live_sums[$p]=${sums[$p]}; done
    \\fi
    \\
    \\# The plan: what each path of the manifest needs (change), the uploads in the order of their steps, the deletions, the invalidations.
    \\for p in "${new_paths[@]}"; do
    \\  if [[ -z ${live_sums[$p]+x} ]]; then
    \\    change[$p]=add
    \\  elif [[ ${live_sums[$p]} != "${new_sums[$p]}" ]]; then
    \\    change[$p]=replace
    \\  fi
    \\done
    \\deletes=()
    \\for p in "${live_paths[@]}"; do
    \\  if [[ -z ${new_sums[$p]+x} ]]; then deletes+=("$p"); fi
    \\done
    \\# step PATH: the step that uploads PATH (1 to 4), in s.
    \\step() {
    \\  case $1 in
    \\    assets/* | examples/*) s=1 ;;
    \\    skills/* | llms.txt | llms-full.txt | robots.txt | sitemap.xml) s=4 ;;
    \\    *.html) s=2 ;;
    \\    *.md) s=3 ;;
    \\    *) s=1 ;;
    \\  esac
    \\}
    \\uploads=()
    \\added=0 replaced=0
    \\for want in 1 2 3 4; do
    \\  for p in "${new_paths[@]}"; do
    \\    if [[ -z ${change[$p]+x} ]]; then continue; fi
    \\    step "$p"
    \\    if ((s == want)); then uploads+=("$p"); fi
    \\  done
    \\done
    \\for p in "${uploads[@]}"; do
    \\  if [[ ${change[$p]} == add ]]; then added=$((added + 1)); else replaced=$((replaced + 1)); fi
    \\done
    \\invalidate=()
    \\if ((first)); then
    \\  invalidate=('/*')
    \\else
    \\  for p in "${uploads[@]}" "${deletes[@]}"; do
    \\    if [[ ${change[$p]-} == add ]]; then continue; fi
    \\    invalidate+=("/$p")
    \\    case /$p in
    \\      /index.html) invalidate+=('/') ;;
    \\      */index.html) invalidate+=("/${p%index.html}") ;;
    \\    esac
    \\  done
    \\  if ((${#invalidate[@]} > 3000)); then invalidate=('/*'); fi
    \\fi
    \\
    \\if ((${#uploads[@]} + ${#deletes[@]} == 0)); then
    \\  say "$me: nothing to publish: s3://$bucket holds the files of $manifest already"
    \\  exit 0
    \\fi
    \\
    \\if ((!go)); then
    \\  say "$me: the plan for s3://$bucket and distribution $distribution, from $manifest"
    \\  for p in "${uploads[@]}"; do say "${change[$p]} $p"; done
    \\  for p in "${deletes[@]}"; do say "delete $p"; done
    \\  for u in "${invalidate[@]}"; do say "invalidate $u"; done
    \\  say "$me: dry run: $added to add, $replaced to replace, ${#deletes[@]} to delete, ${#invalidate[@]} to invalidate; nothing was changed. Run again with --go to publish."
    \\  exit 0
    \\fi
    \\
    \\# act WHAT COMMAND...: says WHAT and runs COMMAND; when it fails, the run stops there.
    \\act() {
    \\  local what=$1
    \\  shift
    \\  say "$what"
    \\  "$@" || die "stopped: $what failed, and no step after it ran; a second run finishes the publish" 1
    \\}
    \\# kind PATH: the Content-Type of PATH in t, or nothing for the AWS command line to choose.
    \\kind() {
    \\  case $1 in
    \\    *.html) t='text/html; charset=utf-8' ;;
    \\    *.md) t='text/markdown; charset=utf-8' ;;
    \\    *.txt) t='text/plain; charset=utf-8' ;;
    \\    *.css) t='text/css; charset=utf-8' ;;
    \\    *.xml) t='application/xml' ;;
    \\    *.svg) t='image/svg+xml' ;;
    \\    *.json) t='application/json' ;;
    \\    *) t='' ;;
    \\  esac
    \\}
    \\say "$me: publishing $manifest to s3://$bucket and distribution $distribution"
    \\for p in "${uploads[@]}"; do
    \\  kind "$p"
    \\  if [[ -n $t ]]; then
    \\    act "upload $p" "$aws" s3 cp "$site/$p" "s3://$bucket/$p" --only-show-errors --content-type "$t"
    \\  else
    \\    act "upload $p" "$aws" s3 cp "$site/$p" "s3://$bucket/$p" --only-show-errors
    \\  fi
    \\done
    \\for p in "${deletes[@]}"; do
    \\  act "delete $p" "$aws" s3 rm "s3://$bucket/$p" --only-show-errors
    \\done
    \\if ((${#invalidate[@]} > 0)); then
    \\  act "invalidate ${invalidate[*]}" "$aws" cloudfront create-invalidation --distribution-id "$distribution" --paths "${invalidate[@]}" --query Invalidation.Id --output text
    \\fi
    \\act "record $manifest as the live manifest" "$aws" s3 cp "$manifest" "s3://$bucket/$key" --only-show-errors --content-type 'text/plain; charset=utf-8'
    \\say "$me: published: $added added, $replaced replaced, ${#deletes[@]} deleted, ${#invalidate[@]} invalidated"
    \\
;

/// The script of the site `name`: `template` with each `%NAME%` replaced. Allocates the text from `alloc`.
pub fn text(alloc: Allocator, name: []const u8) Allocator.Error![]u8 {
    return std.mem.replaceOwned(u8, alloc, template, "%NAME%", name);
}
