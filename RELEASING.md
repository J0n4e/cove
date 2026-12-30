# Releasing Cove

Releases are built, signed and attested by GitHub Actions (`.github/workflows/build-app.yml`). The in-app
updater installs a release only if `Cove.zip.sig` verifies against the public key built into the app, so a
zip uploaded by hand is refused. It also ignores tags that aren't `v` plus 2–4 numbers (`v1.17.2`) and refuses a
zip whose app has a different bundle id, a `CoveVersion` other than the tag, or a version that isn't newer, so
always release with `VERSION` equal to the tag.

The signing secrets live in the GitHub **Environment `release`**, which only `v*` tags may use, and a **tag
ruleset** lets only the repository owner create `v*` tags. Pull requests to `main` and
*Run workflow* run the unit tests and build without any secrets (ad-hoc signature). Pull requests to `Development`
and pushes to branches run nothing: GitHub has few Macs, so a beta is tested and built once, by its tag.

A tag run has two jobs:
- **`build-release`** checks out the tag and runs the unit tests, `make-app.sh` and the smoke test with **no
  secrets** and a read-only token. It uploads the ad-hoc signed `Cove.app` as an artifact.
- **`sign`** is the only job in the `release` environment. It does **not** check out or run any repository code
  (no `swift`, no `make-app.sh`, no `scripts/`): it refuses tags whose commit isn't on an allowed branch (below),
  checks the artifact's bundle id and `CoveVersion` = tag, re-signs the app with the certificate (same
  flags as `make-app.sh`; on Linux with `rcodesign`, pinned by checksum, so it needs no Mac), zips it, signs `Cove.zip` with `openssl` (raw 64-byte Ed25519 signature, the format the
  updater checks), checks the key against the one installed apps trust (read as text through the API), attests
  it and creates the draft. A lint step in both build jobs fails CI if the `sign` job mentions `swift `,
  `make-app.sh` or `./scripts/`.

What this does **not** do: whatever is merged into `Development` (betas) or `main` (releases) is what gets built
and signed. There is no required reviewer on the environment; the protection is the owner-only tag ruleset, the
branch check and review of pull requests before merging. Code from a merged PR can no longer read the signing
secrets, but it can still make the app itself do something bad, which the owner then signs by tagging it.

**Branch check:** `vX.Y.Z-beta.N` tags must point at a commit on `Development` or `main`, all other `v*` tags at a
commit on `main` (GitHub compare API); otherwise the `sign` job stops before touching a secret.

## One-time setup (repository owner)

1. **Environment** (Settings → Environments → New environment → `release`):
   - *Deployment branches and tags* → **Selected branches and tags** → *Add deployment branch or tag rule* →
     Ref type **Tag**, pattern `v*`. Do not add any branch rule.
   - *Required reviewers*: not used (the owner tags releases through the API). Adding yourself is possible and
     makes each release wait for *Review deployments → Approve*.
2. **Update-signing key** (Ed25519), stored in the environment:
   ```sh
   swift scripts/make-update-key.swift
   gh secret set COVE_UPDATE_KEY --env release -R J0n4e/cove < update-key.private
   ```
   Put the printed **public key** into `Sources/Updater.swift` (`static let publicKey = "..."`) in a PR.
   Save `update-key.private` in your password manager, then delete it. **Never commit it.**
3. **Code-signing certificate** (self-signed, gives every release the same identity). Note: without an Apple
   Developer ID (Team ID) macOS still ties Keychain items to each exact build, so Cove keeps sign-ins in its
   preferences file for now (sealed with a per-Mac key, see SECURITY.md); Keychain storage returns once releases are signed with a Developer ID:
   ```sh
   scripts/make-signing-cert.sh --github     # creates cove-signing.p12, sets CODESIGN_P12 / CODESIGN_P12_PASSWORD in "release"
   ```
   Save `cove-signing.p12` and its password in your password manager, then delete the file.
4. **No signing secrets at repository level.** Settings → Secrets and variables → Actions → *Repository
   secrets* must not contain `COVE_UPDATE_KEY`, `CODESIGN_P12` or `CODESIGN_P12_PASSWORD` (any workflow on any
   branch can read repository secrets).
5. **Protect the release tags** (Settings → Rules → Rulesets → New ruleset → *New tag ruleset*):
   name `release-tags`, enforcement **Active**, *Bypass list* → **Repository admin**, target → *Include by
   pattern* `v*`, rules **Restrict creations**, **Restrict updates**, **Restrict deletions**, **Block force
   pushes**.
6. **Protect the branches** (Settings → Rules → Rulesets → New branch ruleset), for `main` and `Development`:
   *Restrict deletions*, *Block force pushes*, *Require a pull request before merging* (1 approval for `main`).
   Also turn on two-factor authentication for every account with write access, and
   *Settings → Code security → Private vulnerability reporting*.

Only the repository owner can add environments, secrets and rulesets.

## Each release

1. All changes go into `Development` through pull requests. They are tested by the next beta tag, or before that with
   *Run workflow* on the branch.
2. **Test build:** Actions → *Build Cove.app* → *Run workflow* on `Development`, with a version **one below** the
   coming release (for example `v1.18.4` when releasing `v1.18.5`), so the test app can still update to the real
   release. This builds an ad-hoc signed artifact without secrets and without creating a release.
3. The **owner** tests that build and gives the OK.
4. Open a PR `Development` → `main` and merge it when CI is green.
5. The **owner** tags the merge commit on `main` as `vX.Y.Z` (other accounts are blocked by the tag ruleset),
   either with git or through the GitHub API:
   ```sh
   git checkout main && git pull
   git tag v1.18.5 && git push origin v1.18.5
   ```
6. `build-release` runs the unit tests (a failure stops the release), builds and smoke-tests the app without
   secrets. Then `sign` signs it with the certificate, signs `Cove.zip` with the Ed25519 update key, adds a build
   attestation (a failure stops the release; re-run the job) and creates a **draft** release with `Cove.zip`
   and `Cove.zip.sig`.
7. **Verify** the draft: the job already checks `Cove.zip.sig` against the key installed apps trust; download both
   files and check the attestation (below) before publishing.
8. Write the release notes and **Publish**. Pre-releases are only offered to apps with *Get beta versions* on. The notes (Markdown) are what
   the Software Update and What's New windows show, so write them for users.
   The bug report form (`.github/ISSUE_TEMPLATE`) that **Help → Report an Issue…** prefills is read from `main`,
   so changes to it reach users only after `Development` is merged into `main`.

Anyone can check that a download came from this repository's workflow:
`gh attestation verify Cove.zip -R J0n4e/cove`.

## Beta releases

Betas let testers (Settings → About → Updates → *Get beta versions*) get the next version before it is official.

1. Tags are `vX.Y.Z-beta.N` (`v1.19.9-beta.1`, `-beta.2`, …), for the version that will be released next.
2. Betas are **not** merged into `main`: the owner tags the current `Development` head commit directly (the
   tag ruleset allows `v*` tags for the admin token on any commit):
   ```sh
   git fetch origin && git tag v1.19.9-beta.1 origin/Development && git push origin v1.19.9-beta.1
   ```
3. This is the only test run a beta gets; if it fails, nothing is signed: fix it on `Development` and tag the next
   number. `build-release` and `sign` run exactly as for a release (tests, signing, update signature) and builds with
   `CoveVersion` = the tag. For a `-beta.` tag it creates the draft as a **pre-release** titled
   `Cove vX.Y.Z-beta.N (beta)`.
4. Write the notes and publish it **as a pre-release; never tick "Set as the latest release"**. GitHub's
   `releases/latest` skips pre-releases, so apps without the beta toggle (and all apps up to v1.19.8) never see it.
5. **Official release:** merge `Development` into `main` as usual and tag `vX.Y.Z` (no suffix) on `main`. It is
   newer than every `vX.Y.Z-beta.N`, so beta users move to it and everyone else gets it as before.

Order: `v1.19.9` > `v1.19.9-beta.2` > `v1.19.9-beta.1` > `v1.19.8`. The updater never downgrades: turning the
toggle off on a beta offers nothing until an official release of that number or newer exists.

## Changing the update key (lost or leaked key)

The `sign` job always verifies the signature against the public key in the **latest published release**
(the key installed apps trust), not the one in the commit being built. A rotation therefore takes one release:

1. On a Mac: `swift scripts/make-update-key.swift`. Save `update-key.private` in your password manager.
   **Do not** put it into GitHub yet.
2. PR: put the new public key into `Sources/Updater.swift`.
3. Tag and publish that release. It is signed with the **old** private key (still in GitHub) and the workflow
   shows a "Key rotation" notice. Every installed app accepts it and from then on trusts the new key.
4. Only after it is **published**: set the new key with
   `gh secret set COVE_UPDATE_KEY --env release -R J0n4e/cove < update-key.private`, delete the old secret,
   then delete the local file.

The order is enforced: a release signed with the wrong key fails in CI instead of shipping. Users who skip the
rotation release and update later get "signature is not valid" and must download Cove once from GitHub, so
leave the rotation release as the latest one for a week or two.

**Certificate:** make a new one and update the two secrets in the `release` environment. It doesn't affect
updates or sign-ins.
