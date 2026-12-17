terraform {
  required_version = ">= 1.9, < 2.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.13"
    }
  }

  # For a team setup, keep state in GCS instead of locally:
  # backend "gcs" {
  #   bucket = "<project-id>-tfstate"
  #   prefix = "grpc-mesh"
  # }
}

provider "google" {
  project = var.project_id
  region  = var.region
}

data "google_client_config" "current" {}

provider "helm" {
  kubernetes = {
    host                   = "https://${google_container_cluster.mesh.endpoint}"
    token                  = data.google_client_config.current.access_token
    cluster_ca_certificate = base64decode(google_container_cluster.mesh.master_auth[0].cluster_ca_certificate)
  }
}
