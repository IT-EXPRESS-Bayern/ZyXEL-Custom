#!/bin/sh
[ "$1" = bound ] || [ "$1" = renew ] || exit 0
# Verlaengerung mit gleicher Adresse: Verbindungen nicht stoeren
ip -4 -o addr show $interface | grep -q " $ip/" || { ip -4 addr flush dev $interface; ip addr add $ip/${mask:-24} dev $interface; }
[ -n "$router" ] && ip route replace default via ${router%% *}
: > /etc/resolv.conf; for s in $dns; do echo "nameserver $s" >> /etc/resolv.conf; done
echo "eth0: $ip" > /dev/console
