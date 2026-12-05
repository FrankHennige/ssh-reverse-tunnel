---
name: Pull Request
about: Propose a change to this project
title: ''
labels: []
assignees: []
---

## What

A short description of what this PR does and why.

## How it was tested

- [ ] `shellcheck src/start_tunnel.sh`
- [ ] `docker build -t ssh-reverse-tunnel:dev .`
- [ ] `helm lint ssh-reverse-tunnel`
- [ ] `helm template test ssh-reverse-tunnel -f ssh-reverse-tunnel/values.yaml`
- [ ] `trivy config --severity HIGH,CRITICAL --exit-code 1 .`
- [ ] CI Quality Gate green

## Checklist

- [ ] Commit messages follow Conventional Commits (see CONTRIBUTING.md)
- [ ] No sensitive values (IPs, hostnames, keys) added — gitleaks passes
- [ ] Documentation updated if user-facing behaviour changed
