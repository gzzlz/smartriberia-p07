#!/bin/sh
# lib/disco-secciones.sh - informe del segundo disco en el formato que entiende lib/h05.py (solo LEE, no escribe nada)
# Uso: bash lib/disco-secciones.sh <serial>   (se ejecuta en la VM o, por chroot, desde un pod de cp1)
S="$1"
echo @@LSBLK; lsblk -b -J -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS,SERIAL 2>/dev/null
echo @@BYID; if [ -e "/dev/disk/by-id/virtio-$S" ]; then readlink -f "/dev/disk/by-id/virtio-$S"; else echo NO; fi
echo @@ROOT; findmnt -n -o SOURCE /
echo @@RBD; modinfo -F filename rbd 2>/dev/null || echo NO
echo @@KERNEL; uname -r
