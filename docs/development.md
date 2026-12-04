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
│       ├── deployment.yaml       # env from config.* and forwards[], Secret volume
│       └── secret.yaml           # only rendered when ssh.existingSecret is empty
├── .gitea/workflows/ci.yml       # gitleaks, trivy misconfig, build & push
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

# Documentation (MkDocs)
pip install mkdocs-material
mkdocs serve --strict

# Documentation (Zensical — same mkdocs.yml, no changes)
pip install zensical
zensical serve
```

## CI pipeline

`.gitea/workflows/ci.yml` runs on pull requests, pushes to `main`, semver tags
and manual dispatch:

| Job | When | What | Gate |
|-----|------|------|------|
| `gitleaks` | all events | `gitleaks detect` over the **full history** (`fetch-depth: 0`) | blocking |
| `trivy-misconfig` | all events | `trivy fs --scanners misconfig` on Dockerfile, chart and workflows | report-only today; will become blocking |
| `build-push` | push to `main`, semver tags | Builds the image (`--provenance=false`) and pushes to Docker Hub | blocking |

Image tags produced by `build-push`:

| Trigger | Tags |
|---------|------|
| push to `main` | `latest`, `<full commit SHA>` |
| tag `X.Y.Z` | `X.Y.Z`, `X.Y`, `X` |

`DOCKER_AUTH_CONFIG` is a repository secret (Docker Hub credentials in the
format written by `docker login`).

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

1. Merge the change into `main` (image `latest` + SHA tag is built).
2. Update `ssh-reverse-tunnel/Chart.yaml`: bump `version` (chart) and set
   `appVersion` to the commit SHA whose image the chart should pull by
   default.
3. Tag the merge commit: `git tag -a X.Y.Z -m "X.Y.Z" && git push origin X.Y.Z`.
   The CI publishes the semver image tags.
4. Users upgrade with `helm upgrade` (see
   [Installation → Upgrade](installation.md#upgrade)).

## Documentation workflow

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
