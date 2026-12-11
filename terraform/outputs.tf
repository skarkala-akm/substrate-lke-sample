output "kubeconfig" {
  value = local_sensitive_file.kubeconfig.filename
}

# Put these in ../substrate/settings.yaml (they are its defaults for the default name and region).
output "settings" {
  value = {
    snapshotBucket = linode_object_storage_bucket.snapshots.label
    s3Endpoint     = "https://${linode_object_storage_bucket.snapshots.s3_endpoint}"
    s3Region       = split(".", linode_object_storage_bucket.snapshots.s3_endpoint)[0]
  }
}

# For ../teardown.sh, which empties the bucket before terraform destroy.
output "snapshot_key" {
  value = {
    access_key = linode_object_storage_key.snapshots.access_key
    secret_key = linode_object_storage_key.snapshots.secret_key
  }
  sensitive = true
}
