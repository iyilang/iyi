#!/usr/bin/env bash
# All keys are generated in the caller's disposable directory. Every
# extension comes from a file of this script's, not from -addext or
# -copy_extensions: OpenSSL 1.1.1 (the macOS runner's) has no
# -copy_extensions, and its -addext added basicConstraints a second time
# beside the system openssl.cnf's v3_ca, a root no verifier accepts.
# Each leaf names its issuer's key (authorityKeyIdentifier) and its own
# (subjectKeyIdentifier) in that file too: OpenSSL 3 adds both by default,
# LibreSSL (the self-hosted Mac's /usr/bin/openssl) adds neither, and Python
# 3.13's default context verifies with VERIFY_X509_STRICT, which refuses a
# leaf without the authority key ("Missing Authority Key Identifier"). Each
# leaf is signed with -sha256 too: LibreSSL's x509 -req signs with SHA-1,
# which OpenSSL 4 (Homebrew's Python) refuses as "CA signature digest
# algorithm too weak".
set -eu
cd "$1"
cat > req.cnf <<EOF
[ req ]
distinguished_name = dn
x509_extensions = root
prompt = no
[ dn ]
CN = iyi-fetch test root
[ root ]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
EOF
openssl ecparam -name prime256v1 -genkey -noout -out root.key
openssl req -new -x509 -config req.cnf -key root.key -sha256 -days 3650 -out root.pem
openssl ecparam -name prime256v1 -genkey -noout -out impostor-root.key
openssl req -new -x509 -config req.cnf -key impostor-root.key -sha256 -days 3650 -out impostor-root.pem
: > index.txt
printf '1000\n' > serial
cat > ca.cnf <<EOF
[ ca ]
default_ca = local
[ local ]
database = index.txt
serial = serial
new_certs_dir = .
private_key = root.key
certificate = root.pem
default_md = sha256
policy = policy
[ policy ]
commonName = supplied
EOF
for name in good wrong-host expired impostor; do
  openssl ecparam -name prime256v1 -genkey -noout -out "$name.key"
  case "$name" in
    wrong-host) san='DNS:wrong.example' ;;
    *) san='IP:127.0.0.1,IP:::1,DNS:localhost,DNS:proxied.test,DNS:xn--bcher-kva.test' ;;
  esac
  printf 'subjectAltName=%s\nextendedKeyUsage=serverAuth\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid:always\n' "$san" > "$name.ext"
  openssl req -new -config req.cnf -key "$name.key" -subj "/CN=$name" -out "$name.csr"
  if [ "$name" = expired ]; then
    openssl ca -batch -config ca.cnf -extfile "$name.ext" -startdate 250101000000Z -enddate 251231235959Z -in "$name.csr" -out "$name.pem" -notext
  elif [ "$name" = impostor ]; then
    openssl x509 -req -sha256 -in "$name.csr" -CA impostor-root.pem -CAkey impostor-root.key -set_serial 123 -days 365 -extfile "$name.ext" -out "$name.pem"
  else
    openssl x509 -req -sha256 -in "$name.csr" -CA root.pem -CAkey root.key -set_serial "$([ "$name" = good ] && echo 101 || echo 102)" -days 365 -extfile "$name.ext" -out "$name.pem"
  fi
done
openssl x509 -in good.pem -outform DER -out good.der
python3 -c 'from pathlib import Path; import base64; b=bytearray(Path("good.der").read_bytes()); b[-1]^=1; s=base64.b64encode(b).decode(); Path("tampered.pem").write_text("-----BEGIN CERTIFICATE-----\n"+"\n".join(s[i:i+64] for i in range(0,len(s),64))+"\n-----END CERTIFICATE-----\n")'
