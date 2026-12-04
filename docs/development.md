# Development

## Repository layout

```text
.
├── Dockerfile                    # Alpine + autossh + openssh-client, ENTRYPOINT start_tunnel.sh
├── src/start_tunnel.sh           # the whole logic: key copy, NODE_IP, passphrase, autossh
├── docker-compose.yaml           # local test setup (placeholders)
├── ssh-reverse-tunnel/           # Helm chart
│   ├── Chart.yaml
│   ├── values.yaml
│   └── templates/
│       ├── _helpers.tpl
│       ├── deployment.yaml       # env from config.* and forwards[], Secret volume, DNS + securityContext
│       └── secret.yaml           # only rendered when ssh.existingSecret is empty
├── .gitea/workflows/ci.yml       # version -> build -> checks -> Quality Gate (PR) / publish (main)
├── .gitea/scripts/capture-next-release.js  # semantic-release plugin: version + notes -> release-next/
├── .releaserc.yml                # semantic-release rules (read-only dry-run in CI)
├── .commitlintrc.json            # Conventional Commits rules (enforced on pull requests)
├── .trivyignore                  # documented misconfig suppressions (trivy config is blocking)
├── docs/                         # this documentation
├── mkdocs.yml                    # builds with MkDocs (Material) and Zensical
└── .pages.yml                    # docs publish prefix
```

## Local checks

```bash
# Shell script
shellcheck src/start_tunnel.sh

# Image
docker build -t ssh-reverse-tunnel:dev .
docker run --rm -v "$PWD/tunnel_key:/etc/ssh-secret/tunnel_key:ro" \
  -e REMOTE_HOST=jump.example.com -e REMOTE_PORT=2222 -e REMOTE_USER=tunnel \
  -e TUNNEL_FORWARDS="-R 127.0.0.1:9999:127.0.0.1:8080" ssh-reverse-tunnel:dev

# Chart
helm lint ssh-reverse-tunnel
helm template test ssh-reverse-tunnel -f ssh-reverse-tunnel/values.yaml
helm install test ssh-reverse-tunnel --namespace ssh-reverse-tunnel --dry-run --debug

# Misconfiguration scan (same gate as CI; Helm chart gets rendered)
trivy config --severity HIGH,CRITICAL --exit-code 1 .

# Commit messages (same rules as CI)
npx --yes --package @commitlint/cli --package @commitlint/config-conventional \
  commitlint --from origin/main --to HEAD

# Workflow file
actionlint .gitea/workflows/ci.yml

# Would this merge produce a release? (read-only)
npx --yes --package semantic-release --package @semantic-release/commit-analyzer \
  --package @semantic-release/release-notes-generator semantic-release --dry-run

# Documentation (MkDocs)
pip install mkdocs-material
mkdocs serve --strict

# Documentation (Zensical — same mkdocs.yml, no changes)
pip install zensical
zensical serve
```

## CI pipeline

`.gitea/workflows/ci.yml` follows the organisation's standard flow
**version → build → checks → Quality Gate (pull request) / publish (main)**.
All jobs run in the pinned CI toolbox image; the runner's Docker daemon is
reached through its socket (no `dind` service).

| Job | When | What | Gate |
|-----|------|------|------|
| `version` | push to `main` | `semantic-release --dry-run` — computes the next version and release notes from Conventional Commits (`.releaserc.yml`), **read-only**, result passed on as artifact | – |
| `build` | PR + push to `main` | Builds the image and pushes it as `:<full commit SHA>` (OCI labels version/revision/source) | blocking |
| `gitleaks` | PR | secret scan over the **full history** | blocking |
| `trivy-misconfig` | PR | `trivy config` on Dockerfile and the rendered chart, HIGH/CRITICAL | blocking (`.trivyignore` holds documented exceptions) |
| `shellcheck` | PR | lint of `src/start_tunnel.sh` | blocking |
| `helm-lint` | PR | `helm lint` + `helm template` | blocking |
| `commit-msg` | PR | `commitlint` over every commit in the PR (`origin/main..HEAD`) | blocking |
| `Quality Gate` | PR | aggregates the jobs above; usable as required status check | blocking |
| `publish` | push to `main` with releasable commits | `vX.Y.Z` tag on the merge commit, Gitea release with the notes, image aliases from the tested `:<sha>` image, moving git tag `latest` | blocking |

Repository settings the publish job needs (owner): secret
`RELEASE_GITEA_TOKEN` (token of the user named in variable `RELEASE_USER`)
and secret `DOCKER_AUTH_CONFIG` (Docker Hub login for build and publish).

Image tags:

| Tag | Meaning |
|-----|---------|
| `:<sha>` | the artifact a pipeline built and tested — canonical reference |
| `vX.Y.Z` | immutable release (same digest as the `:<sha>` image of the merge commit) |
| `vX.Y`, `vX` | moving minor/major aliases |
| `latest` | most recent release |

## Commit and pull-request conventions

- [Conventional Commits](https://www.conventionalcommits.org/) — `feat:`,
  `fix:`, `ci:`, `docs:`, `chore(deps):` (Renovate uses the latter).
- Open a pull request against `main`; the pipeline must be green before
  merge. Dependencies are updated by Renovate; do not commit lockfile-style
  bumps by hand.
- Never commit keys, tokens or real host names/IPs — use the documentation
  placeholders (`example.com`, `203.0.113.0/24`). gitleaks checks the whole
  history, so a secret in a later-removed file still fails the build.

## Release

Releases are automatic. Nothing to tag or bump by hand:

1. Merges into `main` carry Conventional Commit subjects (`feat:`, `fix:`,
   `ci:`, `chore(deps):`, …). Pull requests are checked by `commitlint`.
2. On the push to `main`, the `version` job derives the next version from the
   commits since the last `v*` tag — `feat` → minor, `fix`/`ci`/`chore(deps)`
   → patch, `BREAKING CHANGE:`/`!` → major (pre-1.0: minor). Commits of type
   `docs`, `chore`, `refactor` or `test` alone do not create a release.
3. `publish` tags the merge commit `vX.Y.Z`, creates the Gitea release with
   the generated notes, points the image aliases at the tested `:<sha>`
   image and moves the `latest` tag. Re-runs are idempotent; an existing tag
   on a different commit is never overwritten.

The chart version in `ssh-reverse-tunnel/Chart.yaml` is maintained by hand
and does not have to match the release number; the release version is carried
by the git tag and the image tags. The starting point of the automatic
history is the baseline tag `v0.1.3` (the state that was open-sourced).

## Documentation workflow

Navigation is **not** maintained by hand: the order lives in `docs/.nav.yml`
(`awesome-nav`, also understood natively by Zensical); every page or folder
you add under `docs/` is appended automatically, so a new page needs no entry
anywhere. The same works per sub-directory with its own `.nav.yml`.

`docs/` is plain Markdown with Mermaid diagrams in fenced `mermaid` blocks —
they render on the forge, on GitHub and in the built site. The Mermaid runtime
is **vendored** (`docs/assets/javascripts/mermaid.min.js`, loaded through
`extra_javascript`) instead of Material's default CDN fetch from unpkg.com, so
the site has no third-party dependency and works in networks that block CDNs.
To update it, download the UMD build of the current `mermaid@11` release
(<https://unpkg.com/mermaid@11/dist/mermaid.min.js>), replace the file and
note the version in `mkdocs.yml`. Keep `mkdocs.yml`
free of MkDocs-only plugins so that Zensical can build the same configuration.
The org-wide *Pages* workflow publishes the site to
`https://docs.hennige-it.de/<prefix>/` on every push to `main` that touches
`docs/`, `mkdocs.yml`, `requirements-docs.txt` or `.pages.yml`; the prefix is
pinned in `.pages.yml`.

## Mirrors

The canonical repository is the one on the forge. Mirrors (for example on
GitHub) are read-only: issues and pull requests there are disabled and
changes are pushed in one direction only.
