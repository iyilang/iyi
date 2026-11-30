#!/usr/bin/env bash
# All keys are generated in the caller's disposable directory.
set -eu
cd "$1"
openssl ecparam -name prime256v1 -genkey -noout -out root.key
openssl req -new -x509 -key root.key -sha256 -days 3650 -subj '/CN=iyi-fetch test root' -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign' -out root.pem
openssl ecparam -name prime256v1 -genkey -noout -out impostor-root.key
openssl req -new -x509 -key impostor-root.key -sha256 -days 3650 -subj '/CN=iyi-fetch test root' -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign' -out impostor-root.pem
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
copy_extensions = copy
[ policy ]
commonName = supplied
EOF
for name in good wrong-host expired impostor; do
  openssl ecparam -name prime256v1 -genkey -noout -out "$name.key"
  case "$name" in
    wrong-host) san='DNS:wrong.example' ;;
    *) san='IP:127.0.0.1,DNS:localhost,DNS:proxied.test' ;;
  esac
  openssl req -new -key "$name.key" -subj "/CN=$name" -addext "subjectAltName=$san" -addext 'extendedKeyUsage=serverAuth' -out "$name.csr"
  if [ "$name" = expired ]; then
    openssl ca -batch -config ca.cnf -startdate 250101000000Z -enddate 251231235959Z -in "$name.csr" -out "$name.pem" -notext
  elif [ "$name" = impostor ]; then
    openssl x509 -req -in "$name.csr" -CA impostor-root.pem -CAkey impostor-root.key -set_serial 123 -days 365 -copy_extensions copy -out "$name.pem"
  else
    openssl x509 -req -in "$name.csr" -CA root.pem -CAkey root.key -set_serial "$([ "$name" = good ] && echo 101 || echo 102)" -days 365 -copy_extensions copy -out "$name.pem"
  fi
done
openssl x509 -in good.pem -outform DER -out good.der
python3 -c 'from pathlib import Path; import base64; b=bytearray(Path("good.der").read_bytes()); b[-1]^=1; s=base64.b64encode(b).decode(); Path("tampered.pem").write_text("-----BEGIN CERTIFICATE-----\n"+"\n".join(s[i:i+64] for i in range(0,len(s),64))+"\n-----END CERTIFICATE-----\n")'
