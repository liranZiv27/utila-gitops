# Evidence

Captured from the live environment after `terraform apply` and the first release.

| # | File | Shows |
|---|---|---|
| 1 | `01-terraform-apply.txt` | Terraform apply output and outputs |
| 2 | `02-argocd-apps.png` | Argo CD: root and greeter apps Synced / Healthy |
| 3 | `03-argocd-tree.png` | Argo CD resource tree of the greeter app |
| 4 | `04-pods.txt` | Server (3) and client pods, Ready, spread across nodes |
| 5 | `05-client-distribution.txt` | Client log: calls rotating across all server pods on one channel |
| 6 | `06-csds.txt` | xDS resources a server pod received from Cloud Service Mesh (CSDS) |
| 7 | `07-gcp-mesh.png` | GCP console: fleet / Cloud Service Mesh |
| 8 | `08-scale-out.txt` | Scaling servers 3 → 5: new pods get traffic within seconds, no errors |
