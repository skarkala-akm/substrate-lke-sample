terraform {
  required_version = ">= 1.9"
  required_providers {
    linode     = { source = "linode/linode", version = "4.10.0" }
    kubernetes = { source = "hashicorp/kubernetes", version = "3.6.0" }
    helm       = { source = "hashicorp/helm", version = "3.3.0" }
    local      = { source = "hashicorp/local", version = "2.9.1" }
  }
}
