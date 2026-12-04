# SSH Reverse Tunnel

!!! note "Canonical repository"
    This project lives at <https://git.hennige-it.de/Hennige-IT/ssh-reverse-tunnel>.
    Copies on other forges (e.g. GitHub) are read-only mirrors — issues and
    pull requests belong on the forge.

A minimal Docker image and Helm chart that keep a **persistent SSH reverse
tunnel** (`autossh`) from a Kubernetes cluster or Docker host to a publicly
reachable jump host. It lets you reach services that sit behind NAT, a
firewall or a private cluster — through the jump host, without a VPN, without
a service mesh and without opening inbound ports on your side.

## The problem it solves

Clusters and home labs are usually *outbound-only*: they can reach the
internet, but nothing can reach them. Still you occasionally need inbound
access — a monitoring poller, a reverse proxy on your edge, a contractor's
SSH session, an OTLP endpoint for a collector that lives elsewhere. A reverse
SSH tunnel solves this with the one protocol that is allowed outbound
everywhere: the cluster opens an SSH session to the jump host and asks the
jump host's `sshd` to *listen* on specific ports. Connections arriving there
travel back through the already-established session.

## Architecture

```mermaid
flowchart LR
    subgraph private["Private network / Kubernetes cluster"]
        pod["ssh-reverse-tunnel pod"]
        ingress["Ingress controller"]
        svc["Internal service"]
    end
    subgraph edge["Public edge"]
        jump["Jump host (sshd)"]
        proxy["Reverse proxy"]
    end
    user["Client / monitoring"]
    pod -- "outbound SSH, -R forwards" --> jump
    jump -. "reverse tunnel" .-> pod
    pod --> ingress
    pod --> svc
    user --> proxy
    proxy --> jump
```

| Component | What it is | Where it lives |
|-----------|------------|----------------|
| **Image** `ssh-reverse-tunnel` | Alpine + `autossh` + `openssh-client`, one Bash entrypoint | `Dockerfile`, `src/start_tunnel.sh` |
| **Helm chart** `ssh-reverse-tunnel` | `Deployment` + optional `Secret`, forwards as a values list | `ssh-reverse-tunnel/` |
| **Jump host** | Any host with `openssh-server` reachable from the cluster | yours |
| **Reverse proxy (optional)** | Terminates public traffic and hands it to loopback-bound tunnel ports | jump host or edge |

## Features

- **One image, one script** — no framework, no sidecars.
- **Self-healing** — `autossh` plus `ServerAliveInterval`/`ExitOnForwardFailure`:
  a broken tunnel is an error, not a silent gap.
- **Multiple forwards, bind address per forward** — `-R 127.0.0.1:8080:…` and
  `-R 0.0.0.0:22:…` side by side from one variable or values list.
- **`NODE_IP` substitution** — target host-network services via the node IP.
- **Passphrase-protected keys** via `ssh-add`/`SSH_ASKPASS`.
- **Existing-secret or chart-managed secret** — your choice in `values.yaml`.
- **CI gates** — gitleaks over the full history, trivy misconfiguration scan,
  image build & push.

## Where to go next

- [How it works](how-it-works.md) — the start-up sequence, keep-alive
  mechanics and failure behaviour.
- [Installation](installation.md) — prepare the jump host, create the key and
  secret, install the chart or run the container.
- [Configuration](configuration.md) — every environment variable and Helm
  value, including the forward syntax.
- [Security](security.md) — least-privilege jump-host setup, bind addresses,
  host-key pinning, known trade-offs.
- [Troubleshooting](troubleshooting.md) — debug pod, log patterns and fixes.
- [Development](development.md) — repository layout, local build, CI, release.
