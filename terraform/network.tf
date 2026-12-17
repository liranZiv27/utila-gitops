resource "google_compute_network" "mesh" {
  name                    = var.network_name
  auto_create_subnetworks = false
  depends_on              = [time_sleep.apis]
}

resource "google_compute_subnetwork" "gke" {
  name                     = "${var.cluster_name}-nodes"
  network                  = google_compute_network.mesh.id
  region                   = var.region
  ip_cidr_range            = "10.10.0.0/20"
  private_ip_google_access = true

  log_config {
    aggregation_interval = "INTERVAL_5_SEC"
    flow_sampling        = 0.5
    metadata             = "INCLUDE_ALL_METADATA"
  }

  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = "10.20.0.0/16"
  }
  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = "10.30.0.0/20"
  }
}

# Nodes have no public IPs; Cloud NAT gives them egress (image pulls from
# gcr.io / ghcr.io for Argo CD, GitHub for the GitOps repo).
resource "google_compute_router" "nat" {
  name    = "${var.cluster_name}-router"
  network = google_compute_network.mesh.id
  region  = var.region
}

resource "google_compute_router_nat" "nat" {
  name                               = "${var.cluster_name}-nat"
  router                             = google_compute_router.nat.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"

  subnetwork {
    name                    = google_compute_subnetwork.gke.id
    source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
  }

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

# Explicit firewall posture for the VPC. GKE adds its own allow rules
# (priority 1000) for control plane and intra-cluster traffic; everything else
# inbound is denied by the lowest-priority rule below.
resource "google_compute_firewall" "allow_health_checks" {
  name        = "${var.network_name}-allow-google-health-checks"
  network     = google_compute_network.mesh.id
  description = "Google Cloud health checkers to the gRPC and admin ports (NEG backends of the mesh)."
  direction   = "INGRESS"
  priority    = 1000

  source_ranges = ["35.191.0.0/16", "130.211.0.0/22"]
  allow {
    protocol = "tcp"
    ports    = ["50051", "8080"]
  }

  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}

resource "google_compute_firewall" "deny_all_ingress" {
  name        = "${var.network_name}-deny-all-ingress"
  network     = google_compute_network.mesh.id
  description = "Default deny for anything not explicitly allowed."
  direction   = "INGRESS"
  priority    = 65534

  source_ranges = ["0.0.0.0/0"]
  deny {
    protocol = "all"
  }

  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}
