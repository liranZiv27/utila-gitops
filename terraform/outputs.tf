output "cluster_name" {
  value = google_container_cluster.mesh.name
}

output "get_credentials" {
  value = "gcloud container clusters get-credentials ${google_container_cluster.mesh.name} --zone ${var.zone} --project ${var.project_id}"
}

output "image_repository" {
  value = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.images.repository_id}"
}

output "mesh_id" {
  description = "Value for CSM_MESH_ID in the workloads."
  value       = "proj-${data.google_project.current.number}"
}

output "fleet_membership" {
  value = google_container_cluster.mesh.fleet[0].membership
}
