# Troubleshooting

## First stop: the logs

```bash
kubectl -n ssh-reverse-tunnel logs deploy/ssh-reverse-tunnel --previous   # last crashed container
kubectl -n ssh-reverse-tunnel logs -f deploy/ssh-reverse-tunnel
```

```mermaid
flowchart TD
    s["Pod not Ready / CrashLoopBackOff"] --> l{"What does the log say?"}
    l -->|"SSH-Key nicht unter /etc/ssh-secret/tunnel_key"| k["Key missing → Secret key name / mount"]
    l -->|"Permission denied (publickey)"| a["authorized_keys / user / key"]
    l -->|"remote port forwarding failed for listen port"| f["Port in use, GatewayPorts, permitlisten"]
    l -->|"Could not resolve hostname"| d["DNS / target name"]
    l -->|"Load key … invalid format"| i["Key format / newline / CRLF"]
    l -->|"nothing after 'Starte autossh'"| n["Jump host unreachable / firewall"]
```

## Symptom table

| Log / symptom | Typical cause | Fix |
|---------------|---------------|-----|
| `FEHLER: SSH-Key nicht unter /etc/ssh-secret/tunnel_key gefunden!` → exit 1 | Secret has a different key name, or `existingSecret` points to nothing | Key must be stored under `tunnel_key`: `kubectl -n ssh-reverse-tunnel create secret generic … --from-file=tunnel_key=./tunnel_key`. Check `kubectl get secret <name> -o jsonpath='{.data}'` shows `tunnel_key`. |
| `Permission denied (publickey)` | Public key not in the tunnel user's `authorized_keys`; wrong `remoteUser`; wrong key in the Secret | `sudo ssh-keygen -lf /home/tunnel/.ssh/authorized_keys` and compare with your local `ssh-keygen -yf tunnel_key`. Check ``REMOTE_USER` in the Deployment env. |
| `Warning: remote port forwarding failed for listen port 8080` then restart loop | Port already in use on the jump host (often a stale listener from a dead session), or the forward is not permitted | On the jump host: `sudo ss -ltnp \| grep 8080`. Kill the orphaned `sshd` process or wait for `ClientAliveInterval` to reap it. Then verify `GatewayPorts clientspecified` and that every `remote:` value has a matching `permitlisten=` entry (`0.0.0.0:22` ≠ `22`). |
| `Could not resolve hostname "x.y.svc.cluster.local": Name or service not known` or long timeouts before connect | Cluster DNS search list (`ndots:5`) makes the pod try the wrong suffixes first; or the target is outside the cluster and only resolvable via upstream | See [DNS](#could-not-resolve-hostname) below. |
| `ssh: connect to host x port y: Connection refused/timed out` | Target reachable by name but not on that port, or pod egress blocked | `kubectl exec` into a debug pod and `nc -vz target port`. Check NetworkPolicies. |
| `Load key "/root/.ssh/tunnel_key": invalid format` | Key is not OpenSSH PEM/PKCS#8, has CRLF line endings, or is a PuTTY `.ppk` | Re-export: `ssh-keygen -p -f tunnel_key` (converts in place) or `dos2unix`. Never store `.ppk` files. |
| `incorrect passphrase` / `ssh-add` fails | Passphrase-protected key but `SSH_PASSPHRASE` empty or wrong | Set `ssh.passphrase` (chart-managed Secret) or add `passphrase` to the existing Secret. |
| `Host key verification failed.` | You mounted a `known_hosts` and the jump host's key changed | Verify out-of-band, then update the ConfigMap (see [Security → Host key pinning](security.md#host-key-pinning)). |
| `ssh_dispatch_run_fatal: Connection to … port 2220: message authentication code incorrect` | Packet corruption on the path — usually an MTU/VPN mismatch between pod and jump host | Check the underlay MTU (`ip link`, overlay MTU), test with `ssh -o IPQoS=none` from a debug pod; contact the network layer if it persists only on one node. |
| Repeated connect/disconnect every few seconds | A publicly bound forward is being flooded (scanners) and the session collapses under load; or the jump host kills the session | Move the port to a loopback bind behind a proxy; set `ClientAliveInterval` on the jump host; check `journalctl -u ssh` on the jump host. |
| `Error: … @ … permission denied (publickey)` **only after** the first successful start | Secret was replaced but the pod still runs with the old key file | `kubectl rollout restart` — the script copies the key only at start. |
| No logs at all, pod `CreateContainerConfigError` | Secret referenced in the Deployment does not exist | `kubectl describe pod` shows the missing Secret name. |

## Could not resolve hostname

`ssh` resolves forward targets **inside the pod**. With the default cluster
DNS settings every lookup walks five search domains before trying the name as
written; external names can take seconds or fail under load. Since chart
version **0.1.3** the Deployment ships a DNS policy with `ndots:1` and short
timeouts. If you run the image outside the chart, add the equivalent to your
pod spec:

```yaml
spec:
  template:
    spec:
      dnsPolicy: ClusterFirst
      dnsConfig:
        options:
          - name: ndots
            value: "1"
          - name: timeout
            value: "3"
          - name: attempts
            value: "3"
```

Test resolution from inside:

```bash
kubectl -n ssh-reverse-tunnel exec deploy/ssh-reverse-tunnel -- \
  nslookup traefik.traefik.svc.cluster.local
```

## Debug pod: run ssh by hand

Replace the entrypoint with a shell and reproduce the connection with verbose
output:

```bash
kubectl -n ssh-reverse-tunnel patch deployment ssh-reverse-tunnel --patch '
spec:
  template:
    spec:
      containers:
      - name: tunnel
        command: ["/bin/sh"]
        args: ["-c", "sleep infinity"]
'

kubectl -n ssh-reverse-tunnel exec -it deploy/ssh-reverse-tunnel -- /bin/sh
# inside the pod:
ls -l /etc/ssh-secret/ /root/.ssh/
echo "$TUNNEL_FORWARDS"
ssh -vvv -N -p "$REMOTE_PORT" -i /root/.ssh/tunnel_key \
    -o ExitOnForwardFailure=yes \
    -R 127.0.0.1:9999:127.0.0.1:8080 "$REMOTE_USER@$REMOTE_HOST"
```

The last command prints every step — key loading, authentication, each
forward request and the server's answer. Revert the patch with
`kubectl rollout undo deploy/ssh-reverse-tunnel`.

!!! warning
    While patched, the pod no longer provides the tunnel. Do this in a
    maintenance window or on a second, test-only release.

## Checking the jump host

```bash
# effective sshd settings for the tunnel user
sudo sshd -T -C user=tunnel | grep -Ei 'allowtcpforwarding|gatewayports|permitlisten|clientalive'

# current listeners and owning processes
sudo ss -ltnp | grep sshd

# recent auth and forwarding events
sudo journalctl -u ssh --since "10 min ago" | grep -Ev 'pam_unix\(sshd:session\)'

# configuration syntax
sudo sshd -t
```

## FAQ

**The pod is Running and logs look fine, but nothing is reachable.**
Check whether the jump host actually listens on the interface you expect:
`ss -ltnp`. A `127.0.0.1` listener is not reachable from outside — by design.
Use `0.0.0.0:<port>` in `remote:` (and `GatewayPorts clientspecified`) for a
public bind.

**Does the tunnel reconnect after a jump-host reboot?**
Yes. `ssh` loses the keep-alive, exits, `autossh` restarts it with back-off.
After the reboot the listens come back automatically because they are
requested on every connect.

**Can I run several replicas?**
No. `replicas: 1` with `strategy: Recreate` is deliberate — two pods would
fight over the same remote ports, and the second would fail on
`ExitOnForwardFailure`.

**Why does the key live in `~/.ssh` instead of the mount?**
`ssh` refuses keys that are readable by others; Secret volumes are read-only,
so `chmod 600` on the mount is impossible. The script copies the key once at
start.
