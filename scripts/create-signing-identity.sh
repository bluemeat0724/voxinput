#!/bin/sh
set -eu

name="AudioInput Local Signing"
if /usr/bin/security find-identity -p codesigning | grep -Fq "\"$name\""; then
    printf '%s\n' "$name already exists. Reuse it for future builds."
    exit 0
fi

umask 077
work="$(mktemp -d "${TMPDIR:-/tmp}/audio-input-signing.XXXXXX")"
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
password="$(/usr/bin/openssl rand -hex 24)"
printf '%s\n' "$password" > "$work/pass"
/usr/bin/openssl req -new -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
    -subj "/CN=$name" -keyout "$work/key.pem" -out "$work/cert.pem" \
    -config /dev/stdin -extensions codesigning <<'EOF'
[ req ]
distinguished_name = dn
[ dn ]
[ codesigning ]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = codeSigning
EOF
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" \
    -out "$work/identity.p12" -passout "file:$work/pass"
printf 'import "%s" -f pkcs12 -P "%s" -x -T /usr/bin/codesign\n' "$work/identity.p12" "$password" \
    | /usr/bin/security -i
