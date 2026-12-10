# Changelog

Changes merged since the last release wait under `## Unreleased`; the
next release moves them under its version.

## 0.48.0

- Bake gocov CLI v0.45.1 (was v0.45.0).

## 0.47.0

- Bake gocov CLI v0.45.0 (was v0.44.0).
- Add the TEST_RESULTS variable: JUnit XML reports, comma-separated globs,
  uploaded after the coverage, whatever came of it, for the slowest tests
  on the repository's page. Test results never fail the step: every
  problem with them is a warning, whatever FAIL_ON_ERROR says.

## 0.46.0

- Bake gocov CLI v0.44.0 (was v0.43.0).

## 0.45.0

- Bake gocov CLI v0.43.0 (was v0.42.0).

## 0.44.0

- Bake gocov CLI v0.42.0 (was v0.41.0).
- Several files in FILES are now one upload, merged into one report: a
  line any of them covers is covered. Each used to be its own upload,
  replacing the one before, so only the last file counted. The files must
  share a format; reports of different formats are separate pipe steps,
  each with its own PART.

## 0.43.0

- Bake gocov CLI v0.41.0 (was v0.40.0).

## 0.42.0

- Bake gocov CLI v0.40.0 (was v0.39.0).
- With FAIL_ON_GATE on, an OIDC upload the server refuses now counts as an
  upload that failed, where it passed: its gate went unchecked.
  FAIL_ON_ERROR decides whether that fails the step or warns.

## 0.41.0

- Bake gocov CLI v0.39.0 (was v0.38.0).
- Add the FAIL_ON_GATE variable: fail the step, with exit status 3, when
  the commit fails its coverage gate, whatever FAIL_ON_ERROR says.

## 0.40.0

- Bake gocov CLI v0.38.0 (was v0.37.0).

## 0.39.0

- Bake gocov CLI v0.37.0 (was v0.36.0).
- Add the IGNORE variable: glob patterns for files to leave out of the
  report, on top of the repository's own Ignored files setting.
- Lead the README with tokenless OIDC uploads and name the languages the
  CLI detects, .NET and Swift included.

## 0.38.0

- Bake gocov CLI v0.36.0 (was v0.35.0).

## 0.37.0

- Bake gocov CLI v0.35.0 (was v0.34.0).

## 0.36.0

- Bake gocov CLI v0.34.0 (was v0.33.0).

## 0.35.0

- Bake gocov CLI v0.33.0 (was v0.32.0).

## 0.34.0

- Bake gocov CLI v0.32.0 (was v0.31.0).

## 0.33.0

- Bake gocov CLI v0.31.0 (was v0.30.1).

## 0.32.0

- Bake gocov CLI v0.30.1 (was v0.30.0).

## 0.31.0

- Bake gocov CLI v0.30.0 (was v0.29.0).

## 0.30.0

- Bake gocov CLI v0.29.0 (was v0.28.0).

## 0.29.0

- Bake gocov CLI v0.28.0 (was v0.27.5).

## 0.28.0

- Bake gocov CLI v0.27.5 (was v0.27.4).

## 0.27.0

- Bake gocov CLI v0.27.4 (was v0.27.3).

## 0.26.0

- Bake gocov CLI v0.27.3 (was v0.27.2).

## 0.25.0

- Bake gocov CLI v0.27.2 (was v0.27.1).

## 0.24.0

- Bake gocov CLI v0.27.1 (was v0.27.0).

## 0.23.0

- Bake gocov CLI v0.27.0 (was v0.26.4).

## 0.22.0

- Bake gocov CLI v0.26.4 (was v0.26.3).

## 0.21.0

- Bake gocov CLI v0.26.3 (was v0.26.2).

## 0.20.0

- Bake gocov CLI v0.26.2 (was v0.26.1).

## 0.19.1

- Fix the arm64 image: it baked the amd64 gocov CLI (0.18.0 and 0.19.0 at
  least), so the pipe failed with an exec format error on arm64 runners.
  Still gocov CLI v0.26.1.

## 0.19.0

- Bake gocov CLI v0.26.1 (was v0.26.0).

## 0.18.0

- Bake gocov CLI v0.26.0 (was v0.25.0).

## 0.17.0

- Bake gocov CLI v0.25.0 (was v0.24.0).

## 0.16.0

- Bake gocov CLI v0.24.0 (was v0.23.0).

## 0.15.0

- Bake gocov CLI v0.23.0 (was v0.22.0).

## 0.14.0

- Bake gocov CLI v0.22.0 (was v0.21.0).

## 0.13.0

- Bake gocov CLI v0.21.0 (was v0.20.0).

## 0.12.0

- Bake gocov CLI v0.20.0 (was v0.19.0).

## 0.11.0

- Bake gocov CLI v0.19.0 (was v0.18.0).

## 0.10.0

- Bake gocov CLI v0.18.0 (was v0.17.0).

## 0.9.0

- Bake gocov CLI v0.17.0 (was v0.16.0).

## 0.8.0

- Bake gocov CLI v0.16.0 (was v0.15.0).

## 0.7.0

- Bake gocov CLI v0.15.0 (was v0.14.0).

## 0.6.0

- Bake gocov CLI v0.14.0 (was v0.13.2).

## 0.5.0

- Bake gocov CLI v0.13.2 (was v0.13.1).

## 0.4.0

- Bake gocov CLI v0.13.1 (was v0.12.0).

## 0.3.0

- Bake gocov CLI v0.12.0 (was v0.9.0). Uploads from Bitbucket Pipelines now
  carry the provenance the upload page shows — commit subject and author,
  the build number and a link back to the pipeline run — and PR builds are
  measured against the default branch when the PR's own branch has no
  earlier passing upload, so before -> after and diff coverage appear on the
  builds that need them most.

## 0.2.0

- Bake gocov CLI v0.9.0, which merges multiple coverage reports per commit:
  give each matrix job's upload a distinct `PART` and the server combines
  them into one report (status, badge, gate, PR comment).
- Broaden the catalog description and tags to reflect multi-language support
  (JavaScript/TypeScript, Java, Python) alongside Go.
- Security: enable `DEBUG=true` command tracing only after the token is
  exported, so the trace can no longer print `export GOCOV_TOKEN=<token>`.

## 0.1.1

- pipe.yml is ASCII-only so the Atlassian pipe catalog's validator can
  parse it. No functional changes.

## 0.1.0

- Initial release: uploads Go (and lcov/JaCoCo/Cobertura/Clover/SimpleCov)
  coverage profiles to gocov with `FILES`, `TOKEN`, `PART`, `SERVER`,
  `FAIL_ON_ERROR` and `DEBUG` variables. gocov CLI v0.8.3 baked into the
  image; multi-arch (amd64 + arm64).
