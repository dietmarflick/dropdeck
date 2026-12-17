---
name: finalize-feature
description: >-
  Finalizes a completed feature or bug fix in DropDeck by proposing a version
  bump, updating docs/release-notes.md, ensuring a feature/fix branch,
  committing and pushing changes, opening a pull request, watching and fixing
  CI builds, rebase-merging upon approval, and tagging and watching a new
  GitHub Release. Use when the user asks to finalize, wrap up, ship, create a
  PR for, or release a feature or fix.
---

# Finalize Feature & Release

End-to-end workflow for shipping a completed feature or bug fix to `main` and
publishing a GitHub Release in DropDeck.

## Prerequisites & Conventions

- Uses `git` and GitHub CLI (`gh`) against `origin`, targeting `main`.
- Release versions use SemVer tags `v<MAJOR>.<MINOR>.<PATCH>` (for example,
  `v0.7.0`).
- **Do not** bump `client/pubspec.yaml`: `.github/workflows/release.yml`
  automatically derives Android `versionName` and a monotonic `versionCode`
  from the pushed `v*` tag.
- Always run Go checks with `CGO_ENABLED=0`.

---

## Steps

### 1. Inspect Changes & Propose Version Number

1. Fetch the latest refs and tags from `origin` and locate the most recent
   `v*` tag:
   ```bash
   git fetch origin --tags
   git tag --sort=-v:refname
   ```
2. Inspect all pending work (working tree changes plus any commits ahead of
   `origin/main`):
   ```bash
   git status
   git diff
   git log origin/main..HEAD --oneline
   ```
3. Classify the scope of the changes:
   - **New feature or significant user-facing capability**: propose the next
     **minor** version (`vX.(Y+1).0`).
   - **Bug fix, refactor, or small improvement**: propose the next
     **patch/fix** version (`vX.Y.(Z+1)`).
4. Ask the user to confirm the version number before editing files—present the
   recommended version first, also offer the alternative bump (minor vs. patch),
   and allow a custom version.

### 2. Update Release Notes (`docs/release-notes.md`)

1. Read the top of `docs/release-notes.md` to match its exact formatting.
2. Insert a new `## vX.Y.Z` section directly beneath `# Release Notes`,
   separated from the previous version by `---`:
   - Use `### Highlights` for new features.
   - Use `### Fixes & Improvements` for bug fixes and refinements.
   - Write concise, bold-titled bullet points summarizing user-facing changes
     and notable technical details.

### 3. Ensure a Feature or Fix Branch

1. Check the active branch:
   ```bash
   git branch --show-current
   ```
2. If on `main` (or in a detached `HEAD` state), create and switch to a
   descriptive branch matching repository conventions (`feat/<short-kebab-slug>`
   for minor releases, `fix/<short-kebab-slug>` for patch releases) while
   keeping all working tree edits intact:
   ```bash
   git checkout -b <feat|fix>/<short-kebab-slug>
   ```
3. If already on a non-`main` feature or fix branch, remain on it.

### 4. Commit and Push All Changes

1. Review `git status` and `git diff --stat` to confirm only intended changes are
   present (no stray files, build outputs, or secrets).
2. If not already verified after the final code edit, run local CI-equivalent
   checks:
   ```bash
   cd backend
   CGO_ENABLED=0 go vet ./...
   CGO_ENABLED=0 go test ./...
   ```
   ```bash
   cd client
   flutter analyze --no-fatal-infos
   flutter test
   ```
3. Stage all intended files, commit with a clear conventional commit message
   (`feat: ...` or `fix: ...`), and push to `origin` with upstream tracking:
   ```bash
   git add <files>
   git commit -m "<type>: <summary> (vX.Y.Z)"
   git push -u origin <branch>
   ```

### 5. Create a Pull Request

1. Check whether an open PR already exists for the branch:
   ```bash
   gh pr list --head <branch> --state open
   ```
2. If none exists, create a PR targeting `main` summarizing the version and the
   changes from `docs/release-notes.md`:
   ```bash
   gh pr create --base main --title "<title>" --body "<summary>"
   ```

### 6. Watch the CI Build & Fix Any Issues

1. Watch all PR checks until completion (`.github/workflows/ci.yml` runs
   **Go Backend (CGO-Free)** — `go vet`, `go test`, and cross-compiles for
   `linux/amd64`, `linux/arm64`, `windows/amd64` — and **Flutter Client** —
   `flutter pub get`, `flutter analyze --no-fatal-infos`, `flutter test`):
   ```bash
   gh pr checks <pr> --watch
   ```
   Use `gh run list --branch <branch>` to locate run IDs if needed.
2. **If any check fails**, iterate until green:
   1. Inspect the failure logs:
      ```bash
      gh run view <run-id> --log-failed
      ```
   2. Fix the issue locally and verify with the relevant backend/client checks.
   3. Commit and push the fix to the same PR branch:
      ```bash
      git add <files>
      git commit -m "fix: <what failed>"
      git push
      ```
   4. Re-watch `gh pr checks <pr> --watch` until every check passes.

### 7. Ask to Merge (Always Rebase)

1. Once all CI checks pass, report the PR URL and passing check summary to the
   user and explicitly ask for approval to merge. **Never merge without
   explicit user confirmation.**
2. When approved, merge **strictly using rebase** and delete the remote branch:
   ```bash
   gh pr merge <pr> --rebase --delete-branch
   ```
   Never use `--merge` or `--squash`.
3. If GitHub rejects the rebase due to branch divergence or conflicts:
   1. Fetch `origin/main` and rebase locally (`git fetch origin && git rebase origin/main`).
   2. Resolve any conflicts and re-run local checks.
   3. Force-push safely (`git push --force-with-lease`), wait for CI checks to
      pass again, and ask the user before merging.

### 8. Create a New Release & Watch the Release Build

1. Switch to `main` and pull the rebased commits:
   ```bash
   git checkout main
   git pull --ff-only origin main
   ```
2. Confirm the version tag does not already exist (`git tag -l vX.Y.Z`), then
   create and push an annotated tag:
   ```bash
   git tag -a vX.Y.Z -m "Release vX.Y.Z"
   git push origin vX.Y.Z
   ```
   Pushing a `v*` tag triggers `.github/workflows/release.yml`, which builds
   backend binaries (`linux/arm64`, `linux/amd64`), builds and signs
   `dropdeck.apk`, generates `SHA256SUMS.txt`, and creates the GitHub Release.
3. Locate the triggered `Release` workflow run and watch it to completion:
   ```bash
   gh run list --workflow=release.yml --limit 5
   gh run watch <run-id> --exit-status
   ```
4. If the release workflow fails, inspect the failed logs
   (`gh run view <run-id> --log-failed`) and report the exact failure to the
   user before taking corrective action (do not silently delete or move tags).
5. Once the workflow succeeds, verify the published release and report the
   release URL and attached assets to the user:
   ```bash
   gh release view vX.Y.Z
   ```
