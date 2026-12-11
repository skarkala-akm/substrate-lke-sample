#!/usr/bin/env bash
# Removes everything the sample created. terraform destroy alone isn't enough: deleting an LKE
# cluster leaves its CSI volumes behind (the database's), and a bucket must be empty to delete.
set -euo pipefail
cd "$(dirname "$0")/terraform"
export KUBECONFIG=$PWD/kubeconfig

# Argo CD would put things back: remove its Application first (Substrate's resources stay).
kubectl -n argocd delete application substrate --ignore-not-found
# The database's claim; its storage class deletes the volume with it.
kubectl -n ate-system delete statefulset postgres --ignore-not-found --wait
kubectl -n ate-system delete pvc --all --wait
kubectl wait --for=delete pv --all --timeout=5m || true

# The bucket's snapshots.
endpoint=$(terraform output -json settings | jq -r .s3Endpoint)
bucket=$(terraform output -json settings | jq -r .snapshotBucket)
AWS_ACCESS_KEY_ID=$(terraform output -json snapshot_key | jq -r .access_key) \
AWS_SECRET_ACCESS_KEY=$(terraform output -json snapshot_key | jq -r .secret_key) \
uv run -q --no-project --with boto3 python - "$endpoint" "$bucket" <<'PY'
import sys, boto3
endpoint, bucket = sys.argv[1], sys.argv[2]
s3 = boto3.client("s3", endpoint_url=endpoint, region_name=endpoint.split("//")[1].split(".")[0])
n = 0
for page in s3.get_paginator("list_objects_v2").paginate(Bucket=bucket):
    keys = [{"Key": o["Key"]} for o in page.get("Contents", [])]
    if keys:
        s3.delete_objects(Bucket=bucket, Delete={"Objects": keys}); n += len(keys)
print(f"deleted {n} snapshot objects")
PY

terraform destroy "$@"   # e.g. -auto-approve
