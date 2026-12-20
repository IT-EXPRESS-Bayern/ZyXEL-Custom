#!/bin/sh
# Erzwungener SSH-Befehl fuer den Schluessel des Partners: nur rsync-Empfang in seinen Spiegelordner ($1)
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
c=$SSH_ORIGINAL_COMMAND
# kein Schraegstrich erlaubt, damit keine Option aus dem Ordner herausfuehrt
case "$c" in *[!A-Za-z0-9.,\ =-]*|*--sender*) exit 1;; "rsync --server -"*" . .") ;; *) exit 1;; esac
grep -q " /mnt/data .*rw," /proc/mounts && mkdir -p "/mnt/data/mirror/$1" && cd "/mnt/data/mirror/$1" || exit 1
exec $c
