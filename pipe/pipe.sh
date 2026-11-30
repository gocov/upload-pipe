#!/usr/bin/env bash
# Pipe entrypoint: expands the comma-separated globs in $FILES and runs
# `gocov upload` for each match, with $PART and $IGNORE as its flags and
# $FAIL_ON_GATE=true as -fail-on-gate. The token and server reach the CLI
# via $GOCOV_TOKEN and $GOCOV_SERVER (never argv, so they cannot leak
# through process listings); repo/commit/branch/PR are auto-detected by the
# CLI from the Bitbucket Pipelines environment. The CLI binary is baked into
# the image at build time — nothing is downloaded at runtime.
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

files=()
IFS=',' read -ra patterns <<<"$FILES"
for pat in "${patterns[@]}"; do
  # trim surrounding whitespace
  pat="${pat#"${pat%%[![:space:]]*}"}"
  pat="${pat%"${pat##*[![:space:]]}"}"
  [ -n "$pat" ] || continue
  # shellcheck disable=SC2206 # unquoted on purpose: glob expansion
  matched=($pat)
  if [ ${#matched[@]} -eq 0 ]; then
    warn "no files match '$pat'"
    continue
  fi
  files+=("${matched[@]}")
done
[ ${#files[@]} -gt 0 ] || fail "no coverage files matched: $FILES"

args=()
[ -n "${PART:-}" ] && args+=(-part "$PART")
# One -ignore carries the whole list: the CLI splits it on commas, and on
# newlines should a value arrive with them.
[ -n "${IGNORE:-}" ] && args+=(-ignore "$IGNORE")
# With -fail-on-gate the CLI exits 3 when the upload landed but the commit
# failed its coverage gate; without it a failed gate is only printed.
[ "${FAIL_ON_GATE:-}" = "true" ] && args+=(-fail-on-gate)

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
# A failed gate is the verdict FAIL_ON_GATE asked to enforce, not upload
# plumbing, so it bypasses fail(): FAIL_ON_ERROR=false must not soften it.
if [ -n "$gate_failed" ]; then
  [ "$failures" -eq 0 ] || warn "$failures of ${#files[@]} upload(s) failed"
  error "coverage gate failed (see the gate: line above), failing the step"
  exit 3
fi
[ "$failures" -eq 0 ] || fail "$failures of ${#files[@]} upload(s) failed"
printf '\033[32m✔ uploaded %d file(s)\033[0m\n' "${#files[@]}"
