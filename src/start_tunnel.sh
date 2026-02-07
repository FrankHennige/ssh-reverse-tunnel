#!/bin/bash
set -e

# --- SSH BERECHTIGUNGEN ---
# Da Secrets in K8s oft read-only gemountet werden, kopieren wir den Key
# in ein beschreibbares Verzeichnis, um chmod ausführen zu können.
mkdir -p /root/.ssh
chmod 700 /root/.ssh

if [ -f /etc/ssh-secret/tunnel_key ]; then
    cp /etc/ssh-secret/tunnel_key /root/.ssh/tunnel_key
    sed -i '$a\' /root/.ssh/tunnel_key
    chmod 600 /root/.ssh/tunnel_key
    echo "SSH-Key erfolgreich nach /root/.ssh kopiert."
else
    echo "FEHLER: SSH-Key nicht unter /etc/ssh-secret/tunnel_key gefunden!"
    exit 1
fi

# --- HOST IP HANDLING ---
# Ersetze den Platzhalter NODE_IP durch die tatsächliche IP des Cluster-Nodes
if [ ! -z "$NODE_IP" ]; then
    echo "Node-IP erkannt: $NODE_IP. Passe Tunnel-Konfiguration an..."
    TUNNEL_FORWARDS=$(echo $TUNNEL_FORWARDS | sed "s/NODE_IP/$NODE_IP/g")
fi

# --- VERSCHLÜSSELTER KEY (PASSPHRASE) ---
if [ ! -z "$SSH_PASSPHRASE" ]; then
    echo "Verschlüsselter Key erkannt. Starte SSH-Agent..."
    echo 'echo $SSH_PASSPHRASE' > /tmp/askpass.sh
    chmod +x /tmp/askpass.sh
    export DISPLAY=:0.0
    export SSH_ASKPASS=/tmp/askpass.sh

    eval $(ssh-agent -s)
    setsid ssh-add /root/.ssh/tunnel_key </dev/null
fi

# --- TUNNEL STARTEN ---
echo "Starte autossh Verbindung zu $REMOTE_USER@$REMOTE_HOST..."
exec autossh \
    -M 0 \
    -N \
    -o "StrictHostKeyChecking=no" \
    -o "ServerAliveInterval 10" \
    -o "ExitOnForwardFailure=yes" \
    -o "ServerAliveCountMax 3" \
    -p "$REMOTE_PORT" \
    -i /root/.ssh/tunnel_key \
    $TUNNEL_FORWARDS \
    "$REMOTE_USER@$REMOTE_HOST"