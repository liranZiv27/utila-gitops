# Cloud Service Mesh fleet feature.
resource "google_gke_hub_feature" "mesh" {
  name     = "servicemesh"
  location = "global"

  depends_on = [time_sleep.apis]
}

# Switch the cluster's membership to the Kubernetes Gateway API config mode
# (HTTPRoute/GRPCRoute attached to Services), which is what proxyless gRPC
# on GKE uses. The google provider (8.x) has no field for configApi yet, so
# this one step goes through gcloud, mirroring the official guide:
# https://docs.cloud.google.com/service-mesh/docs/gateway/proxyless-grpc-mesh
resource "terraform_data" "mesh_config_api_gateway" {
  triggers_replace = [
    google_container_cluster.mesh.fleet[0].membership,
    google_gke_hub_feature.mesh.id,
  ]

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      gcloud alpha container fleet mesh update \
        --config-api gateway \
        --memberships ${google_container_cluster.mesh.fleet[0].membership_id} \
        --location ${google_container_cluster.mesh.fleet[0].membership_location} \
        --project ${var.project_id} --quiet
      # Fail the apply if the setting did not stick.
      gcloud alpha container fleet mesh describe --project ${var.project_id} --format=json \
        | grep -qi 'CONFIG_API_GATEWAY'
    EOT
  }

  depends_on = [google_container_node_pool.default]
}
