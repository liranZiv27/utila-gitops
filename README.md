# utila-gitops

Infrastructure as Code and Kubernetes manifests for a **proxyless gRPC service mesh on Google Cloud Service Mesh**, deployed with **Argo CD**.

The application code (server, client, Dockerfile) lives in [utila-grpc-app](https://github.com/liranZiv27/utila-grpc-app).

## What gets built

| Layer | Where | Notes |
|---|---|---|
| APIs | [`terraform/apis.tf`](terraform/apis.tf) | GKE, Fleet, Cloud Service Mesh, Traffic Director, Network Services, Artifact Registry, Cloud Build… |
| Network | [`terraform/network.tf`](terraform/network.tf) | Custom VPC `mesh-vpc` with pod/service secondary ranges, Cloud NAT for private nodes. |
| GKE | [`terraform/gke.tf`](terraform/gke.tf) | Standard zonal cluster, REGULAR channel, private nodes, Workload Identity, Gateway API (standard), registered to the fleet, dedicated least-privilege node SA. |
| Mesh | [`terraform/mesh.tf`](terraform/mesh.tf) | `servicemesh` fleet feature, and the membership switched to the **Gateway API** config mode. |
| IAM | [`terraform/iam.tf`](terraform/iam.tf) | `roles/trafficdirector.client` granted to the `grpc-mesh` namespace only, through Workload Identity Federation (no Google service account keys, no GSA). |
| Registry | [`terraform/registry.tf`](terraform/registry.tf) | Artifact Registry repo `grpc-mesh`. |
| GitOps | [`terraform/argocd.tf`](terraform/argocd.tf) | Argo CD (Helm) and a root "app of apps" Application pointing at [`argocd/apps`](argocd/apps). |
| Workloads | [`charts/greeter`](charts/greeter) | Helm chart: service accounts, Service, HTTPRoute, server (3 replicas) and client Deployments. Image tag in `values.yaml`. |

After `terraform apply`, Terraform's job is done: everything in `argocd/` and `charts/` is reconciled by Argo CD from Git (automated sync, prune and self-heal).

```
terraform apply ──▶ GKE + fleet + CSM + IAM + Argo CD + root Application
                                                   │ watches argocd/apps
                                                   ▼
                                       Application "greeter" ──▶ charts/greeter (Helm)
```

## How the mesh is wired

* **Gateway API config mode.** An `HTTPRoute` whose `parentRef` is the `helloworld` Service tells Cloud Service Mesh to serve xDS for `xds:///helloworld.grpc-mesh.svc.cluster.local:50051`. No sidecars and no Istio CRDs.
* **Bootstrap.** Each pod has a `td-grpc-bootstrap` init container that writes the xDS bootstrap to an in-memory volume. I chose this over the automatic bootstrap injector (`mesh.cloud.google.com/csm-injection=proxyless`) so pod startup has no extra dependency on a Google-run webhook, and the config is visible in Git.
* **Identity.** The pods' Kubernetes service accounts call `trafficdirector.googleapis.com` as themselves through Workload Identity Federation. The IAM binding is scoped to one namespace, not the whole workload pool as in Google's quick-start.
* **Readiness.** The server is Ready only when its xDS listener is SERVING (see the app repo).

### One step outside the Terraform provider

The Google provider (8.x) has no field for the mesh membership's `configApi`, so [`mesh.tf`](terraform/mesh.tf) runs the official `gcloud alpha container fleet mesh update --config-api gateway` from a `terraform_data` resource. It runs once, after the cluster and node pool exist.

## Deploy

Prerequisites: `gcloud` (logged in, with application-default credentials), `terraform` ≥ 1.9, `kubectl` and `gke-gcloud-auth-plugin`.

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars   # set project_id and gitops_repo_url
terraform init
terraform apply
```

```bash
$(terraform output -raw get_credentials)
```

Build and roll out an image (from the app repo):

```bash
scripts/release.sh <project-id> ../utila-gitops
```

### Verify

```bash
kubectl -n argocd get applications
kubectl -n grpc-mesh get pods -o wide
kubectl -n grpc-mesh logs deploy/greeter-client -f
```

The client log shows `served_by` rotating across the three server pods, over one long-lived channel.

Argo CD UI:

```bash
kubectl -n argocd port-forward svc/argocd-server 8081:80
```

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
```

## Tear down

```bash
cd terraform && terraform destroy
```

## Choices made for a demo, and what I'd change in production

* **Zonal cluster, 3 × e2-standard-2.** Cheap. Production: regional cluster, autoscaling node pools, or Autopilot.
* **Local Terraform state.** Production: the GCS backend commented in `versions.tf`, with state locking.
* **Public repos, Argo CD reached by port-forward.** Production: private repos with a deploy key or GitHub App, Argo CD behind IAP or SSO, and `ApplicationSet`s per environment.
* **Plaintext traffic in the mesh.** The code already uses xDS credentials, so mTLS is a mesh policy change, not a code change.
* **Manual release script.** Production: a Cloud Build trigger or GitHub Actions with Workload Identity Federation, or Argo CD Image Updater, writes the tag back to Git.
