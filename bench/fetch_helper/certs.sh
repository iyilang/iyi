#!/usr/bin/env bash
# All keys are generated in the caller's disposable directory.
set -eu
cd "$1"
OPENSSL="${OPENSSL:-openssl}"
cat > req.cnf <<'EOF'
[ req ]
distinguished_name = dn
[ dn ]
[ root_ext ]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
EOF
"$OPENSSL" ecparam -name prime256v1 -genkey -noout -out root.key
"$OPENSSL" req -new -x509 -key root.key -sha256 -days 3650 -subj '/CN=iyi-fetch test root' -config req.cnf -extensions root_ext -out root.pem
"$OPENSSL" ecparam -name prime256v1 -genkey -noout -out impostor-root.key
"$OPENSSL" req -new -x509 -key impostor-root.key -sha256 -days 3650 -subj '/CN=iyi-fetch test root' -config req.cnf -extensions root_ext -out impostor-root.pem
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
  "$OPENSSL" ecparam -name prime256v1 -genkey -noout -out "$name.key"
  case "$name" in
    wrong-host) san='DNS:wrong.example' ;;
    *) san='IP:127.0.0.1,DNS:localhost,DNS:proxied.test' ;;
  esac
  cat > server.cnf <<EOF
[ server_ext ]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = serverAuth
subjectAltName = $san
EOF
  "$OPENSSL" req -new -key "$name.key" -subj "/CN=$name" -config req.cnf -out "$name.csr"
  if [ "$name" = expired ]; then
    "$OPENSSL" ca -batch -config ca.cnf -extfile server.cnf -extensions server_ext -startdate 250101000000Z -enddate 251231235959Z -in "$name.csr" -out "$name.pem" -notext
  elif [ "$name" = impostor ]; then
    "$OPENSSL" x509 -req -in "$name.csr" -CA impostor-root.pem -CAkey impostor-root.key -set_serial 123 -sha256 -days 365 -extfile server.cnf -extensions server_ext -out "$name.pem"
  else
    "$OPENSSL" x509 -req -in "$name.csr" -CA root.pem -CAkey root.key -set_serial "$([ "$name" = good ] && echo 101 || echo 102)" -sha256 -days 365 -extfile server.cnf -extensions server_ext -out "$name.pem"
  fi
done
"$OPENSSL" x509 -in good.pem -outform DER -out good.der
"${PYTHON:-python3}" -c 'from pathlib import Path; import base64; b=bytearray(Path("good.der").read_bytes()); b[-1]^=1; s=base64.b64encode(b).decode(); Path("tampered.pem").write_text("-----BEGIN CERTIFICATE-----\n"+"\n".join(s[i:i+64] for i in range(0,len(s),64))+"\n-----END CERTIFICATE-----\n")'
