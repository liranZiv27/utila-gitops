variable "project_id" {
  description = "GCP project that hosts the mesh."
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be a valid GCP project ID."
  }
}

variable "region" {
  description = "Region for the network, Artifact Registry and fleet membership."
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "Zone of the GKE cluster (zonal to keep the demo cheap; use a region in production)."
  type        = string
  default     = "us-central1-a"
}

variable "cluster_name" {
  description = "GKE cluster name; also the fleet membership ID."
  type        = string
  default     = "grpc-mesh"
}

variable "network_name" {
  description = "VPC name. Also passed to td-grpc-bootstrap as --vpc-network-name."
  type        = string
  default     = "mesh-vpc"
}

variable "node_count" {
  description = "Nodes in the default pool."
  type        = number
  default     = 3
  validation {
    condition     = var.node_count >= 1
    error_message = "node_count must be at least 1."
  }
}

variable "machine_type" {
  description = "Machine type of the default pool."
  type        = string
  default     = "e2-standard-2"
}

variable "admin_cidrs" {
  description = "CIDRs allowed to reach the GKE control plane's public endpoint (your workstation / CI egress)."
  type        = list(string)
  validation {
    condition     = length(var.admin_cidrs) > 0 && alltrue([for c in var.admin_cidrs : can(cidrnetmask(c)) && c != "0.0.0.0/0"])
    error_message = "admin_cidrs must be non-empty valid CIDRs and must not include 0.0.0.0/0."
  }
}

variable "deletion_protection" {
  description = "Protect the cluster from terraform destroy. Keep true outside throwaway demos."
  type        = bool
  default     = true
}

variable "app_namespaces" {
  description = "Namespaces of the gRPC workloads (one per environment); their service accounts get roles/trafficdirector.client."
  type        = list(string)
  default     = ["grpc-mesh", "grpc-mesh-prod"]
}

variable "github_owner" {
  description = "GitHub owner of the app repository."
  type        = string
  default     = "liranZiv27"
}

variable "github_owner_id" {
  description = "Numeric GitHub ID of the owner (part of GitHub's immutable OIDC subject)."
  type        = string
  default     = "21289999"
}

variable "github_app_repo_id" {
  description = "Numeric GitHub ID of the app repository (part of GitHub's immutable OIDC subject)."
  type        = string
  default     = "1500412502"
}

variable "github_app_repo_name" {
  description = "App repository whose main-branch CI may push images, via Workload Identity Federation."
  type        = string
  default     = "utila-grpc-app"
}

variable "gitops_repo_url" {
  description = "HTTPS Git URL of this repository, watched by Argo CD."
  type        = string
  validation {
    condition     = startswith(var.gitops_repo_url, "https://")
    error_message = "gitops_repo_url must be an https:// URL."
  }
}

variable "gitops_revision" {
  description = "Branch, tag or commit Argo CD tracks."
  type        = string
  default     = "main"
}

variable "argocd_chart_version" {
  description = "argo-cd Helm chart version."
  type        = string
  default     = "10.20.12"
}

variable "argocd_apps_chart_version" {
  description = "argocd-apps Helm chart version (root Application and AppProject)."
  type        = string
  default     = "2.0.10"
}
