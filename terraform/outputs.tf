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
