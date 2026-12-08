#!/usr/bin/env bash
# Pipe entrypoint: expands the comma-separated globs in $FILES and uploads
# every match as one report with `gocov upload`, with $PART and $IGNORE as
# its flags and $FAIL_ON_GATE=true as -fail-on-gate. A CLI from v0.42.0 on
# sends several files in one upload, which the server merges; an older one
# takes one file per run, so the pipe then runs it once per file and warns
# that only the last one counts. The token and server reach the CLI
# via $GOCOV_TOKEN and $GOCOV_SERVER (never argv, so they cannot leak
# through process listings); repo/commit/branch/PR are auto-detected by the
# CLI from the Bitbucket Pipelines environment. The CLI binary is baked into
# the image at build time — nothing is downloaded at runtime.
#
# With $TEST_RESULTS set (JUnit XML reports, comma-separated globs as in
# $FILES), an EXIT trap then uploads every match with `gocov upload-tests`,
# with the same credentials, server and $PART, whatever came of the
# coverage upload. Test results never change the step's exit status: every
# problem with them, a CLI that has no upload-tests command among them, is
# a warning.
set -eo pipefail

FAIL_ON_ERROR=${FAIL_ON_ERROR:-true}

info() { printf '\033[36mINFO: %s\033[0m\n' "$1"; }
warn() { printf '\033[33mWARNING: %s\033[0m\n' "$1"; }
error() { printf '\033[31m✖ %s\033[0m\n' "$1"; }

fail() {
  if [ "$FAIL_ON_ERROR" = "false" ]; then
    warn "$1 (FAIL_ON_ERROR is false, not failing the step)"
    exit 0
  fi
  error "$1"
  exit 1
}

[ -n "${FILES:-}" ] ||
  fail "FILES is required: comma-separated coverage profile path(s), globs allowed"

# Without a token the pipe can still upload via OIDC: a step that lists
# gocov's server under its `oidc.audiences` is handed a signed identity
# token in $BITBUCKET_STEP_OIDC_TOKEN, which the CLI reads from the
# environment and the server verifies. Leave GOCOV_TOKEN unset so the CLI
# takes that path; the upload is otherwise normal and honours FAIL_ON_ERROR
# (the CLI exits 0 on a clean OIDC refusal, so a non-zero exit is a real
# error worth surfacing; under -fail-on-gate it exits 4 on that refusal,
# the gate having gone unchecked, which is then an upload that failed).
if [ -z "${TOKEN:-}" ]; then
  if [ -n "${BITBUCKET_STEP_OIDC_TOKEN:-}" ]; then
    info "no token — uploading via OIDC, verified by the server"
  else
    fail "TOKEN is required: pass the repo's upload token from a secured repository variable, or add an 'oidc.audiences' entry with your gocov server URL to the step to upload via OIDC — see the README"
  fi
else
  export GOCOV_TOKEN="$TOKEN"
fi
export GOCOV_SERVER="${SERVER:-https://app.gocov.dev}"

# Pipe convention: DEBUG=true traces every command. Enabled only *after* the
# token is exported, so the trace never prints `export GOCOV_TOKEN=<token>`.
[ "${DEBUG:-}" = "true" ] && set -x

# globstar is a bash >= 4 feature; without it "**" still matches one level
# as "*", so degrade silently rather than erroring on old bash.
shopt -s nullglob
shopt -s globstar 2>/dev/null || true

# expand_globs <what> <comma-separated globs>: every file the globs match,
# in order, into the array `matches`. Each glob is trimmed of surrounding
# whitespace, and one that matches nothing is warned about as "no <what>
# match '<glob>'". FILES and TEST_RESULTS share it, and the EXIT trap below
# calls it, so nothing in it may fail under set -e.
expand_globs() {
  local pat
  local -a patterns matched
  matches=()
  IFS=',' read -ra patterns <<<"$2"
  for pat in "${patterns[@]}"; do
    # trim surrounding whitespace
    pat="${pat#"${pat%%[![:space:]]*}"}"
    pat="${pat%"${pat##*[![:space:]]}"}"
    [ -n "$pat" ] || continue
    # shellcheck disable=SC2206 # unquoted on purpose: glob expansion
    matched=($pat)
    if [ ${#matched[@]} -eq 0 ]; then
      warn "no $1 match '$pat'"
      continue
    fi
    matches+=("${matched[@]}")
  done
}

# upload_test_results: sends the JUnit reports TEST_RESULTS names with
# `gocov upload-tests`. It is the EXIT trap, so they go up once the coverage
# upload is over, whatever came of it: a failed upload or gate is when they
# matter most. Installed only here, after the TOKEN and FILES checks, so a
# step that could not even start its coverage upload sends nothing. Bash
# leaves with the status the pipe was exiting with unless the trap exits or,
# under set -e, a command in it fails (its own return status included), so
# nothing here calls exit or fail() and every status is handled: test
# results only ever warn, whatever FAIL_ON_ERROR says.
upload_test_results() {
  local cli rc=0
  local -a flags=()
  [ -n "${TEST_RESULTS:-}" ] || return 0
  # A CLI from before the command exits 1 on it, a usage error; one that
  # has it prints the command's help and exits 0.
  if ! gocov upload-tests -h >/dev/null 2>&1; then
    cli=$(gocov version 2>/dev/null) || true
    warn "this pipe's gocov CLI (${cli:-version unknown}) has no upload-tests command, so the test results were not uploaded: use a newer pipe release"
    return 0
  fi
  expand_globs "test-results files" "$TEST_RESULTS"
  if [ ${#matches[@]} -eq 0 ]; then
    warn "no test results matched: $TEST_RESULTS"
    return 0
  fi
  if [ -n "${PART:-}" ]; then
    flags+=(-part "$PART")
  fi
  info "uploading test results: ${matches[*]}"
  gocov upload-tests ${flags[@]+"${flags[@]}"} "${matches[@]}" || rc=$?
  if [ "$rc" -ne 0 ]; then
    warn "the test-results upload failed (see above); test results never fail the step"
  fi
  return 0
}
trap upload_test_results EXIT

expand_globs files "$FILES"
files=("${matches[@]}")
[ ${#files[@]} -gt 0 ] || fail "no coverage files matched: $FILES"

args=()
[ -n "${PART:-}" ] && args+=(-part "$PART")
# One -ignore carries the whole list: the CLI splits it on commas, and on
# newlines should a value arrive with them.
[ -n "${IGNORE:-}" ] && args+=(-ignore "$IGNORE")
# With -fail-on-gate the CLI exits 3 when the upload landed but the commit
# failed its coverage gate; without it a failed gate is only printed.
[ "${FAIL_ON_GATE:-}" = "true" ] && args+=(-fail-on-gate)

# cli_takes_several_files <`gocov version` output>: whether that CLI sends
# several files as one upload, which it does from v0.42.0 on. It prints
# "gocov vX.Y.Z"; anything else (a development build prints "gocov dev")
# counts as new, since only a release can predate v0.42.0.
cli_takes_several_files() {
  [[ $1 =~ ^gocov\ v([0-9]+)\.([0-9]+)\.[0-9]+$ ]] || return 0
  [ "${BASH_REMATCH[1]}" -gt 0 ] || [ "${BASH_REMATCH[2]}" -ge 42 ]
}

# A failed gate is the verdict FAIL_ON_GATE asked to enforce, not upload
# plumbing, so it bypasses fail(): FAIL_ON_ERROR=false must not soften it.
gate_failed_exit() {
  error "coverage gate failed (see the gate: line above), failing the step"
  exit 3
}

cli=$(gocov version 2>/dev/null) || true
if [ ${#files[@]} -gt 1 ] && cli_takes_several_files "$cli"; then
  # One request for every file: the server merges them into one report, a
  # line any of them covers being covered, and the CLI has one exit status
  # for it.
  info "uploading ${#files[@]} files as one report: ${files[*]}"
  rc=0
  gocov upload ${args[@]+"${args[@]}"} "${files[@]}" || rc=$?
  case $rc in
    0) ;;
    3) gate_failed_exit ;;
    *) fail "the upload of ${#files[@]} files failed" ;;
  esac
  printf '\033[32m✔ uploaded %d file(s)\033[0m\n' "${#files[@]}"
  exit 0
fi
[ ${#files[@]} -le 1 ] ||
  warn "this pipe's gocov CLI (${cli:-version unknown}) uploads one file at a time, and the files of one step replace one another, so only the last one (${files[-1]}) counts. Use a pipe release that bakes gocov v0.42.0 or newer, or upload each file in its own pipe step with its own PART."

# Every file of one step goes to the same part and re-uploading a part
# replaces it, so gate_failed holds the verdict of the last upload that
# landed. One that did not land leaves it alone.
failures=0
gate_failed=
for f in "${files[@]}"; do
  info "uploading $f"
  rc=0
  gocov upload ${args[@]+"${args[@]}"} "$f" || rc=$?
  case $rc in
    0) gate_failed= ;;
    3) gate_failed=1 ;;
    *) failures=$((failures + 1)) ;;
  esac
done
if [ -n "$gate_failed" ]; then
  [ "$failures" -eq 0 ] || warn "$failures of ${#files[@]} upload(s) failed"
  gate_failed_exit
fi
[ "$failures" -eq 0 ] || fail "$failures of ${#files[@]} upload(s) failed"
printf '\033[32m✔ uploaded %d file(s)\033[0m\n' "${#files[@]}"
