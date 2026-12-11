variable "name" {
  description = "Label for the cluster; the snapshot bucket is <name>-snapshots (unique in its region)."
  type        = string
  default     = "substrate-sample"
}

variable "region" {
  description = "An Akamai Cloud region with LKE 1.37 and Object Storage."
  type        = string
  default     = "sg-sin-2"
}

variable "node_type" {
  type    = string
  default = "g6-standard-4" # 4 CPU, 8 GB
}

variable "node_count" {
  type    = number
  default = 3
}

variable "repo_url" {
  description = "The Git repository Argo CD installs Substrate from: this one, or your fork."
  type        = string
  default     = "https://github.com/skarkala-akm/substrate-lke-sample"
}

variable "repo_revision" {
  type    = string
  default = "main"
}
