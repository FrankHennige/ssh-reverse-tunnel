# SSH-Reverse-Tunnel

kubectl -n ssh-reverse-tunnel patch deployment ssh-reverse-tunnel --patch '
spec:
  template:
    spec:
      containers:
      - name: tunnel
        command: ["/bin/sh"]
        args: ["-c", "sleep infinity"]
'

kubectl -n ssh-reverse-tunnel exec -it deployment/ssh-reverse-tunnel -- /bin/sh