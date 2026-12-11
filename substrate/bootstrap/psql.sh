#!/bin/sh
# Creates Substrate's schema, roles and users in the bundled postgres, as cmd/ate-setup does
# (steps/postgres.go): over the pod's local socket, since TCP admits only certificate users.
set -eu
apk add --no-cache -q kubectl
kubectl -n ate-system wait --for=condition=Ready pod/postgres-0 --timeout=900s
{ echo 'BEGIN;'; cat /sql/setup.sql; echo 'COMMIT;'; } |
  kubectl -n ate-system exec -i postgres-0 -c postgres -- psql --no-psqlrc --set=ON_ERROR_STOP=1 \
    --username postgres --dbname atepg --set=substrate_schema=substrate \
    --set=substrate_owner_role=substrate_owner --set=substrate_owner_user=substrate_owner_user \
    --set=substrate_owner_password= --set=substrate_readwrite_role=substrate_readwrite \
    --set=substrate_readwrite_user=substrate_readwrite_user --set=substrate_readwrite_password=
echo done
