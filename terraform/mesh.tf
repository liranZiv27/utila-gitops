# Cloud Service Mesh fleet feature.
resource "google_gke_hub_feature" "mesh" {
  name     = "servicemesh"
  location = "global"

  depends_on = [google_project_service.services]
}

# Switch the cluster's membership to the Kubernetes Gateway API config mode
# (HTTPRoute/GRPCRoute attached to Services), which is what proxyless gRPC
# on GKE uses. The google provider (8.x) has no field for configApi yet, so
# this one step goes through gcloud, mirroring the official guide:
# https://docs.cloud.google.com/service-mesh/docs/gateway/proxyless-grpc-mesh
resource "terraform_data" "mesh_config_api_gateway" {
  triggers_replace = [google_container_cluster.mesh.fleet[0].membership, google_gke_hub_feature.mesh.id]

  provisioner "local-exec" {
    command = <<-EOT
      gcloud alpha container fleet mesh update \
        --config-api gateway \
        --memberships ${google_container_cluster.mesh.fleet[0].membership} \
        --project ${var.project_id} --quiet
    EOT
  }

  depends_on = [google_container_node_pool.default]
}
