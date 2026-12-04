# Installation

## Prerequisites

| Where | Needed |
|-------|--------|
| **Jump host** | `openssh-server`, reachable on a known SSH port from the cluster/host that runs the tunnel. Any Linux works. |
| **Cluster / host** | Either Kubernetes with Helm 3, or Docker/Podman (Compose optional). |
| **Locally** | `ssh-keygen` to create the tunnel key pair. |

All host names and addresses in this guide are placeholders from the
documentation ranges (`jump.example.com`, `203.0.113.10`, `*.svc.cluster.local`).

## Prepare the jump host

The tunnel user should be able to do exactly one thing: accept the declared
remote forwards. Everything else — shell, PTY, agent forwarding, X11, local
forwards — is taken away.

### 1. Create a dedicated user

```bash
sudo useradd --create-home --shell /usr/sbin/nologin tunnel
sudo install -d -m 700 -o tunnel -g tunnel /home/tunnel/.ssh
```

A `nologin` shell is fine: `ssh -N` never opens a session, so no shell is
ever started. If you must keep a valid shell, add `command="/bin/false"` to
the `authorized_keys` line below instead.

### 2. Restrict forwarding in `sshd_config`

```text
# /etc/ssh/sshd_config.d/60-tunnel.conf
Match User tunnel
    PasswordAuthentication no
    PubkeyAuthentication yes
    AllowTcpForwarding remote      # -R only, no -L / -D
    GatewayPorts clientspecified   # the client decides the bind address per forward
    X11Forwarding no
    AllowAgentForwarding no
    PermitTTY no
```

Optional global allow-list of listen ports (OpenSSH ≥ 7.8):

```text
    PermitListen 127.0.0.1:8080 0.0.0.0:22
```

Reload the daemon and check the effective settings:

```bash
sudo sshd -t && sudo systemctl reload ssh
sudo sshd -T -C user=tunnel | grep -Ei 'allowtcpforwarding|gatewayports|permittty|permitlisten'
```

!!! note "What `GatewayPorts` means for you"
    With the default `no`, every `-R` forward binds to the jump host's
    loopback only — even if you asked for `0.0.0.0`. The tunnel comes up but
    is not reachable from the outside. `clientspecified` makes the bind
    address explicit per forward, so `127.0.0.1:8080` stays private and
    `0.0.0.0:22` becomes public, exactly as written in your values.

### 3. Create the key pair and authorise it

Run **locally**, not on the jump host:

```bash
# Without passphrase (simplest; protect the key with your Secret store)
ssh-keygen -t ed25519 -N "" -C "ssh-reverse-tunnel" -f ./tunnel_key

# Or with a passphrase — then set ssh.passphrase / SSH_PASSPHRASE as well
ssh-keygen -t ed25519 -N 'change-me' -C "ssh-reverse-tunnel" -f ./tunnel_key
```

Add the public key to `/home/tunnel/.ssh/authorized_keys` with the least
privilege that still allows your forwards:

```text
restrict,port-forwarding,permitlisten="127.0.0.1:8080",permitlisten="0.0.0.0:22" ssh-ed25519 AAAAC3Nza… ssh-reverse-tunnel
```

| Option | Effect |
|--------|--------|
| `restrict` | Disable PTY, agent/X11 forwarding, port forwarding and more |
| `port-forwarding` | Re-enable TCP forwarding (required for `-R`) |
| `permitlisten="<host>:<port>"` | Only these remote listens are accepted; anything else fails with *remote port forwarding failed* |

List **every** `remote:` value you intend to configure. Omit `permitlisten`
if you manage the allow-list with `PermitListen` in `sshd_config` instead.

```bash
sudo install -m 600 -o tunnel -g tunnel /dev/null /home/tunnel/.ssh/authorized_keys
# paste the line above, then:
sudo ssh-keygen -lf /home/tunnel/.ssh/authorized_keys   # fingerprint check
```

## Install with Helm

### 1. Store the key in a Secret

```bash
kubectl create namespace ssh-reverse-tunnel
kubectl -n ssh-reverse-tunnel create secret generic ssh-reverse-tunnel-secret \
  --from-file=tunnel_key=./tunnel_key
# with a passphrase-protected key add: --from-literal=passphrase='change-me'
```

The chart mounts the Secret at `/etc/ssh-secret`; it expects the key under
`tunnel_key` and optionally the passphrase under `passphrase`.

### 2. Write a values file

```yaml
# values.yaml
config:
  remoteHost: jump.example.com
  remotePort: "2222"
  remoteUser: tunnel

ssh:
  existingSecret: ssh-reverse-tunnel-secret   # created above

forwards:
  # public: SSH of an internal server, reachable on the jump host's port 22
  - remote: "0.0.0.0:22"
    targetHost: server.example.internal
    targetPort: 22
  # private: cluster ingress behind a reverse proxy on the jump host
  - remote: "127.0.0.1:8080"
    targetHost: traefik.traefik.svc.cluster.local
    targetPort: 80
```

### 3. Install and verify

```bash
helm install ssh-reverse-tunnel ./ssh-reverse-tunnel \
  --namespace ssh-reverse-tunnel -f values.yaml

kubectl -n ssh-reverse-tunnel logs deploy/ssh-reverse-tunnel -f
```

Expected log lines:

```text
SSH-Key erfolgreich nach /root/.ssh kopiert.
Node-IP erkannt: 203.0.113.10. Passe Tunnel-Konfiguration an...
Starte autossh Verbindung zu tunnel@jump.example.com...
```

On the jump host, the listens show up as `sshd` processes owned by `tunnel`:

```bash
sudo ss -ltnp | grep sshd
# LISTEN 0 128 127.0.0.1:8080  users:(("sshd",pid=…,user="tunnel"))
# LISTEN 0 128 0.0.0.0:22      users:(("sshd",pid=…))
```

End-to-end check from any machine that may reach the jump host:

```bash
ssh -p 22 server-user@jump.example.com          # lands on server.example.internal
curl -H 'Host: app.example.com' http://127.0.0.1:8080/   # run on the jump host
```

## Run with Docker / Podman / Compose

```yaml
# compose.yaml
services:
  tunnel:
    image: frankhennige/ssh-reverse-tunnel:latest
    restart: unless-stopped
    volumes:
      - ./tunnel_key:/etc/ssh-secret/tunnel_key:ro
    environment:
      REMOTE_HOST: jump.example.com
      REMOTE_PORT: "2222"
      REMOTE_USER: tunnel
      TUNNEL_FORWARDS: "-R 127.0.0.1:8080:host.docker.internal:80 -R 0.0.0.0:22:192.0.2.50:22"
      # NODE_IP: 192.0.2.10          # optional, replaces the NODE_IP placeholder
      # SSH_PASSPHRASE: change-me    # only for passphrase-protected keys
```

Notes:

- Inside a bridge network the pod cannot use cluster DNS; point `targetHost`
  at addresses the container can reach (`host.docker.internal`, LAN IPs) or
  use `network_mode: host`.
- Pin `image:` to a commit-SHA or semver tag for anything but a lab.
- `restart: unless-stopped` is the Docker counterpart of the Deployment's
  restart policy.

## Upgrade

```bash
helm upgrade ssh-reverse-tunnel ./ssh-reverse-tunnel \
  --namespace ssh-reverse-tunnel -f values.yaml
```

Image and chart are versioned independently: `image.tag` defaults to the
chart's `appVersion` (the commit the chart was cut from). Pin it explicitly
in `values.yaml` if you want to control when the image moves.

## Uninstall

```bash
helm uninstall ssh-reverse-tunnel --namespace ssh-reverse-tunnel
kubectl delete namespace ssh-reverse-tunnel
```

Remove the `authorized_keys` line and the `Match User tunnel` block on the
jump host as well — a leftover key is an unused credential.
