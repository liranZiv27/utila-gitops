output "cluster_name" {
  description = "GKE cluster name."
  value       = google_container_cluster.mesh.name
}

output "get_credentials" {
  description = "Command to point kubectl at the cluster."
  value       = "gcloud container clusters get-credentials ${google_container_cluster.mesh.name} --zone ${var.zone} --project ${var.project_id}"
}

output "image_repository" {
  description = "Artifact Registry path for the greeter image."
  value       = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.images.repository_id}"
}

output "mesh_id" {
  description = "Value for mesh.meshId in charts/greeter/values.yaml (CSM_MESH_ID)."
  value       = "proj-${data.google_project.current.number}"
}

output "fleet_membership" {
  description = "Fleet membership of the cluster."
  value       = google_container_cluster.mesh.fleet[0].membership
}

output "ci_workload_identity_provider" {
  description = "Value for the GCP_WIF_PROVIDER variable in the app repo's GitHub Actions."
  value       = google_iam_workload_identity_pool_provider.github.name
}

output "ci_service_account" {
  description = "Value for the GCP_CI_SERVICE_ACCOUNT variable in the app repo's GitHub Actions."
  value       = google_service_account.ci_publisher.email
}
