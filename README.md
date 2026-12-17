# utila-gitops

[![ci](https://github.com/liranZiv27/utila-gitops/actions/workflows/ci.yaml/badge.svg)](https://github.com/liranZiv27/utila-gitops/actions/workflows/ci.yaml)

Infrastructure as Code and Kubernetes manifests for a **proxyless gRPC service mesh on Google Cloud Service Mesh**, deployed with **Argo CD**.

Application code (server, client, Dockerfile) lives in [utila-grpc-app](https://github.com/liranZiv27/utila-grpc-app).

## For reviewers

| Deliverable | Where |
|---|---|
| Technical write-up (Part 1 and the reasoning behind this design) | [`docs/WRITEUP.md`](docs/WRITEUP.md) |
| IaC (Task 3) | [`terraform/`](terraform) |
| `server.go` (Task 4) | [utila-grpc-app/cmd/server/server.go](https://github.com/liranZiv27/utila-grpc-app/blob/main/cmd/server/server.go) |
| `client.go` (Task 5) | [utila-grpc-app/cmd/client/client.go](https://github.com/liranZiv27/utila-grpc-app/blob/main/cmd/client/client.go) |
| Dockerfile | [utila-grpc-app/Dockerfile](https://github.com/liranZiv27/utila-grpc-app/blob/main/Dockerfile) |
| Kubernetes manifests, managed by Argo CD (Task 6) | [`charts/greeter`](charts/greeter), [`argocd/apps`](argocd/apps) |
| Evidence | [`docs/evidence/`](docs/evidence) |
| Design decisions | [`docs/adr/`](docs/adr) |

## Architecture

```mermaid
flowchart LR
  subgraph GH[GitHub]
    APP[utila-grpc-app<br/>Go code, Dockerfile]
    OPS[utila-gitops<br/>Terraform, Helm chart, Argo CD apps]
  end

  subgraph GCP[GCP project]
    CB[Cloud Build] -->|push :sha| AR[(Artifact Registry)]
    TD[[Cloud Service Mesh<br/>xDS control plane<br/>trafficdirector.googleapis.com]]
    subgraph GKE[GKE cluster · fleet member · Dataplane V2]
      ARGO[Argo CD] -->|Helm render + sync| NS
      subgraph NS[namespace grpc-mesh]
        C[greeter-client<br/>xds:///helloworld…:50051]
        S1[greeter-server]
        S2[greeter-server]
        S3[greeter-server]
      end
    end
  end

  APP -->|release.sh| CB
  APP -.->|bumps image.tag| OPS
  OPS -->|watched| ARGO
  TF[terraform apply] -->|APIs, VPC, GKE, fleet, mesh, IAM, AR, Argo CD| GCP

  C <-->|ADS: LDS/RDS/CDS/EDS| TD
  S1 <-->|LDS| TD
  C ==>|HTTP/2 per-request round robin, direct to pod IPs| S1 & S2 & S3
```

There is no sidecar in the data path. The client gets endpoints from the mesh and balances every RPC itself. The Kubernetes Service exists only so the mesh can discover endpoints; kube-proxy and DNS are not used for these calls.

## Repository layout

| Path | What it is |
|---|---|
| [`terraform/`](terraform) | Flat root module. It is small enough that modules would add indirection without reuse. |
| ├ `apis.tf` | Required APIs, plus a wait for service agents to propagate. |
| ├ `network.tf` | VPC `mesh-vpc` with flow logs, pod and service ranges, Cloud NAT (scoped to the subnet, error logging). |
| ├ `gke.tf` | Standard GKE: private nodes, authorized networks on the control plane, Dataplane V2 (NetworkPolicy), Workload Identity, Gateway API, Shielded nodes, security posture, fleet registration. Minimal node service account. |
| ├ `mesh.tf` | `servicemesh` fleet feature; membership switched to the Gateway API config mode ([ADR 0002](docs/adr/0002-gateway-api-config-mode.md)). |
| ├ `iam.tf` | `roles/trafficdirector.client` for the app namespace only ([ADR 0004](docs/adr/0004-namespace-scoped-workload-identity.md)). |
| ├ `registry.tf` | Artifact Registry, with pull access for the nodes on this repository only. |
| └ `argocd.tf` | Argo CD, an AppProject restricted to this repo, and the root app ([ADR 0005](docs/adr/0005-terraform-bootstraps-argocd.md)). |
| [`argocd/apps/`](argocd/apps) | Applications the root app manages ("app of apps"). |
| [`charts/greeter/`](charts/greeter) | Server (3 replicas) and client Deployments, Service, HTTPRoute, PodDisruptionBudget, NetworkPolicies ([ADR 0006](docs/adr/0006-helm-chart-for-workloads.md)). |
| [`scripts/verify.sh`](scripts/verify.sh) | End-to-end check: Argo CD status, pods, mesh state, CSDS dump, client load distribution. |

## How the mesh is wired

* **Routing.** An `HTTPRoute` whose `parentRef` is the `helloworld` Service makes Cloud Service Mesh serve xDS for `xds:///helloworld.grpc-mesh.svc.cluster.local:50051`.
* **Bootstrap.** A `td-grpc-bootstrap` init container writes the xDS bootstrap to an in-memory volume ([ADR 0003](docs/adr/0003-explicit-bootstrap-init-container.md)). The CSM observability env vars (`CSM_MESH_ID`, `CSM_WORKLOAD_NAME`, …) follow Google's guide.
* **Identity.** Pods reach `trafficdirector.googleapis.com` as their Kubernetes service account, through Workload Identity Federation.
* **Readiness and draining.** A server is Ready only once its xDS listener is SERVING. On SIGTERM it reports NOT_SERVING, waits for the mesh to drop the endpoint, then drains in-flight RPCs. A PDB keeps at least 2 of 3 up during node maintenance.

## Deploy

Prerequisites: `gcloud` (logged in, with application-default credentials, and the `alpha` component), `terraform` ≥ 1.9, `kubectl` with `gke-gcloud-auth-plugin`, `helm`, `grpcurl`.

```bash
cp terraform/terraform.tfvars.example terraform/terraform.tfvars   # project, repo URL, your IP
```

```bash
make plan
```

```bash
make apply
```

```bash
make credentials
```

Build and roll out an image. This builds on Cloud Build, then commits the new `image.tag` here, and Argo CD rolls it out:

```bash
make release APP_REPO=../utila-grpc-app
```

Check that it works:

```bash
make verify
```

Open the Argo CD UI:

```bash
make argocd-ui
```

`make lint` runs locally what CI runs on every push: terraform fmt, validate and tflint, Checkov, Trivy, helm lint and kubeconform.

## Cost and teardown

About **$5 to $8 a day**: 3 × e2-standard-2 nodes, the GKE cluster fee (covered by the free tier for one zonal cluster), Cloud NAT, and small amounts of logging and Artifact Registry storage. Cloud Service Mesh with proxyless clients adds no proxy compute.

```bash
make destroy
```

This deletes the Argo CD root app first, so its finalizer prunes the workloads (and their NEGs), and then runs `terraform destroy`. Afterwards, check that `gcloud compute network-endpoint-groups list` is empty.

## Demo shortcuts, and what I'd do in production

| Here | Production |
|---|---|
| Zonal cluster, 3 × e2-standard-2 | Regional cluster or Autopilot, autoscaling, separate system and app pools |
| Local Terraform state | GCS backend with versioning (stub in `versions.tf`), CI running plan and apply through Workload Identity Federation |
| Control plane reachable from one admin IP | DNS-based control plane endpoint with IAM only, or a private endpoint with a bastion or Connect Gateway |
| Plaintext inside the mesh | mTLS by mesh policy. The code already uses xDS credentials, so no code change is needed |
| Public repos, Argo CD via port-forward | Private repos with a GitHub App, Argo CD behind IAP or SSO, admin user disabled, ApplicationSets per environment |
| `release.sh` from a laptop | Cloud Build trigger or GitHub Actions with WIF builds, signs (Binary Authorization) and opens a PR to bump the tag, or Argo CD Image Updater |
| Logs only | CSM OpenTelemetry plugin in both binaries → Cloud Monitoring per-RPC metrics, SLOs and alerts |
