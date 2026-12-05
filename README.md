# SSH Reverse Tunnel

> **Canonical repository:** <https://git.hennige-it.de/Hennige-IT/ssh-reverse-tunnel>
> — this project lives on our own forge. Any copy on GitHub is a **read-only
> mirror**; issues and pull requests are handled on the forge.

[![CI](https://git.hennige-it.de/Hennige-IT/ssh-reverse-tunnel/actions/workflows/ci.yml/badge.svg?branch=main)](https://git.hennige-it.de/Hennige-IT/ssh-reverse-tunnel/actions?workflow=ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Docker Pulls](https://img.shields.io/docker/pulls/frankhennige/ssh-reverse-tunnel)](https://hub.docker.com/r/frankhennige/ssh-reverse-tunnel)
[![Docs](https://img.shields.io/badge/docs-docs.hennige-it.de-0D2E43)](https://docs.hennige-it.de/ssh-reverse-tunnel/)

A tiny Docker image (Alpine + `autossh`) and a Helm chart that maintain a
**persistent SSH reverse tunnel** from inside a Kubernetes cluster — or any
Docker host — to a publicly reachable jump host. Services that live behind NAT,
a firewall or a private cluster become reachable through the jump host without
a VPN, without a service mesh and without opening inbound ports on your side.

```mermaid
flowchart LR
    subgraph private["Private network / Kubernetes cluster"]
        pod["ssh-reverse-tunnel pod (autossh)"]
        traefik["Ingress controller"]
        svc["Internal service"]
    end
    subgraph edge["Public edge"]
        jump["Jump host (sshd)"]
        proxy["Reverse proxy"]
    end
    user["Client / monitoring"]
    pod -- "outbound SSH + -R forwards" --> jump
    jump -. "reverse tunnel back into the cluster" .-> pod
    pod --> traefik
    pod --> svc
    user --> proxy
    proxy --> jump
```

The tunnel pod connects **outbound** to the jump host and asks the jump host's
`sshd` to listen on one or more ports. Every connection that arrives on the
jump host is pushed back through the established session to a target the pod
can reach — typically cluster-internal services.

## Features

- **One image, one script** — Alpine, `autossh`, `openssh-client`; no shell
  framework, no sidecars. The `ENTRYPOINT` is a single Bash script.
- **Self-healing** — `autossh` restarts the session; `ServerAliveInterval`
  and `ExitOnForwardFailure` turn a broken tunnel into an *error* instead of
  a silent gap.
- **Multiple forwards from one variable** — `-R` specifications are passed as
  a space-separated list, optionally with a bind address per forward
  (`127.0.0.1:8080` vs. `0.0.0.0:22`).
- **`NODE_IP` substitution** — use the placeholder `NODE_IP` in a forward
  target and the script replaces it with the node's IP (the chart injects
  `status.hostIP`). Useful when a target is only reachable via the host
  network.
- **Passphrase-protected keys** — an optional `SSH_PASSPHRASE` is fed to
  `ssh-add` through `SSH_ASKPASS`.
- **Helm chart included** — a `Deployment` plus either a chart-managed
  `Secret` or your existing `Secret` (`existingSecret`); forwards are a list
  in `values.yaml`.
- **CI with security gates and automatic releases** — every pull request runs
  gitleaks (full history), trivy misconfiguration scanning, shellcheck, helm
  lint and commitlint; merges to `main` are released automatically from
  Conventional Commits (`vX.Y.Z` tag, Gitea release notes, image aliases).

## Quickstart

### Helm (Kubernetes)

```bash
# 1. Dedicated key pair for the tunnel (never reuse a personal key)
ssh-keygen -t ed25519 -f tunnel_key -C "ssh-reverse-tunnel" -N ""

# 2. Allow the key on the jump host — restricted to port forwarding only.
#    Append a line like this to ~/.ssh/authorized_keys of the tunnel user:
#    restrict,port-forwarding,permitlisten="8080" ssh-ed25519 AAAA... ssh-reverse-tunnel

# 3. Store the private key in a Secret
kubectl create namespace ssh-reverse-tunnel
kubectl -n ssh-reverse-tunnel create secret generic ssh-reverse-tunnel-secret \
  --from-file=tunnel_key=./tunnel_key

# 4. Install the chart
helm install ssh-reverse-tunnel ./ssh-reverse-tunnel \
  --namespace ssh-reverse-tunnel \
  --set config.remoteHost=jump.example.com \
  --set config.remotePort=2222 \
  --set config.remoteUser=jumpuser \
  --set 'forwards[0].remote=127.0.0.1:8080' \
  --set 'forwards[0].targetHost=traefik.traefik.svc.cluster.local' \
  --set 'forwards[0].targetPort=80'
```

### Docker / Podman / Compose

```bash
docker build -t ssh-reverse-tunnel .
docker run -d --name tunnel --restart unless-stopped \
  -v "$PWD/tunnel_key:/etc/ssh-secret/tunnel_key:ro" \
  -e REMOTE_HOST=jump.example.com \
  -e REMOTE_PORT=2222 \
  -e REMOTE_USER=jumpuser \
  -e TUNNEL_FORWARDS="-R 127.0.0.1:8080:host.docker.internal:80" \
  ssh-reverse-tunnel
```

The prebuilt image is published as
[`frankhennige/ssh-reverse-tunnel`](https://hub.docker.com/r/frankhennige/ssh-reverse-tunnel)
(`:<sha>` per commit, `vX.Y.Z`/`vX.Y`/`vX` per release, `latest`).

## How it works

```mermaid
sequenceDiagram
    participant K as kubelet
    participant P as tunnel pod
    participant J as jump host sshd
    K->>P: start container
    P->>P: copy key to ~/.ssh, chmod 600
    P->>J: SSH connect (key auth)
    P->>J: request remote forwards (-R)
    alt port free and permitted
        J-->>P: listening on jump host ports
    else port in use or not permitted
        J-->>P: forwarding failed
        P->>P: exit (ExitOnForwardFailure)
    end
    loop keep-alive
        P->>J: ServerAliveInterval 10s
    end
    Note over P,J: 3 missed keep-alives → ssh exits → autossh reconnects
```

Details: [How it works](https://docs.hennige-it.de/ssh-reverse-tunnel/how-it-works/).

## Documentation

The full documentation — installation, configuration reference, hardening
guide and troubleshooting — is built from `docs/` with MkDocs (Material) and
publishes to
**[docs.hennige-it.de/ssh-reverse-tunnel](https://docs.hennige-it.de/ssh-reverse-tunnel/)**.
The same `mkdocs.yml` also builds with [Zensical](https://zensical.org). To
render it locally:

```bash
pip install mkdocs-material
mkdocs serve
```

## Security notes

- Use a **dedicated key pair** and restrict it in `authorized_keys`
  (`restrict,port-forwarding,permitlisten=…`) so the tunnel user can do
  nothing but forward the declared ports.
- Prefer **loopback binds** (`127.0.0.1:<port>`) on the jump host combined
  with a reverse proxy, instead of publishing `0.0.0.0` ports directly.
- The image currently runs as root and connects with
  `StrictHostKeyChecking=no` (there is no `known_hosts` inside the container)
  — see the [security guide](https://docs.hennige-it.de/ssh-reverse-tunnel/security/)
  for the implications and the recommended jump-host hardening.

## Contributing

Development happens on the project's own forge at
[git.hennige-it.de](https://git.hennige-it.de/Hennige-IT/ssh-reverse-tunnel).
Any copy of this repository on GitHub is a **read-only mirror** — please open
issues and pull requests on the forge. CI runs gitleaks, trivy and the image
build on every pull request; see
[Development](https://docs.hennige-it.de/ssh-reverse-tunnel/development/) for
the local workflow.

See [CONTRIBUTING.md](CONTRIBUTING.md) for commit conventions and the PR
process, and [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) for our community
standards.

## License

[MIT](LICENSE) © 2026 Hennige-IT
