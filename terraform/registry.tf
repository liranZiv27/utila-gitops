resource "google_artifact_registry_repository" "images" {
  repository_id = "grpc-mesh"
  location      = var.region
  format        = "DOCKER"
  description   = "Images for the proxyless gRPC demo"

  depends_on = [google_project_service.services]
}
