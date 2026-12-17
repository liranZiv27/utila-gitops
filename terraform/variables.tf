variable "project_id" {
  description = "GCP project that hosts the mesh."
  type        = string
}

variable "region" {
  description = "Region for the network, Artifact Registry and fleet membership."
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "Zone of the (zonal, to keep cost down) GKE cluster."
  type        = string
  default     = "us-central1-a"
}

variable "cluster_name" {
  type    = string
  default = "grpc-mesh"
}

variable "network_name" {
  description = "VPC name. Also passed to td-grpc-bootstrap as --vpc-network-name."
  type        = string
  default     = "mesh-vpc"
}

variable "node_count" {
  type    = number
  default = 3
}

variable "machine_type" {
  type    = string
  default = "e2-standard-2"
}

variable "app_namespace" {
  description = "Kubernetes namespace of the gRPC workloads; its service accounts get roles/trafficdirector.client."
  type        = string
  default     = "grpc-mesh"
}

variable "gitops_repo_url" {
  description = "Git URL of this repository, watched by Argo CD."
  type        = string
}

variable "gitops_revision" {
  type    = string
  default = "main"
}

variable "argocd_chart_version" {
  type    = string
  default = "10.20.12"
}

variable "argocd_apps_chart_version" {
  type    = string
  default = "2.0.10"
}
