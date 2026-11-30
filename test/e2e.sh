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
# FAIL_ON_ERROR=false, without it the gate is only reported. Offline and
# secret-free, so it gates the bump PRs a gocov release opens here: the
# server side of a release is already smoke-tested by gocov's own deploy.
set -euo pipefail

IMG=${1:?usage: e2e.sh <image>}
cd "$(dirname "$0")/.."
want=$(sed -n 's/^ARG GOCOV_VERSION=\(v[0-9][0-9.]*\) *$/\1/p' Dockerfile)
[ -n "$want" ] || { echo "no ARG GOCOV_VERSION in Dockerfile" >&2; exit 1; }

dir=$(mktemp -d "$PWD/e2e-scratch.XXXXXX")
chmod 777 "$dir"
port=18765
python3 test/fake_server.py "$port" "$dir" &
server=$!
trap 'kill "$server" 2>/dev/null; rm -rf "$dir"' EXIT
for _ in $(seq 1 50); do
  (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && break
  sleep 0.1
done

printf 'mode: atomic\nexample.com/m/a.go:1.1,3.2 1 1\n' >"$dir/coverage.out"

# The build every upload below reports, as Bitbucket's environment names it.
repo=gocov/e2e
commit=0123456789abcdef0123456789abcdef01234567
branch=main

# upload <exit status> <docker run args...>: one upload through the pipe as
# a Bitbucket step would run it, with the given variables on top of the
# build environment. The pipe must exit with that status, the CLI must
# report the fake server's answer and a request must have reached the
# server. Leaves the pipe's output in $out and the request in
# $dir/request.json, removed first so a stale one cannot pass.
#
# The pipe's container reaches the fake server as host.docker.internal,
# over Docker's bridge. Not --network host: Bitbucket's own runners refuse
# it, their Docker daemon running with user namespaces.
upload() {
  local want_rc=$1 rc=0
  shift
  rm -f "$dir/request.json"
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

# has <text>: the last upload's output must contain it.
has() {
  grep -qF -- "$1" <<<"$out" || { echo "FAIL: the output has no '$1'"; exit 1; }
}

# check <json object>: compare $dir/request.json with what the upload
# should have sent. "authorization" is the header; every other key is a
# multipart field, null meaning the field must be absent. The uploader, the
# build and the profile are checked on every upload.
check() {
  python3 - "$dir/request.json" "$1" "$want" "$repo" "$commit" "$branch" <<'PY'
import json, sys
path, case, version, repo, commit, branch = sys.argv[1:]
req = json.load(open(path))
got = {**req["fields"], "authorization": req["authorization"]}
want = {"uploader": "gocov " + version, "repo": repo, "commit": commit,
        "branch": branch, **json.loads(case)}
bad = [f"{k}: got {got.get(k)!r}, want {w!r}" for k, w in want.items() if got.get(k) != w]
if "example.com/m/a.go" not in got.get("profile", ""):
    bad.append("profile: the coverage file did not arrive")
if bad:
    print("FAIL:\n  " + "\n  ".join(bad)); sys.exit(1)
PY
}

echo "--- token upload with IGNORE"
# Commas and a newline in one value: the CLI splits the list and sends one
# ignore field per pattern.
upload 0 -e TOKEN=e2e-token -e IGNORE="$(printf 'cmd/preview/**, *_mock.go\ngen/**')"
check '{"authorization": "Bearer e2e-token", "oidc_token": null,
        "ignore": ["cmd/preview/**", "*_mock.go", "gen/**"]}'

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

echo "e2e passed: $want uploaded through the pipe, by token and by OIDC; a failed gate fails the step only with FAIL_ON_GATE"
