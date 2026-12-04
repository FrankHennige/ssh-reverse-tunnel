# Configuration

The image is configured entirely through environment variables; the Helm chart
generates those variables from `values.yaml`. Both views are listed below so
you can translate freely between them.

## Environment variables (image)

| Variable | Required | Description |
|----------|----------|-------------|
| `REMOTE_HOST` | yes | Jump host to connect to (name or IP). |
| `REMOTE_PORT` | yes | SSH port on the jump host. |
| `REMOTE_USER` | yes | SSH user, normally the dedicated `tunnel` account. |
| `TUNNEL_FORWARDS` | yes | Space-separated list of `-R` arguments, e.g. `-R 127.0.0.1:8080:traefik:80 -R 0.0.0.0:22:server:22`. May contain the `NODE_IP` placeholder. |
| `NODE_IP` | no | Value substituted for `NODE_IP` in `TUNNEL_FORWARDS`. The chart sets it from `status.hostIP`. |
| `SSH_PASSPHRASE` | no | Passphrase for the private key; loaded via `ssh-add`/`SSH_ASKPASS`. |

The private key itself is **not** a variable: it must be present at
`/etc/ssh-secret/tunnel_key` (mount it read-only). A `passphrase` file next to
it is *not* read — use the variable.

## Helm values

```yaml
image:
  repository: frankhennige/ssh-reverse-tunnel
  tag: ""                      # defaults to .Chart.AppVersion (commit SHA)
  pullPolicy: IfNotPresent

config:
  remoteHost: ""               # → REMOTE_HOST
  remotePort: ""               # → REMOTE_PORT
  remoteUser: ""               # → REMOTE_USER

ssh:
  existingSecret: ""           # Secret with keys tunnel_key (+ optional passphrase)
  privateKey: ""               # fallback: chart creates <release>-secret from this
  passphrase: ""               # fallback passphrase for the chart-managed Secret

forwards: []                   # list of {remote, targetHost, targetPort}

podSecurityContext: {}          # pod-level (default: seccompProfile RuntimeDefault)
securityContext: {}             # container-level (default: no privilege escalation, drop ALL)
```

| Key | Default | Notes |
|-----|---------|-------|
| `image.repository` | `frankhennige/ssh-reverse-tunnel` | Any registry mirror works. |
| `image.tag` | `""` | `""` → `appVersion` of the chart. Pin a release tag (`vX.Y.Z`) or a commit SHA for production. |
| `image.pullPolicy` | `IfNotPresent` | |
| `config.remoteHost` / `remotePort` / `remoteUser` | `""` | All three are mandatory; the pod crash-loops without them. |
| `ssh.existingSecret` | `""` in the chart, `ssh-reverse-tunnel-secret` in the shipped `values.yaml` | Takes precedence over `privateKey`/`passphrase`. |
| `ssh.privateKey` | `""` | Used only when `existingSecret` is empty. The chart trims whitespace and appends a newline. **Prefer an existing Secret** for anything but tests — values files end up in Git. |
| `ssh.passphrase` | `""` | Optional in both modes; the Deployment reads it with `optional: true`. |
| `forwards[]` | example list | Each entry renders as `-R <remote>:<targetHost>:<targetPort>`. |

### Secret naming

- With `existingSecret` empty the chart creates `<release-name>-secret`.
  A release named `ssh-reverse-tunnel` therefore yields the Secret
  `ssh-reverse-tunnel-secret`.
- The shipped `values.yaml` already points `existingSecret` at that name. If
  you install under a different release name, either keep that Secret name or
  set `existingSecret` explicitly.

## Forward list syntax

Each list entry becomes one `-R` argument: `-R {remote}:{targetHost}:{targetPort}`.
The `remote` field accepts everything OpenSSH accepts before the first colon:

| `remote` value | Rendered `-R` | Effect on the jump host |
|----------------|---------------|-------------------------|
| `8080` | `-R 8080:host:80` | Listen on `8080`; bind address decided by `sshd` (`GatewayPorts`) |
| `"127.0.0.1:8080"` | `-R 127.0.0.1:8080:host:80` | Listen on loopback only — put a reverse proxy in front |
| `"0.0.0.0:22"` | `-R 0.0.0.0:22:host:22` | Listen on all interfaces (needs `GatewayPorts clientspecified`/`yes`) |
| `"[::]:443"` | `-R [::]:443:host:443` | IPv6 wildcard (IPv6 forwarding must be enabled on the jump host) |

`targetHost`/`targetPort` are resolved **from the tunnel pod**, so cluster DNS
names (`traefik.traefik.svc.cluster.local`), node IPs, or LAN hosts are all
valid as long as the pod can reach them.

Example — public SSH into one server, private HTTP into the cluster, host-network
service via `NODE_IP`:

```yaml
forwards:
  - remote: "0.0.0.0:22"
    targetHost: server.example.internal
    targetPort: 22
  - remote: "127.0.0.1:8080"
    targetHost: traefik.traefik.svc.cluster.local
    targetPort: 80
  - remote: "127.0.0.1:10250"
    targetHost: NODE_IP
    targetPort: 10250
```

!!! tip "Quote bind addresses"
    `127.0.0.1:8080` is not a YAML scalar that survives unquoted in every
    tool chain — always quote values containing colons.

## What triggers a restart

| Change | Pod restarts? |
|--------|---------------|
| `forwards[]`, `config.*`, image | yes — the pod template changes |
| `ssh.privateKey` / `ssh.passphrase` with chart-managed Secret | yes — via the `checksum/config` annotation |
| Contents of an **existing** Secret (`kubectl apply` of the Secret itself) | **no** — run `kubectl -n <ns> rollout restart deploy/ssh-reverse-tunnel` |

## Security context, resources, probes, node selection

The chart sets a hardened baseline by default — `seccompProfile:
RuntimeDefault` on the pod and `allowPrivilegeEscalation: false` plus
`capabilities: drop: [ALL]` on the container — both overridable via
`podSecurityContext` / `securityContext`. `autossh` and `ssh` need no
capabilities. `runAsNonRoot` is not available because the image runs as root
(see [Security](security.md#pod-hardening)).

`resources`, `nodeSelector`, `tolerations` and probes are not (yet) exposed
as values. `autossh` idles at a few MiB of RAM and negligible CPU. If you
need any of these, patch the `Deployment` with a strategic merge in your
GitOps layer until the chart grows a knob for it.

## DNS resolution inside the pod

The pod uses the cluster's DNS (`ClusterFirst`) with a tuned resolver
configuration (`ndots:1`, `timeout:3`, `attempts:3`) so that external forward
targets are not sent through the whole search list first. If you still see
lookup failures in the logs, see
[Troubleshooting → DNS](troubleshooting.md#could-not-resolve-hostname).
