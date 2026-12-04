# How it works

This page follows one tunnel from container start to steady state and explains
why the script does what it does. The whole implementation is
`src/start_tunnel.sh` — roughly fifty lines of Bash around a single `autossh`
call.

## Start-up sequence

```mermaid
sequenceDiagram
    participant K as kubelet / Docker
    participant S as start_tunnel.sh
    participant J as jump host sshd
    K->>S: container start (ENTRYPOINT)
    S->>S: mkdir ~/.ssh, chmod 700
    alt /etc/ssh-secret/tunnel_key exists
        S->>S: copy key, ensure trailing newline, chmod 600
    else key missing
        S-->>K: exit 1 ("SSH-Key nicht unter /etc/ssh-secret/tunnel_key gefunden")
    end
    opt SSH_PASSPHRASE set
        S->>S: write /tmp/askpass.sh, start ssh-agent, ssh-add via SSH_ASKPASS
    end
    S->>J: autossh → ssh -N -R … (key auth, port REMOTE_PORT)
    J-->>S: session established
    S->>J: request remote forwards
    alt every port free and permitted
        J-->>S: listening on jump host
    else port in use or not permitted
        J-->>S: "remote port forwarding failed"
        S-->>K: ssh exits (ExitOnForwardFailure=yes) → autossh retries
    end
    loop every 10 s
        S->>J: server-alive probe
    end
```

### 1. Key handling

Kubernetes mounts Secrets read-only, and `ssh` refuses a key with permissive
permissions. The script therefore copies the key from the read-only mount
(`/etc/ssh-secret/tunnel_key`) into a writable `~/.ssh/tunnel_key` and sets
mode `600`. It also appends a trailing newline if missing — keys created via
`kubectl create secret --from-literal` often lack one, which makes `ssh`
report an *invalid format*.

If the key is absent the container exits with code 1 and a clear message,
so the failure shows up as `CrashLoopBackOff` instead of a hanging pod.

### 2. `NODE_IP` substitution

If `NODE_IP` is set, every occurrence of the literal `NODE_IP` inside
`TUNNEL_FORWARDS` is replaced by its value. The chart injects the node's IP
from the Downward API (`status.hostIP`). Example:

```text
TUNNEL_FORWARDS="-R 127.0.0.1:10250:NODE_IP:10250"
NODE_IP=192.0.2.10        # illustrative
→ -R 127.0.0.1:10250:192.0.2.10:10250
```

This is how you reach a service that only listens on the node's host network
(`hostNetwork: true`) rather than on the pod network.

### 3. Passphrase-protected keys (optional)

With `SSH_PASSPHRASE` set, the script writes the passphrase into a tiny
ask-pass helper, starts `ssh-agent` and loads the key with
`setsid ssh-add </dev/null`. Detaching from the terminal (`setsid`, no stdin)
is what makes `ssh-add` use `SSH_ASKPASS` instead of prompting. See the
[security guide](security.md#passphrase-handling) for the trade-off.

### 4. The `autossh` call

```text
autossh -M 0 -N \
  -o StrictHostKeyChecking=no \
  -o ServerAliveInterval=10 \
  -o ServerAliveCountMax=3 \
  -o ExitOnForwardFailure=yes \
  -p "$REMOTE_PORT" -i ~/.ssh/tunnel_key \
  $TUNNEL_FORWARDS "$REMOTE_USER@$REMOTE_HOST"
```

| Option | Meaning |
|--------|---------|
| `-M 0` | Disables autossh's own monitoring port. Liveness is detected purely through OpenSSH's keep-alives — the recommended mode, because it needs no extra listening port on either side. |
| `-N` | No command/session, only port forwarding. |
| `ServerAliveInterval=10` | Send a keep-alive probe every 10 seconds. |
| `ServerAliveCountMax=3` | Give up after 3 unanswered probes (≈30 s) — `ssh` exits, `autossh` restarts it. |
| `ExitOnForwardFailure=yes` | Exit if any `-R` forward cannot be established. Without it, `ssh` would happily keep a session alive with *no* tunnel — the worst kind of failure. |
| `StrictHostKeyChecking=no` | Accept unknown host keys automatically (no `known_hosts` inside the image). See [host key pinning](security.md#host-key-pinning). |

`TUNNEL_FORWARDS` is intentionally **unquoted** so that word splitting turns a
space-separated list into several `-R` arguments:

```text
-R 127.0.0.1:8080:traefik.traefik.svc.cluster.local:80 -R 22:server.example.internal:22
```

## Forward semantics (`-R`)

Each `-R` has the form `[bind:]port:target:hostport` as seen **from the tunnel
pod**:

| Part | Interpreted by | Example |
|------|----------------|---------|
| `bind` (optional) | Address the **jump host** listens on | `127.0.0.1` (loopback only) or `0.0.0.0` (all interfaces) |
| `port` | Port on the **jump host** | `8080` |
| `target` | Resolved **from the pod** | cluster DNS name, node IP, LAN host |
| `hostport` | Port on the target | `80` |

```mermaid
flowchart LR
    ext["Internet"] -->|public port| pub["0.0.0.0:22 on jump host"]
    rp["Reverse proxy on jump host"] -->|loopback| loc["127.0.0.1:8080 on jump host"]
    pub -->|reverse tunnel| podd["tunnel pod"]
    loc -->|reverse tunnel| podd
    podd -->|"targetHost:targetPort (cluster DNS)"| t1["server:22"]
    podd --> t2["Traefik:80"]
```

Whether the jump host honours `0.0.0.0` at all is decided by its `sshd`
configuration (`GatewayPorts`) and by `permitlisten` in `authorized_keys` —
both are covered in [Installation](installation.md#prepare-the-jump-host).

## Steady state and failure behaviour

- **Idle but alive:** probes every 10 s keep NAT/firewall state open.
- **Dead session:** after ~30 s without a probe answer, `ssh` exits with a
  non-zero code; `autossh` restarts it (with its own back-off).
- **Port collision on the jump host:** `ExitOnForwardFailure` turns it into an
  exit → restart loop. That is deliberate: you will notice. Fix the cause
  (stale listener, `permitlisten`, `GatewayPorts`) instead of silencing it.
- **Key rotated or removed:** authentication fails, `ssh` exits, loop — check
  [Troubleshooting](troubleshooting.md#symptom-table).
