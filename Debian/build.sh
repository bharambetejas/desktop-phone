#!/bin/bash
# Build the Debian disk and kernel into build/debian. Runs on x86 Linux with debootstrap (see .github/workflows/debian.yml).
# 32-bit, because the emulator that runs it on the phone is.
set -euo pipefail
cd "$(dirname "$0")/.."
[ ! -e build/debian ] || { echo "build/debian already exists; move it away first"; exit 1; }
mkdir -p build/debian; ROOT=build/debian-root
sudo debootstrap --arch=i386 --variant=minbase --keyring=/usr/share/keyrings/debian-archive-keyring.gpg bookworm $ROOT http://deb.debian.org/debian > build/debootstrap.log || { tail -20 build/debootstrap.log; exit 1; }
sudo cp -R Debian/files/. $ROOT/; sudo chown -R root:root $ROOT/etc $ROOT/usr/local; sudo cp Debian/setup.sh $ROOT/root/setup.sh; sudo cp /etc/resolv.conf $ROOT/etc/resolv.conf
sudo mount -t proc proc $ROOT/proc; sudo mount -t devtmpfs dev $ROOT/dev; sudo mount -t devpts devpts $ROOT/dev/pts
sudo chroot $ROOT bash /root/setup.sh > build/setup.log 2>&1 || { tail -40 build/setup.log; exit 1; }
sudo umount $ROOT/dev/pts $ROOT/dev $ROOT/proc
sudo cat $ROOT/boot/vmlinuz-* > build/debian/vmlinuz
sudo cat $ROOT/boot/initrd.img-* > build/debian/initrd.img
# Room to grow; unused space takes no storage on the phone.
truncate -s 8G build/debian/disk.img
sudo mke2fs -q -F -t ext4 -L debian -m 1 -E lazy_itable_init=0,lazy_journal_init=0 -d $ROOT build/debian/disk.img
sudo chown "$(id -u)" build/debian/disk.img
du -h build/debian/*
