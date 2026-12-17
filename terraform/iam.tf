# Lets workloads in the app namespaces fetch xDS config from Cloud Service Mesh
# (trafficdirector.googleapis.com). Scoped to the namespace through Workload
# Identity Federation for GKE, instead of the guide's
# "allAuthenticatedUsers" binding for the whole workload pool.
resource "google_project_iam_member" "td_client" {
  for_each = toset(var.app_namespaces)
  project  = var.project_id
  role     = "roles/trafficdirector.client"
  member   = "principalSet://iam.googleapis.com/projects/${data.google_project.current.number}/locations/global/workloadIdentityPools/${var.project_id}.svc.id.goog/namespace/${each.value}"

  depends_on = [google_container_cluster.mesh]
}

moved {
  from = google_project_iam_member.td_client
  to   = google_project_iam_member.td_client["grpc-mesh"]
}
