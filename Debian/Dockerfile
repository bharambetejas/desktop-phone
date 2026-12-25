# The Debian system behind DeskPhone's terminal: 32-bit, because the emulator that runs it on the phone is.
FROM i386/debian:bookworm-slim
ENV DEBIAN_FRONTEND=noninteractive
# The slim image skips manual pages as packages install; keep them.
RUN mv /etc/dpkg/dpkg.cfg.d/docker /root/dpkg-docker.off
RUN apt-get update && apt-get install -y --no-install-recommends \
    linux-image-686 systemd-sysv udev kmod dbus iproute2 ca-certificates locales \
    bash-completion sudo man-db less procps psmisc htop tmux file tree unzip zip xz-utils bzip2 rsync \
    curl wget openssh-client git nano vim python3 python3-pip python3-venv \
    gcc g++ make libc6-dev gdb nodejs ripgrep jq sqlite3 \
 && apt-get clean && apt-mark hold linux-image-686
# npm from its own release: Debian's package pulls in hundreds of others.
RUN mkdir -p /usr/local/lib/node_modules/npm && curl -fsSL https://registry.npmjs.org/npm/-/npm-10.9.4.tgz | tar xz -C /usr/local/lib/node_modules/npm --strip-components=1 \
 && ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx
RUN echo 'en_US.UTF-8 UTF-8' > /etc/locale.gen && locale-gen && echo 'LANG=en_US.UTF-8' > /etc/default/locale
RUN useradd -m -s /bin/bash -G sudo,dialout me && passwd -d me && passwd -d root \
 && echo 'me ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/me && chmod 440 /etc/sudoers.d/me
COPY files/ /
RUN chmod +x /usr/local/bin/install-claude /usr/local/sbin/desk-net /usr/local/sbin/desk-control \
 && systemctl mask systemd-timesyncd.service apt-daily.timer apt-daily-upgrade.timer man-db.timer e2scrub_all.timer fstrim.timer dpkg-db-backup.timer getty@tty1.service \
 && systemctl enable desk-net.service desk-control.service serial-getty@hvc0.service && systemctl set-default multi-user.target \
 && printf '%s\n' virtio_pci virtio_console virtio_net ata_piix sd_mod ext4 > /etc/initramfs-tools/modules && sed -i 's/^MODULES=.*/MODULES=list/' /etc/initramfs-tools/initramfs.conf && update-initramfs -u \
 && chown -R me:me /home/me
