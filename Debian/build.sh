#!/bin/bash
# Build the Debian disk and kernel into build/debian. Runs on x86 Linux with Docker (see .github/workflows/debian.yml).
set -euo pipefail
cd "$(dirname "$0")/.."
[ ! -e build/debian ] || { echo "build/debian already exists; move it away first"; exit 1; }
mkdir -p build/debian build/debian-root
docker build --network=host --platform linux/386 -t deskphone-debian Debian
C=$(docker create --platform linux/386 deskphone-debian true)
docker export "$C" | sudo tar x -C build/debian-root --exclude=.dockerenv
echo '/dev/sda / ext4 noatime 0 1' | sudo tee build/debian-root/etc/fstab > /dev/null
sudo cat build/debian-root/boot/vmlinuz-* > build/debian/vmlinuz
sudo cat build/debian-root/boot/initrd.img-* > build/debian/initrd.img
# Room to grow; unused space takes no storage on the phone.
truncate -s 8G build/debian/disk.img
sudo mke2fs -q -F -t ext4 -L debian -m 1 -E lazy_itable_init=0,lazy_journal_init=0 -d build/debian-root build/debian/disk.img
sudo chown "$(id -u)" build/debian/disk.img
du -h build/debian/*
