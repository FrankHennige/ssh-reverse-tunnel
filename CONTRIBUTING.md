# Contributing

Thanks for considering a contribution to **ssh-reverse-tunnel**. This document
explains how to set up your environment, run the checks, and submit a pull
request that passes CI.

## Repository layout

```text
.
├── Dockerfile                    # Alpine + autossh + openssh-client
├── src/start_tunnel.sh           # entrypoint: key copy, NODE_IP, passphrase, autossh
├── docker-compose.yaml           # local test setup (placeholders)
├── ssh-reverse-tunnel/           # Helm chart
│   ├── Chart.yaml
│   ├── values.yaml
│   └── templates/
│       ├── _helpers.tpl
│       ├── deployment.yaml
│       └── secret.yaml
├── .gitea/workflows/ci.yml       # version → build → checks → Quality Gate / publish
├── .releaserc.yml                # semantic-release rules
├── .commitlintrc.json            # Conventional Commits rules
├── docs/                         # MkDocs documentation site
└── mkdocs.yml
```

## Prerequisites

- [Docker](https://docs.docker.com/get-docker/) (with BuildKit)
- [Helm](https://helm.sh/docs/intro/install/) ≥ 3.x
- [shellcheck](https://github.com/koalaman/shellcheck) (or `brew install shellcheck`)
- [Trivy](https://aquasecurity.github.io/trivy/) (optional, for local misconfig scan)
- Node.js ≥ 18 (for commitlint via `npx`)

## Local checks

Run these before pushing — they mirror the CI gates exactly:

```bash
# Shell script
shellcheck src/start_tunnel.sh

# Docker image build
docker build -t ssh-reverse-tunnel:dev .

# Helm chart
helm lint ssh-reverse-tunnel
helm template test ssh-reverse-tunnel -f ssh-reverse-tunnel/values.yaml

# Misconfiguration scan (same gate as CI; renders the Helm chart)
trivy config --severity HIGH,CRITICAL --exit-code 1 .

# Commit messages (Conventional Commits, same rules as CI)
npx --yes --package @commitlint/cli --package @commitlint/config-conventional \
  commitlint --from origin/main --to HEAD
```

## Commit conventions

This repository uses [Conventional Commits](https://www.conventionalcommits.org/),
enforced by `commitlint` in CI. Allowed types:

| Type | Use for |
|------|---------|
| `feat` | New features (minor bump) |
| `fix` | Bug fixes (patch bump) |
| `docs` | Documentation only |
| `ci` | CI / workflow changes |
| `chore` | Maintenance, dependencies, non-user-facing |
| `perf` | Performance improvements |
| `refactor` | Code restructuring without behaviour change |
| `test` | Adding or fixing tests |
| `build` | Build system / packaging changes |

Breaking changes: append `!` after the type (`feat!:`) or add a
`BREAKING CHANGE:` footer.

Example:

```
feat(chart): add podDisruptionBudget template

Add an optional PDB so the operator can control rollout disruption.
```

## Pull request process

1. **Fork** the repository (or work from a branch if you have write access).
2. **Branch** off `main`: `git checkout -b <type>/<short-description>`.
3. **Commit** with Conventional Commits format.
4. **Push** and open a pull request against `main`.
5. **CI must be green** — the Quality Gate aggregates all required jobs
   (gitleaks, trivy-misconfig, shellcheck, helm-lint, commit-msg).
6. A maintainer reviews and merges.

### PR title

Use the same Conventional Commits format: `<type>(<scope>): <description>`.

## Code of conduct

This project follows the [Contributor Covenant v2.1](CODE_OF_CONDUCT.md).

## License

By contributing, you agree that your contributions will be licensed under the
[MIT License](LICENSE).
