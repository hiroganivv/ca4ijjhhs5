#!/bin/bash
# Rebuild the egress policy for the requested mode. Called at boot and on toggle.
set -u

MODE="${1:-tor}"
TOR_UID="$(id -u debian-tor)"
BROWSER_UID="$(id -u browser)"

iptables -t nat -F OUTPUT || exit 1
iptables -F OUTPUT || exit 1

# tor always keeps its own outbound path
iptables -t nat -A OUTPUT -m owner --uid-owner "${TOR_UID}" -j RETURN

if [ "$MODE" = "tor" ]; then
    # the browser may only reach the relay on 8118, never the legs directly
    iptables -A OUTPUT -m owner --uid-owner "${BROWSER_UID}" -o lo -p tcp --dport 8119 -j REJECT
    iptables -A OUTPUT -m owner --uid-owner "${BROWSER_UID}" -o lo -p tcp --dport 8120 -j REJECT
fi

iptables -A OUTPUT -o lo -j ACCEPT
iptables -A OUTPUT -m owner --uid-owner "${TOR_UID}" -j ACCEPT
iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

if [ "$MODE" = "tor" ]; then
    iptables -t nat -A OUTPUT -p udp --dport 53 -j REDIRECT --to-ports 5353
    iptables -t nat -A OUTPUT -d 127.0.0.0/8 -j RETURN
    iptables -t nat -A OUTPUT -p tcp -j REDIRECT --to-ports 9040
    iptables -A OUTPUT -j REJECT --reject-with icmp-port-unreachable
    printf 'nameserver 127.0.0.1\n' > /etc/resolv.conf
else
    if [ -f /run/torbox/resolv.orig ]; then
        cp /run/torbox/resolv.orig /etc/resolv.conf
    else
        printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /etc/resolv.conf
    fi
    iptables -A OUTPUT -j ACCEPT
fi

exit 0
