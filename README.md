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
| Delivery: automatic to dev, manual promotion to prod | [Delivery pipeline](#delivery-pipeline), [ADR 0007](docs/adr/0007-continuous-delivery-and-manual-promotion.md) |
| Evidence (load balancing, scale-out, drain, CD to dev and promotion to prod, screenshots) | [`docs/evidence/`](docs/evidence) |
| Design decisions | [`docs/adr/`](docs/adr) (0001 to 0007) |

## Architecture

```mermaid
flowchart LR
  subgraph GH[GitHub]
    APP[utila-grpc-app<br/>Go code, Dockerfile]
    OPS[utila-gitops<br/>Terraform, Helm chart, Argo CD apps]
  end

  subgraph GCP[GCP project]
    AR[(Artifact Registry)]
    TD[[Cloud Service Mesh<br/>xDS control plane<br/>trafficdirector.googleapis.com]]
    subgraph GKE[GKE cluster · fleet member · Dataplane V2]
      ARGO[Argo CD] -->|auto-sync| NS
      ARGO -->|auto-sync| NSP
      subgraph NS[dev · namespace grpc-mesh]
        C[greeter-client<br/>xds:///helloworld…:50051]
        S1[greeter-server]
        S2[greeter-server]
        S3[greeter-server]
      end
      NSP[prod · namespace grpc-mesh-prod<br/>same chart, values-prod.yaml]
    end
  end

  APP -->|merge to main: GitHub Actions, keyless WIF, push :sha| AR
  APP -.->|CI commits tag to values-dev.yaml| OPS
  OPS -.->|promote-to-prod PR, merged by a human| OPS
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
| ├ `iam.tf` | `roles/trafficdirector.client` for the app namespaces only ([ADR 0004](docs/adr/0004-namespace-scoped-workload-identity.md)). |
| ├ `ci.tf` | Keyless CI: a Workload Identity pool trusting only `main` of the app repo, and a service account that can only push to the image repository. |
| ├ `registry.tf` | Artifact Registry, with pull access for the nodes on this repository only. |
| └ `argocd.tf` | Argo CD, an AppProject restricted to this repo, and the root app ([ADR 0005](docs/adr/0005-terraform-bootstraps-argocd.md)). |
| [`argocd/apps/`](argocd/apps) | Applications the root app manages ("app of apps"): `greeter` (dev) and `greeter-prod`. |
| [`charts/greeter/`](charts/greeter) | `values.yaml` holds shared defaults; `values-dev.yaml` and `values-prod.yaml` hold each environment's image tag and replicas. Server and client Deployments, Service, HTTPRoute, PodDisruptionBudget, NetworkPolicies ([ADR 0006](docs/adr/0006-helm-chart-for-workloads.md)). |
| [`.github/workflows/`](.github/workflows) | `ci` (lint and scan on every push) and `promote-to-prod` (manual promotion). |
| [`scripts/verify.sh`](scripts/verify.sh) | End-to-end check: Argo CD status, pods, mesh state, CSDS dump, client load distribution. |

## How the mesh is wired

* **Routing.** An `HTTPRoute` whose `parentRef` is the `helloworld` Service makes Cloud Service Mesh serve xDS for `xds:///helloworld.grpc-mesh.svc.cluster.local:50051`.
* **Bootstrap.** A `td-grpc-bootstrap` init container writes the xDS bootstrap to an in-memory volume ([ADR 0003](docs/adr/0003-explicit-bootstrap-init-container.md)). The CSM observability env vars (`CSM_MESH_ID`, `CSM_WORKLOAD_NAME`, …) follow Google's guide.
* **Identity.** Pods reach `trafficdirector.googleapis.com` as their Kubernetes service account, through Workload Identity Federation.
* **Readiness and draining.** A server is Ready only once its xDS listener is SERVING. On SIGTERM it reports NOT_SERVING, waits for the mesh to drop the endpoint, then drains in-flight RPCs. A PDB (`maxUnavailable: 1`) keeps all but one server up during node maintenance.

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

Wire the app repo's CI to this project (once). The values come from Terraform outputs; see [Delivery pipeline](#delivery-pipeline) for the deploy key:

```bash
gh variable set GCP_WIF_PROVIDER -R liranZiv27/utila-grpc-app -b "$(terraform -chdir=terraform output -raw ci_workload_identity_provider)"
```

```bash
gh variable set GCP_CI_SERVICE_ACCOUNT -R liranZiv27/utila-grpc-app -b "$(terraform -chdir=terraform output -raw ci_service_account)"
```

From then on, merging to `main` in the app repo deploys to dev. `make release APP_REPO=../utila-grpc-app` remains as a break-glass manual deploy to dev through Cloud Build.

Check that it works:

```bash
make verify
```

Open the Argo CD UI:

```bash
make argocd-ui
```

`make lint` runs locally what CI runs on every push: terraform fmt, validate and tflint, Checkov, Trivy, helm lint and kubeconform.

## Delivery pipeline

Git is the only way a change reaches the cluster, and each environment is one file:

| | dev (`grpc-mesh`) | prod (`grpc-mesh-prod`) |
|---|---|---|
| Image tag lives in | `charts/greeter/values-dev.yaml` | `charts/greeter/values-prod.yaml` |
| Who changes it | App repo CI, on every merge to `main` | A promotion pull request, merged by a person |
| Argo CD app | `greeter`, auto-sync | `greeter-prod`, auto-sync of what was merged |

1. **Merge to `main` in utila-grpc-app.** CI lints, tests (with `-race`), runs govulncheck and buf, then builds the image and scans it with Trivy.
2. **`deploy-dev` job.** Only on `main`, and only if every check passed. It signs in to Google with GitHub's OIDC token (Workload Identity Federation, `terraform/ci.tf`; no service account key exists), pushes `greeter:<sha>` with SBOM and provenance, and commits that tag to `values-dev.yaml` here.
3. **Argo CD** sees the commit and rolls dev. Readiness on the xDS serving state, plus graceful drain, keeps calls error-free during the rollout ([evidence](docs/evidence/09-graceful-drain.txt)).
4. **Promote to prod, manually.** Run the **promote-to-prod** workflow (Actions tab, or `gh workflow run promote-to-prod -R liranZiv27/utila-gitops`). It opens a PR that copies the dev tag (or a tag you name) into `values-prod.yaml`, with a link to the code diff. **Merging that PR is the production gate.** Argo CD then deploys exactly the approved tag. The same image is promoted, never rebuilt.
5. **Roll back** either environment by reverting its commit.

Credentials: GitHub holds no Google credentials, only repository variables naming the identity provider and service account. The one secret is `GITOPS_DEPLOY_KEY` in the app repo: an SSH deploy key with write access to this repository only, used to commit the dev tag. In production that would be a GitHub App token, and `main` here would be protected so that prod PRs need an approval from someone other than the author (CODEOWNERS on `values-prod.yaml`). Prod would also be a separate cluster, with its own Argo CD app pointing at it.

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
| dev and prod as namespaces of one cluster; deploy key for the tag commit | Separate prod cluster (and project); GitHub App token; protected `main` with CODEOWNERS approval on `values-prod.yaml`; Binary Authorization admitting only images built by this pipeline |
| Logs only | CSM OpenTelemetry plugin in both binaries → Cloud Monitoring per-RPC metrics, SLOs and alerts |
