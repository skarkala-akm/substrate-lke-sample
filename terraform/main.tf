# An LKE 1.37 cluster, a bucket for actor snapshots, and Argo CD, which installs Substrate from
# ../substrate. Kubernetes 1.37 serves the pod certificates and trust bundles Substrate's identities
# need (certificates.k8s.io/v1), with no feature gates.

provider "linode" {} # LINODE_TOKEN

resource "linode_lke_cluster" "this" {
  label       = var.name
  region      = var.region
  k8s_version = "1.37"
  tags        = ["substrate"]
  pool {
    type  = var.node_type
    count = var.node_count
  }
}

resource "linode_object_storage_bucket" "snapshots" {
  region = var.region
  label  = "${var.name}-snapshots"
}

resource "linode_object_storage_key" "snapshots" {
  label = "${var.name}-snapshots"
  bucket_access {
    bucket_name = linode_object_storage_bucket.snapshots.label
    region      = var.region
    permissions = "read_write"
  }
}

locals {
  kubeconfig = yamldecode(base64decode(linode_lke_cluster.this.kubeconfig))
  cluster    = local.kubeconfig.clusters[0].cluster
}

resource "local_sensitive_file" "kubeconfig" {
  filename        = "${path.module}/kubeconfig"
  content         = base64decode(linode_lke_cluster.this.kubeconfig)
  file_permission = "0600"
}

provider "kubernetes" {
  host                   = local.cluster.server
  cluster_ca_certificate = base64decode(local.cluster["certificate-authority-data"])
  token                  = local.kubeconfig.users[0].user.token
}

provider "helm" {
  kubernetes = {
    host                   = local.cluster.server
    cluster_ca_certificate = base64decode(local.cluster["certificate-authority-data"])
    token                  = local.kubeconfig.users[0].user.token
  }
}

# The snapshot bucket's key, for the objectstore-plugin sidecars. Kept out of Git; Argo CD adopts
# the namespace when it syncs.
resource "kubernetes_namespace_v1" "ate_system" {
  metadata { name = "ate-system" }
  lifecycle { ignore_changes = [metadata] }
}

resource "kubernetes_secret_v1" "s3" {
  metadata {
    name      = "ate-objectstore-s3"
    namespace = kubernetes_namespace_v1.ate_system.metadata[0].name
  }
  data = {
    AWS_ACCESS_KEY_ID     = linode_object_storage_key.snapshots.access_key
    AWS_SECRET_ACCESS_KEY = linode_object_storage_key.snapshots.secret_key
  }
}

# Argo CD; then, once its CRDs exist, one Application: ../substrate from repo_url. From here on
# Argo CD applies Substrate.
resource "helm_release" "argocd" {
  name             = "argocd"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = "10.20.9"
  namespace        = "argocd"
  create_namespace = true
  wait             = true
  timeout          = 600
  values = [yamlencode({
    dex           = { enabled = false }
    notifications = { enabled = false }
  })]
  depends_on = [kubernetes_secret_v1.s3]
}

resource "helm_release" "substrate_app" {
  name       = "substrate-app"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = "2.0.10"
  namespace  = "argocd"
  values = [yamlencode({
    applications = {
      substrate = {
        namespace   = "argocd"
        project     = "default"
        source      = { repoURL = var.repo_url, targetRevision = var.repo_revision, path = "substrate" }
        destination = { server = "https://kubernetes.default.svc" }
        syncPolicy = {
          automated   = { prune = true, selfHeal = true }
          syncOptions = ["ServerSideApply=true"]
          retry       = { limit = 10, backoff = { duration = "20s", factor = 2, maxDuration = "5m" } }
        }
      }
    }
  })]
  depends_on = [helm_release.argocd]
}
