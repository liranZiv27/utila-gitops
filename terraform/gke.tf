resource "google_service_account" "nodes" {
  account_id   = "${var.cluster_name}-nodes"
  display_name = "GKE nodes for ${var.cluster_name}"
}

# Least-privilege node identity: the GKE-provided role for logging/monitoring,
# and pull access on this one Artifact Registry repo only (registry.tf).
resource "google_project_iam_member" "nodes" {
  project = var.project_id
  role    = "roles/container.defaultNodeServiceAccount"
  member  = google_service_account.nodes.member
}

resource "google_container_cluster" "mesh" {
  #checkov:skip=CKV_GCP_65:RBAC via Google Groups needs a Workspace/Cloud Identity domain; out of scope for the demo project
  #checkov:skip=CKV_GCP_66:Binary Authorization is listed as a next step in the README
  #checkov:skip=CKV_GCP_69:GKE metadata server is enabled on the node pool (workload_metadata_config), which checkov does not see
  #checkov:skip=CKV_GCP_61:Intranode visibility is not needed with Dataplane V2 flow logs for this demo
  #checkov:skip=CKV_GCP_12:NetworkPolicy is enforced by Dataplane V2 (datapath_provider = ADVANCED_DATAPATH), which this check does not recognise

  name     = var.cluster_name
  location = var.zone

  network    = google_compute_network.mesh.id
  subnetwork = google_compute_subnetwork.gke.id

  # Node pools are managed separately below.
  remove_default_node_pool = true
  initial_node_count       = 1
  deletion_protection      = var.deletion_protection

  resource_labels = {
    app        = "grpc-mesh"
    managed-by = "terraform"
  }

  # Dataplane V2 (eBPF/Cilium): enforces NetworkPolicy, adds network logging.
  datapath_provider = "ADVANCED_DATAPATH"

  master_auth {
    client_certificate_config {
      issue_client_certificate = false
    }
  }

  # The public endpoint only accepts the admin CIDRs; nodes are private.
  master_authorized_networks_config {
    gcp_public_cidrs_access_enabled = false
    dynamic "cidr_blocks" {
      for_each = var.admin_cidrs
      content {
        cidr_block   = cidr_blocks.value
        display_name = "admin"
      }
    }
  }

  security_posture_config {
    mode               = "BASIC"
    vulnerability_mode = "VULNERABILITY_BASIC"
  }

  release_channel {
    channel = "REGULAR" # Cloud Service Mesh ties the managed data plane to the release channel
  }

  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }

  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = false
    master_ipv4_cidr_block  = "172.16.0.0/28"
  }

  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  gateway_api_config {
    channel = "CHANNEL_STANDARD"
  }

  # Registers the cluster to the project's fleet, which Cloud Service Mesh needs.
  fleet {
    project = var.project_id
  }

  depends_on = [time_sleep.apis]
}

resource "google_container_node_pool" "default" {
  name       = "default"
  cluster    = google_container_cluster.mesh.id
  location   = var.zone
  node_count = var.node_count

  node_config {
    machine_type    = var.machine_type
    disk_size_gb    = 50
    service_account = google_service_account.nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]

    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }

    labels = {
      app = "grpc-mesh"
    }
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }
}
