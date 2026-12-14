#!/bin/bash
set -uo pipefail

log() { printf '[entry] %s\n' "$*" >&2; }

TOR_UID="$(id -u debian-tor)"
BROWSER_UID="$(id -u browser)"
INITIAL_MODE="${INITIAL_MODE:-tor}"
case "$INITIAL_MODE" in tor|direct) ;; *) INITIAL_MODE=tor ;; esac

mkdir -p /run/torbox
[ -f /run/torbox/resolv.orig ] || cp /etc/resolv.conf /run/torbox/resolv.orig
printf '%s\n' "$INITIAL_MODE" > /run/torbox/mode

# ---------------------------------------------------------------- kill-switch
log "applying egress policy (mode=${INITIAL_MODE}, tor uid=${TOR_UID}, browser uid=${BROWSER_UID})"
/usr/local/bin/apply-mode.sh "$INITIAL_MODE" || { log "failed to apply egress policy"; exit 1; }

# ---------------------------------------------------------------------- tor
log "starting tor"
setpriv --reuid=debian-tor --regid=debian-tor --init-groups -- \
    tor -f /etc/tor/torrc.torbox > /tmp/tor.log 2>&1 &

for i in $(seq 1 180); do
    if grep -q 'Bootstrapped 100%' /tmp/tor.log 2>/dev/null; then
        log "tor bootstrapped after ${i}s"
        break
    fi
    sleep 1
done

if ! grep -q 'Bootstrapped 100%' /tmp/tor.log 2>/dev/null; then
    log "tor failed to bootstrap"
    tail -n 40 /tmp/tor.log >&2
    exit 1
fi

# ------------------------------------------------------------ switchable proxy
log "starting privoxy legs (tor :8119, direct :8120)"
privoxy --no-daemon /etc/privoxy/tor.conf > /tmp/privoxy-tor.log 2>&1 &
privoxy --no-daemon /etc/privoxy/direct.conf > /tmp/privoxy-direct.log 2>&1 &

log "starting switchable relay on 8118 (control page on 8081)"
python3 -u /usr/local/bin/proxy_relay.py > /tmp/relay.log 2>&1 &

for p in 8119 8120 8118; do
    UP=0
    for i in $(seq 1 40); do
        if (exec 3<>/dev/tcp/127.0.0.1/"$p") 2>/dev/null; then UP=1; break; fi
        sleep 0.25
    done
    if [ "$UP" != "1" ]; then
        log "port ${p} did not come up"
        tail -n 20 /tmp/privoxy-tor.log /tmp/privoxy-direct.log /tmp/relay.log >&2
        exit 1
    fi
done
log "proxy chain ready, browser egress mode=${INITIAL_MODE}"

# ---------------------------------------------------------------- display
export DISPLAY=:1
log "starting Xvfb"
Xvfb :1 -screen 0 1600x900x24 -ac -nolisten tcp > /tmp/xvfb.log 2>&1 &

for i in $(seq 1 60); do
    [ -S /tmp/.X11-unix/X1 ] && break
    sleep 0.25
done
[ -S /tmp/.X11-unix/X1 ] || { log "Xvfb did not come up"; cat /tmp/xvfb.log >&2; exit 1; }

setpriv --reuid=browser --regid=browser --init-groups -- \
    env HOME=/home/browser DISPLAY=:1 fluxbox > /tmp/fluxbox.log 2>&1 &
sleep 1

log "starting chromium"
setpriv --reuid=browser --regid=browser --init-groups -- \
    env HOME=/home/browser DISPLAY=:1 \
    chromium \
        --no-sandbox \
        --disable-dev-shm-usage \
        --proxy-server=http://127.0.0.1:8118 \
        --disable-quic \
        --force-webrtc-ip-handling-policy=disable_non_proxied_udp \
        --disable-features=DnsOverHttps,WebRtcHideLocalIpsWithMdns \
        --no-first-run --no-default-browser-check --noerrdialogs \
        --disable-background-networking \
        --window-size=1600,900 --start-maximized \
        --user-data-dir=/home/browser/.config/chromium \
        http://127.0.0.1:8081/ about:blank > /tmp/chromium.log 2>&1 &

log "starting x11vnc"
setpriv --reuid=browser --regid=browser --init-groups -- \
    env HOME=/home/browser DISPLAY=:1 \
    x11vnc -display :1 -forever -shared -nopw -rfbport 5900 -localhost -noxdamage -noshm -quiet \
    > /tmp/x11vnc.log 2>&1 &

VNC_UP=0
for i in $(seq 1 40); do
    if (exec 3<>/dev/tcp/127.0.0.1/5900) 2>/dev/null; then VNC_UP=1; break; fi
    sleep 0.25
done
if [ "$VNC_UP" != "1" ]; then
    log "x11vnc is not listening on 5900"
    cat /tmp/x11vnc.log >&2
    exit 1
fi

# ------------------------------------------------------------------ noVNC
AUTH="${NOVNC_AUTH:-}"

if [ -n "${AUTH}" ]; then
    log "starting websockify on 6081"
    websockify --web=/usr/share/novnc 127.0.0.1:6081 127.0.0.1:5900 \
        > /tmp/ws.log 2>&1 &
    sleep 2
    if ! (exec 3<>/dev/tcp/127.0.0.1/6081) 2>/dev/null; then
        log "websockify did not start"
        cat /tmp/ws.log >&2
        exit 1
    fi

    printf '%s:%s\n' "${AUTH%%:*}" "$(openssl passwd -apr1 "${AUTH#*:}")" > /etc/nginx/htpasswd
    chmod 644 /etc/nginx/htpasswd

    log "starting nginx with basic auth on 6080"
    exec nginx -g 'daemon off;'
fi

log "starting noVNC without auth on 6080"
exec websockify --web=/usr/share/novnc 6080 127.0.0.1:5900
