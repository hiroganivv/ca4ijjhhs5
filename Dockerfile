FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
        tor iptables iproute2 curl ca-certificates openssl \
        privoxy python3 \
        xvfb x11vnc fluxbox chromium \
        novnc websockify nginx \
        fonts-noto-cjk fonts-dejavu-core \
    && rm -rf /var/lib/apt/lists/*

RUN id -u browser >/dev/null 2>&1 || useradd -m -u 1000 -s /bin/bash browser

RUN rm -f /etc/nginx/sites-enabled/default

COPY torrc /etc/tor/torrc.torbox
COPY nginx.conf /etc/nginx/conf.d/torbox.conf
COPY privoxy-tor.conf /etc/privoxy/tor.conf
COPY privoxy-direct.conf /etc/privoxy/direct.conf
COPY apply-mode.sh /usr/local/bin/apply-mode.sh
COPY proxy_relay.py /usr/local/bin/proxy_relay.py
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/apply-mode.sh /usr/local/bin/entrypoint.sh

EXPOSE 6080
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
