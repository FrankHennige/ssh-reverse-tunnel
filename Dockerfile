FROM alpine:3.24
RUN apk add --no-cache autossh bash openssh-client
RUN mkdir -p /root/.ssh
COPY ./src/start_tunnel.sh /start_tunnel.sh
RUN chmod +x /start_tunnel.sh
ENTRYPOINT ["/start_tunnel.sh"]