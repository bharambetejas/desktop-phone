# A throwaway xrdp server for scripts/preview.sh test DIR rdp. Never expose it beyond this machine.
FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends xrdp xorgxrdp xterm xfonts-base ssl-cert && rm -rf /var/lib/apt/lists/*
RUN echo LANG=C.UTF-8 > /etc/default/locale && useradd -m -s /bin/bash desk && echo desk:desk | chpasswd && adduser xrdp ssl-cert \
 && printf '#!/bin/sh\nexec xterm -geometry 200x60+0+0 -fg white -bg navy\n' > /home/desk/.xsession && chmod +x /home/desk/.xsession && chown desk /home/desk/.xsession
CMD ["sh", "-c", "mkdir -p /run/xrdp/sockdir && chmod 3777 /run/xrdp/sockdir && xrdp-sesman && exec xrdp --nodaemon"]
