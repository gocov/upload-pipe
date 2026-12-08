#!/usr/bin/env bash
# End-to-end test for the built pipe image with the CLI it bakes in:
#   bash test/e2e.sh gocov/upload-pipe:ci
# The pipe uploads a real profile to test/fake_server.py, as it would in a
# Bitbucket step, and the test checks what arrived — the credential, the
# repo and commit the CLI detected from the Bitbucket environment, the
# ignore patterns, and the uploader naming exactly the CLI release the
# Dockerfile pins. Twice: once with a TOKEN and IGNORE, once with no TOKEN
# and the step's OIDC token in the environment. Then the server answers with
# a failed coverage gate: with FAIL_ON_GATE=true the pipe exits 3 even under
# FAIL_ON_ERROR=false, without it the gate is only reported. Then a step
# with two files: a CLI from v0.42.0 on sends them as one upload, an older
# one gets one upload per file and the pipe warns that only the last counts;
# the test expects whichever the baked CLI's version calls for. Last,
# TEST_RESULTS: a CLI that has `gocov upload-tests` sends the JUnit reports
# after the coverage upload, also when its gate failed, and neither that nor
# a refused test-results upload changes the step's exit status; one from
# before the command gets a warning and sends none. The test asks the
# image's CLI which it has, as the pipe does. Offline and secret-free, so
# it gates the bump PRs a gocov release opens here: the server side of a
# release is already smoke-tested by gocov's own deploy.
#
# To try another CLI in the same image, name a linux gocov binary for the
# Docker host's architecture as a second argument:
#   bash test/e2e.sh gocov/upload-pipe:ci path/to/gocov-linux-arm64
# The test then runs against a throwaway image FROM <image> with that binary
# in place of the baked one, and expects the uploader to be the version the
# binary reports instead of the Dockerfile's pin.
set -euo pipefail

IMG=${1:?usage: e2e.sh <image> [<linux gocov binary>]}
cli=
[ -z "${2:-}" ] || cli="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
cd "$(dirname "$0")/.."
want=$(sed -n 's/^ARG GOCOV_VERSION=\(v[0-9][0-9.]*\) *$/\1/p' Dockerfile)
[ -n "$want" ] || { echo "no ARG GOCOV_VERSION in Dockerfile" >&2; exit 1; }

dir=$(mktemp -d "$PWD/e2e-scratch.XXXXXX")
chmod 777 "$dir"
port=18765
python3 test/fake_server.py "$port" "$dir" &
server=$!
built=
trap 'kill "$server" 2>/dev/null; rm -rf "$dir"; [ -z "$built" ] || docker rmi -f "$built" >/dev/null' EXIT
for _ in $(seq 1 50); do
  (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && break
  sleep 0.1
done
# A server that could not listen (the port taken) has exited by now; the
# test would otherwise talk to whatever holds the port.
kill -0 "$server" 2>/dev/null || { echo "the fake server did not start (port $port taken?)"; exit 1; }

if [ -n "$cli" ]; then
  ctx=$(mktemp -d "$dir/cli.XXXXXX")
  cp "$cli" "$ctx/gocov"
  printf 'FROM %s\nCOPY --chmod=755 gocov /usr/local/bin/gocov\n' "$IMG" >"$ctx/Dockerfile"
  built="gocov/upload-pipe:e2e-cli-$$"
  docker build -q -t "$built" "$ctx" >/dev/null
  rm -rf "$ctx"
  IMG=$built
  want=$(docker run --rm --entrypoint gocov "$IMG" version)
  want=${want#gocov }
fi
echo "--- the pipe's CLI: $(docker run --rm --entrypoint gocov "$IMG" version)"
# Whether that CLI has `gocov upload-tests`, asked as pipe.sh asks it: one
# from before the command exits 1 on its -h.
tests=supported
docker run --rm --entrypoint gocov "$IMG" upload-tests -h >/dev/null 2>&1 || tests=unsupported
echo "--- upload-tests: $tests"

printf 'mode: atomic\nexample.com/m/a.go:1.1,3.2 1 1\n' >"$dir/coverage.out"

# The build every upload below reports, as Bitbucket's environment names it.
repo=gocov/e2e
commit=0123456789abcdef0123456789abcdef01234567
branch=main

# upload <exit status> <docker run args...>: one upload through the pipe as
# a Bitbucket step would run it, with the given variables on top of the
# build environment. The pipe must exit with that status, the CLI must
# report the fake server's answer and a request must have reached the
# server. Leaves the pipe's output in $out, the request in $dir/request.json
# and any test-results request in $dir/test-results.json, all removed first
# so a stale one cannot pass.
#
# The pipe's container reaches the fake server as host.docker.internal,
# over Docker's bridge. Not --network host: Bitbucket's own runners refuse
# it, their Docker daemon running with user namespaces.
upload() {
  local want_rc=$1 rc=0
  shift
  rm -f "$dir/request.json" "$dir/requests.jsonl" \
    "$dir/test-results.json" "$dir/test-results.jsonl"
  out=$(docker run --rm --add-host host.docker.internal:host-gateway \
    -e FILES=coverage.out -e SERVER="http://host.docker.internal:$port" \
    -e BITBUCKET_BUILD_NUMBER=1 \
    -e BITBUCKET_REPO_FULL_NAME="$repo" \
    -e BITBUCKET_COMMIT="$commit" \
    -e BITBUCKET_BRANCH="$branch" \
    "$@" -v "$dir":/work -w /work "$IMG" 2>&1) || rc=$?
  printf '%s\n' "$out"
  [ "$rc" -eq "$want_rc" ] || {
    echo "FAIL: the pipe exited $rc, want $want_rc"; exit 1; }
  has 'uploaded: 75.0% (3/4 statements)'
  [ -f "$dir/request.json" ] || {
    echo "FAIL: no request reached the fake server"; exit 1; }
}

# has <text>: the last upload's output must contain it; lacks: must not.
has() {
  grep -qF -- "$1" <<<"$out" || { echo "FAIL: the output has no '$1'"; exit 1; }
}
lacks() {
  ! grep -qF -- "$1" <<<"$out" || { echo "FAIL: the output has '$1'"; exit 1; }
}

# requests <n>: the last upload must have sent that many requests.
requests() {
  local got
  got=$(wc -l <"$dir/requests.jsonl" | tr -d ' ')
  [ "$got" -eq "$1" ] || { echo "FAIL: $got request(s) reached the server, want $1"; exit 1; }
}

# test_results <n>: the last upload must have sent that many test-results
# requests, none leaving no $dir/test-results.jsonl.
test_results() {
  local got=0
  [ ! -f "$dir/test-results.jsonl" ] ||
    got=$(wc -l <"$dir/test-results.jsonl" | tr -d ' ')
  [ "$got" -eq "$1" ] || {
    echo "FAIL: $got test-results request(s) reached the server, want $1"; exit 1; }
}

# check <json object> [<record>]: compare $dir/<record>, request.json
# unless test-results.json is named, with what the upload should have sent.
# "authorization" is the header; every other key is a multipart field, null
# meaning the field must be absent, and "filenames" maps a file field to the
# filenames its parts carried. The uploader and the build are checked on
# every upload, and the profile (coverage.out among them, when several went
# up) on every coverage upload.
check() {
  python3 - "$dir/${2:-request.json}" "$1" "$want" "$repo" "$commit" "$branch" <<'PY'
import json, sys
path, case, version, repo, commit, branch = sys.argv[1:]
req = json.load(open(path))
got = {**req["fields"], "authorization": req["authorization"],
       "filenames": req["filenames"]}
want = {"uploader": "gocov " + version, "repo": repo, "commit": commit,
        "branch": branch, **json.loads(case)}
bad = [f"{k}: got {got.get(k)!r}, want {w!r}" for k, w in want.items() if got.get(k) != w]
sent = [got["profile"]] if "profile" in got else got.get("profiles") or []
if path.endswith("/request.json") and not any("example.com/m/a.go" in p for p in sent):
    bad.append("profile: the coverage file did not arrive")
if bad:
    print("FAIL:\n  " + "\n  ".join(bad)); sys.exit(1)
PY
}

echo "--- token upload with IGNORE, no TEST_RESULTS"
# Commas and a newline in one value: the CLI splits the list and sends one
# ignore field per pattern.
upload 0 -e TOKEN=e2e-token -e IGNORE="$(printf 'cmd/preview/**, *_mock.go\ngen/**')"
check '{"authorization": "Bearer e2e-token", "oidc_token": null,
        "ignore": ["cmd/preview/**", "*_mock.go", "gen/**"]}'
# Without TEST_RESULTS the pipe does not even look for the command.
test_results 0
lacks 'test results'
lacks 'upload-tests'

echo "--- OIDC upload: no TOKEN, the step's identity token in the environment"
# The CLI exits 0 on a refused OIDC upload, so the assertion is the
# oidc_token field on the wire, with no Authorization header.
upload 0 -e BITBUCKET_STEP_OIDC_TOKEN=e2e.oidc.token
check '{"authorization": "", "oidc_token": "e2e.oidc.token", "ignore": null}'

# The real server's answer when the commit fails its gate. The CLI release
# baked in may read either key, so both are sent, as the server does.
gate='{"gate": "failed: total coverage 75.0% is below the minimum 90.0%", "gate_failed": true}'

echo "--- failed gate, FAIL_ON_GATE=true: exit 3, FAIL_ON_ERROR=false or not"
printf '%s\n' "$gate" >"$dir/response.json"
upload 3 -e TOKEN=e2e-token -e FAIL_ON_GATE=true -e FAIL_ON_ERROR=false
has 'gate: failed: total coverage 75.0%'
has '✖ coverage gate failed'
check '{"authorization": "Bearer e2e-token"}'

echo "--- failed gate, no FAIL_ON_GATE: reported, the step passes"
upload 0 -e TOKEN=e2e-token
has 'gate: failed: total coverage 75.0%'
rm -f "$dir/response.json"

# Which way the pipe sends several files, by the rule pipe.sh goes by: one
# upload from v0.42.0 on (or a build that is not a release), else one per
# file.
several=new
[[ $want =~ ^v([0-9]+)\.([0-9]+)\.[0-9]+$ ]] &&
  [ "${BASH_REMATCH[1]}" -eq 0 ] && [ "${BASH_REMATCH[2]}" -lt 42 ] && several=old

a='"mode: atomic\nexample.com/m/a.go:1.1,3.2 1 1\n"'
b='"mode: atomic\nexample.com/m/b.go:1.1,2.2 1 0\n"'
printf 'mode: atomic\nexample.com/m/b.go:1.1,2.2 1 0\n' >"$dir/second.out"
warning="uploads one file at a time, and the files of one step replace one another, so only the last one (coverage.out) counts"

echo "--- two files, $several CLI"
upload 0 -e TOKEN=e2e-token -e FILES='second.out, coverage.out'
has '✔ uploaded 2 file(s)'
if [ "$several" = new ]; then
  has 'uploading 2 files as one report: second.out coverage.out'
  has 'merged 2 files into one report'
  lacks "$warning"
  requests 1
  check '{"profile": null, "profiles": ['"$b, $a"'],
          "filenames": {"profiles": ["second.out", "coverage.out"]}}'
else
  has "$warning"
  has 'uploading second.out'
  has 'uploading coverage.out'
  requests 2
  # The first request carried second.out, the last coverage.out. Not
  # `head | grep -q`: under pipefail, grep quitting at the first match can
  # fail the pipe with head's SIGPIPE (ShellCheck SC2337).
  grep -qF 'example.com/m/b.go' <<<"$(head -1 "$dir/requests.jsonl")" || {
    echo "FAIL: the first request did not carry second.out"; exit 1; }
  check '{"profiles": null}'
fi

echo "--- two files, failed gate, FAIL_ON_GATE=true: exit 3 under FAIL_ON_ERROR=false"
printf '%s\n' "$gate" >"$dir/response.json"
upload 3 -e TOKEN=e2e-token -e FILES='second.out, coverage.out' \
  -e FAIL_ON_GATE=true -e FAIL_ON_ERROR=false
has '✖ coverage gate failed'
if [ "$several" = new ]; then requests 1; else requests 2; fi
rm -f "$dir/response.json"

# Two JUnit reports for TEST_RESULTS' glob: three cases, one failed, one
# skipped, which the fake server counts as the real one does.
mkdir "$dir/junit"
ja="<testsuite name='a'><testcase name='TestA' time='1.5'/><testcase name='TestB' time='0.1'><failure/></testcase></testsuite>"
jb="<testsuite name='b'><testcase name='TestC' time='0.2'><skipped/></testcase></testsuite>"
printf '%s\n' "$ja" >"$dir/junit/a.xml"
printf '%s\n' "$jb" >"$dir/junit/b.xml"
reports='"reports": ["'"$ja"'\n", "'"$jb"'\n"], "filenames": {"reports": ["a.xml", "b.xml"]}'
no_command="has no upload-tests command, so the test results were not uploaded: use a newer pipe release"
refused="the test-results upload failed (see above); test results never fail the step"

echo "--- TEST_RESULTS with TOKEN and PART, upload-tests $tests"
upload 0 -e TOKEN=e2e-token -e PART=unit -e TEST_RESULTS='junit/*.xml, nope-*.xml'
check '{"authorization": "Bearer e2e-token", "part": "unit"}'
if [ "$tests" = supported ]; then
  has "no test-results files match 'nope-*.xml'"
  has 'uploading test results: junit/a.xml junit/b.xml'
  has 'uploaded test results for 0123456: 3 cases (1 failed, 1 skipped)'
  [[ $out == *'uploaded 1 file(s)'*'uploading test results'* ]] || {
    echo "FAIL: the test results did not go up after the coverage upload"; exit 1; }
  test_results 1
  check '{"authorization": "Bearer e2e-token", "part": "unit", '"$reports"'}' test-results.json
else
  has "$no_command"
  lacks 'uploading test results'
  test_results 0
fi

echo "--- TEST_RESULTS, failed gate, FAIL_ON_GATE=true: still exit 3, upload-tests $tests"
printf '%s\n' "$gate" >"$dir/response.json"
upload 3 -e TOKEN=e2e-token -e FAIL_ON_GATE=true -e FAIL_ON_ERROR=false \
  -e TEST_RESULTS='junit/*.xml'
rm -f "$dir/response.json"
has '✖ coverage gate failed'
if [ "$tests" = supported ]; then
  has 'uploaded test results for 0123456: 3 cases (1 failed, 1 skipped)'
  test_results 1
  check '{"authorization": "Bearer e2e-token", "part": null, '"$reports"'}' test-results.json
else
  has "$no_command"
  test_results 0
fi

# A CLI without the command never reaches the server, so this case is for
# one that has it.
if [ "$tests" = supported ]; then
  echo "--- TEST_RESULTS refused by the server: a warning, the step passes"
  # FAIL_ON_ERROR is left at its default, true: it does not cover test results.
  printf '500\n' >"$dir/test-results-status"
  upload 0 -e TOKEN=e2e-token -e TEST_RESULTS='junit/*.xml'
  rm -f "$dir/test-results-status"
  has 'the fake server refuses these test results'
  has "$refused"
  test_results 1
  tests="the test results went up after the coverage upload, a failed gate or a refused test-results upload leaving the step's status as it was"
else
  tests="a CLI without upload-tests left the test results out with a warning"
fi
echo "e2e passed: $want uploaded through the pipe, by token and by OIDC; a failed gate fails the step only with FAIL_ON_GATE; two files went up the $several CLI's way; $tests"
