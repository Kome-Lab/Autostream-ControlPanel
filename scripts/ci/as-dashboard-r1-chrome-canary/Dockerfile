# Fixed linux/amd64 child of the verified Node image index.
FROM node:26.5.0-bookworm-slim@sha256:607728e8751f69809c871e2cfa65d645f51ffacb5a0e9fc60f4cb7404ee5c16a AS packages
ARG DEBIAN_SNAPSHOT
ARG DEBIAN_SECURITY_SNAPSHOT
RUN test -n "$DEBIAN_SNAPSHOT" && test -n "$DEBIAN_SECURITY_SNAPSHOT" \
 && rm -f /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources \
 && printf '%s\n' \
      "deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg check-valid-until=no] https://snapshot.debian.org/archive/debian/$DEBIAN_SNAPSHOT/ bookworm main" \
      "deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg check-valid-until=no] https://snapshot.debian.org/archive/debian/$DEBIAN_SNAPSHOT/ bookworm-updates main" \
      "deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg check-valid-until=no] https://snapshot.debian.org/archive/debian-security/$DEBIAN_SECURITY_SNAPSHOT/ bookworm-security main" \
      >/etc/apt/sources.list.d/as-diagnostic-snapshot.list \
 && test -s /usr/share/keyrings/debian-archive-keyring.gpg \
 && pem="$(mktemp /tmp/as-apt-bootstrap.XXXXXX)" && trap 'rm -f -- "$pem"' EXIT \
 && node --use-bundled-ca -e 'const { rootCertificates: roots } = require("node:tls"); if (!roots.length) process.exit(1); process.stdout.write(roots.join("\n") + "\n")' >"$pem" \
 && test -s "$pem" && chmod 0644 "$pem" \
 && apt-get -o "Acquire::https::CAInfo=$pem" update -o APT::Update::Error-Mode=any \
 && apt-get -o "Acquire::https::CAInfo=$pem" install -y --no-install-recommends ca-certificates fonts-liberation fonts-noto-cjk \
      libatomic1 libasound2 libatk-bridge2.0-0 libatk1.0-0 libcairo2 libcups2 libdbus-1-3 libdrm2 libexpat1 \
      libgbm1 libglib2.0-0 libgtk-3-0 libnspr4 libnss3 libpango-1.0-0 libu2f-udev \
      libvulkan1 libx11-6 libxcb1 libxcomposite1 libxdamage1 libxext6 libxfixes3 libxkbcommon0 \
      libxrandr2 libxshmfence1 xdg-utils unzip \
 && test -s /etc/ssl/certs/ca-certificates.crt && test -r /etc/ssl/certs/ca-certificates.crt \
 && grep -qm1 'BEGIN CERTIFICATE' /etc/ssl/certs/ca-certificates.crt \
 && rm -f -- "$pem" \
 && dpkg-query -W -f='${binary:Package}\t${Version}\n' | LC_ALL=C sort >/tmp/debian-packages.tsv \
 && rm -rf /var/lib/apt/lists/*


FROM packages AS chrome-canary
ARG DEBIAN_PACKAGES_SHA256
RUN printf '%s  /tmp/debian-packages.tsv\n' "$DEBIAN_PACKAGES_SHA256" | sha256sum --check --status
COPY chrome.zip /tmp/as-chrome.zip
RUN unzip -q /tmp/as-chrome.zip -d /opt/as \
 && rm /tmp/as-chrome.zip \
 && test -x /opt/as/chrome-linux64/chrome \
 && test "$(node --version)" = v26.5.0
COPY inside.sh /opt/as/inside.sh
USER 1000:1000
WORKDIR /tmp
