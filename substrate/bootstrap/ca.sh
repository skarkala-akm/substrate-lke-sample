#!/bin/sh
# Creates the CA and JWT pools Substrate's components sign with, as cmd/ate-setup does
# (internal/localca, internal/localjwtauthority), only where a Secret is missing: replacing one
# would invalidate every certificate or token issued from it. The one exception: a pool whose key
# isn't PKCS#8 can't be loaded, so nothing was ever issued from it, and it is replaced.
set -eu
apk add --no-cache -q openssl kubectl
W=$(mktemp -d); cd "$W"
b64der() { base64 -w0; }
pkcs8() { openssl pkcs8 -topk8 -nocrypt -in "$1" -outform DER | b64der; }

# 0 if the Secret is missing or unusable (and then deleted), 1 if it is fine and stays.
missing() { # namespace name
  kubectl -n "$1" get secret "$2" >/dev/null 2>&1 || return 0
  key=$(kubectl -n "$1" get secret "$2" -o jsonpath='{.data.pool}' | base64 -d |
    sed -n 's/.*"SigningKeyPKCS8":"\([^"]*\)".*/\1/p')
  if echo "$key" | base64 -d | openssl pkcs8 -nocrypt -inform DER -out /dev/null 2>/dev/null; then
    echo "$1/$2: exists"; return 1
  fi
  echo "$1/$2: key is not PKCS#8, replacing"; kubectl -n "$1" delete secret "$2"; return 0
}

ca_pool() { # namespace name ed25519|p256
  missing "$1" "$2" || return 0
  if [ "$3" = ed25519 ]; then openssl genpkey -algorithm ed25519 -out k.pem
  else openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out k.pem; fi
  cat > req.cnf <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $(openssl rand -hex 16)
[ext]
basicConstraints = critical,CA:TRUE
keyUsage = critical,digitalSignature,keyCertSign
subjectKeyIdentifier = hash
EOF
  openssl req -x509 -new -key k.pem -days 365 -config req.cnf -out tls.crt
  cp k.pem tls.key
  printf '{"CAs":[{"ID":"1","SigningKeyPKCS8":"%s","RootCertificateDER":"%s"}],"ActiveForSigning":"1"}' \
    "$(pkcs8 k.pem)" "$(openssl x509 -in tls.crt -outform DER | b64der)" > pool
  kubectl -n "$1" create secret generic "$2" --type=kubernetes.io/tls \
    --from-file=tls.crt --from-file=tls.key --from-file=pool
  rm -f k.pem tls.key tls.crt pool
}

jwt_pool() { # namespace name
  missing "$1" "$2" || return 0
  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out k.pem
  kid=$(openssl pkey -in k.pem -pubout -outform DER | openssl dgst -sha256 -binary | base64 -w0 | tr '+/' '-_' | tr -d '=')
  printf '{"Authorities":[{"ID":"%s","Algorithm":"ES256","SigningKeyPKCS8":"%s"}],"ActiveForSigning":"%s"}' \
    "$kid" "$(pkcs8 k.pem)" "$kid" > pool
  kubectl -n "$1" create secret generic "$2" --from-file=pool
  rm -f k.pem pool
}

P=podcertificate-controller-system
ca_pool $P service-dns-ca-pool ed25519
ca_pool $P pod-identity-ca-pool ed25519
ca_pool $P postgres-ca-pool ed25519
ca_pool ate-system actor-id-ca-pool p256
ca_pool ate-system egress-mitm-ca-pool p256
jwt_pool ate-system actor-id-jwt-pool

# atenet-egress trusts the actor-id roots: kept equal to actor-id-ca-pool's root.
kubectl -n ate-system get secret actor-id-ca-pool -o jsonpath='{.data.tls\.crt}' | base64 -d > ca.crt
if [ "$(kubectl -n ate-system get secret actor-id-ca-certs -o jsonpath='{.data.ca\.crt}' 2>/dev/null | base64 -d)" != "$(cat ca.crt)" ]; then
  kubectl -n ate-system delete secret actor-id-ca-certs --ignore-not-found
  kubectl -n ate-system create secret generic actor-id-ca-certs --from-file=ca.crt
fi
echo done
