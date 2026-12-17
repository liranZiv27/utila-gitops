resource "google_artifact_registry_repository" "images" {
  repository_id = "grpc-mesh"
  location      = var.region
  format        = "DOCKER"
  description   = "Images for the proxyless gRPC demo"

  #checkov:skip=CKV_GCP_84:Google-managed encryption is sufficient for a public demo image
  depends_on = [time_sleep.apis]
}

resource "google_artifact_registry_repository_iam_member" "nodes_pull" {
  repository = google_artifact_registry_repository.images.name
  location   = google_artifact_registry_repository.images.location
  role       = "roles/artifactregistry.reader"
  member     = google_service_account.nodes.member
}
