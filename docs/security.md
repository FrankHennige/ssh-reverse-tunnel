# Security

A reverse tunnel turns a public jump host into an **inbound path** into your
private network. That is its purpose — and its risk. This page lists what to
protect and how, in the order that matters most: the jump host, the listen
ports, the key, and the pod itself.

```mermaid
flowchart LR
    attacker["Internet scanners"] --> pub["0.0.0.0 ports on jump host"]
    attacker --> sshd["sshd on jump host"]
    pub --> tunnel["reverse tunnel"]
    proxy["Reverse proxy with TLS + auth"] --> loc["127.0.0.1 ports on jump host"]
    loc --> tunnel
    tunnel --> private["Private targets"]
    key["Private key (Secret)"] -. signs auth .-> sshd
```

## Threat model in one paragraph

The jump host is reachable from the internet, so it will be scanned
constantly. Whoever controls the jump host controls every forwarded port;
whoever holds the private key can open tunnels *into* your cluster; whatever
you publish on `0.0.0.0` inherits the jump host's exposure. Defend each of
those separately — hardening one does not help with the others.

## Jump host: least-privilege SSH

The full setup is in [Installation → Prepare the jump host](installation.md#prepare-the-jump-host).
The essentials:

- Dedicated user, `nologin` shell, `authorized_keys` with
  `restrict,port-forwarding,permitlisten=…` — the key can **only** create the
  declared remote forwards.
- `AllowTcpForwarding remote`, `GatewayPorts clientspecified`,
  `PasswordAuthentication no`, `PermitTTY no`.
- Reap dead sessions so stale listeners do not occupy your ports:

  ```text
  # sshd_config
  ClientAliveInterval 15
  ClientAliveCountMax 3
  ```

- Keep `sshd` patched, put it behind rate limiting (`fail2ban`, `crowdsec`,
  or the firewall of your hoster) and keep an eye on `journalctl -u ssh`.
- A non-standard SSH port only reduces log noise; it is not a security
  measure.

## Listen ports: loopback first, public on purpose

```mermaid
flowchart LR
    subgraph choice["Two ways to publish a forward"]
        direction TB
        a["A — direct: remote 0.0.0.0:22"] --> a1["Port visible on every interface — scanners, brute force, exploits"]
        b["B — proxied: remote 127.0.0.1:8080"] --> b1["Not visible externally — proxy adds TLS, auth, rate limits, logs"]
    end
```

| Pattern | Use when | Why |
|---------|----------|-----|
| `remote: "127.0.0.1:<port>"` + reverse proxy on the jump host (HAProxy/NGINX/Caddy) | HTTP(S), gRPC, OTLP, anything with a request/response shape | TLS termination, authentication, rate limits and access logs in one place; the tunnel port itself stays private. |
| `remote: "0.0.0.0:<port>"` | Plain TCP such as SSH into a server, when no proxy fits | Accepts the full exposure; combine with firewall allow-lists on the jump host. |

!!! warning "Avoid publishing chatty or fragile protocols"
    Exposing desktop protocols (RDP/VNC), databases or admin UIs on `0.0.0.0`
    through the tunnel invites scanner and brute-force floods. Beyond the
    direct risk, the flood travels **through your SSH session** and can make it
    collapse and reconnect repeatedly. Use loopback binds, proxies and
    allow-lists instead — or do not forward those ports at all.

## Key handling

- **One key per tunnel**, `ed25519`, dedicated comment — never a personal key.
- Store the key in a **Secret** (`existingSecret`), never in `values.yaml`,
  never in Git — not even encrypted-in-Git: an encrypted blob still tells an
  attacker which key and which age recipient to target.
- **Rotation** without downtime: add the new public key to `authorized_keys`
  (two lines), replace the Secret content, `kubectl rollout restart`, then
  remove the old line.
- Remove the `authorized_keys` line when a tunnel is decommissioned.

## Host key pinning

The image connects with `StrictHostKeyChecking=no` and ships no
`known_hosts`. Consequences:

- On every container start the jump host's key is trusted on first use — a
  man-in-the-middle at that moment is not detected.
- A **changed** key (after you pinned one) *is* refused, as with any ssh client.

To pin the jump host's key without touching the image:

```bash
# 1. Collect the host key(s) once, from a trusted network
ssh-keyscan -p 2222 jump.example.com > known_hosts

# 2. Ship it into the namespace
kubectl -n ssh-reverse-tunnel create configmap tunnel-known-hosts --from-file=known_hosts
```

Then mount it at `/root/.ssh/known_hosts` in the tunnel container. The chart
does not expose extra volumes yet, so add them in your GitOps layer (example
as a strategic-merge patch):

```yaml
spec:
  template:
    spec:
      containers:
        - name: tunnel
          volumeMounts:
            - name: known-hosts
              mountPath: /root/.ssh/known_hosts
              subPath: known_hosts
              readOnly: true
      volumes:
        - name: known-hosts
          configMap:
            name: tunnel-known-hosts
```

The start-up script creates `~/.ssh` with `mkdir -p` and only writes
`tunnel_key`, so the mounted `known_hosts` survives. With a pinned key, a
reinstalled jump host needs the ConfigMap updated first — that is the point.

## Passphrase handling

With `SSH_PASSPHRASE` set, the script writes the passphrase to
`/tmp/askpass.sh` (mode `755`, readable inside the container) and feeds it to
`ssh-add` via `SSH_ASKPASS`. Since the Secret already contains the key, the
passphrase adds little: it protects the key only at rest in the image layer,
not in the cluster. Treat it as an optional extra, not as a control.

## Pod hardening

The image runs as **root** because the script writes to `/root/.ssh`. The
chart therefore ships the hardening that does not depend on the user:

```yaml
podSecurityContext:
  seccompProfile:
    type: RuntimeDefault
securityContext:
  allowPrivilegeEscalation: false
  capabilities:
    drop: ["ALL"]
```

`autossh`/`ssh` need no capabilities, no privilege escalation and no writable
root filesystem outside `/root/.ssh` and `/tmp` — if you set
`readOnlyRootFilesystem: true` (via `securityContext`), mount `emptyDir`
volumes at those two paths.

Egress should be restricted to what the tunnel needs:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: ssh-reverse-tunnel
  policyTypes: [Egress]
  egress:
    - to: [{ ipBlock: { cidr: 203.0.113.10/32 } }]      # jump host only
      ports: [{ protocol: TCP, port: 2222 }]
    - to: [{ ipBlock: { cidr: 0.0.0.0/0, except: [10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16] } }]
      ports: [{ protocol: UDP, port: 53 }, { protocol: TCP, port: 53 }]   # DNS
    - to:                                       # forward targets in the cluster
        - podSelector: {}
        - namespaceSelector: {}
      ports: [{ protocol: TCP, port: 80 }, { protocol: TCP, port: 443 }]
```

## Detecting a broken tunnel

The chart ships no liveness probe — a tunnel that is "connected" but
forwarding nothing would pass a TCP probe anyway. Reliable checks:

- **From outside:** probe the forwarded port on the jump host (blackbox
  exporter, uptime monitor) — it answers only while the tunnel is up.
- **From inside:** alert on pod restarts (`kube_pod_container_status_restarts_total`)
  — `ExitOnForwardFailure` turns forwarding problems into restart loops, which
  is loud on purpose.

## Reporting a vulnerability

Please do not open a public issue for security problems. Use the contact
options on the maintainer's profile on the forge; you can expect a reply
within a few days.
