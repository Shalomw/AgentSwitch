#!/bin/sh
# The relay's own certificate, for HTTPS without a domain name (docker-compose.direct.yml): EC P-256, ten years, into
# tls/ beside this script; its fingerprint printed — the one each Mac shows once the relay is saved there. Made once:
# a new one means saving the relay again on every Mac.
set -eu
cd "$(dirname "$0")"
if [ -e tls/key.pem ]; then echo "tls/key.pem is there already: move tls/ away first to make another" >&2; exit 1; fi
mkdir -p tls
umask 077
openssl ecparam -name prime256v1 -genkey -noout -out tls/key.pem
openssl req -new -x509 -key tls/key.pem -out tls/cert.pem -days 3650 -sha256 -subj "/CN=AgentSwitch push relay" \
  -addext "basicConstraints=critical,CA:FALSE" -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=serverAuth"
chmod 644 tls/cert.pem
printf 'fingerprint: '
openssl x509 -in tls/cert.pem -noout -fingerprint -sha256 | sed 's/^.*=//' | tr -d ':' | tr 'A-F' 'a-f'
