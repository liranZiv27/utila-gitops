# Evidence

Captured from the live environment (project `imposing-woods-196210`, cluster `grpc-mesh`, us-central1-a) on 2026-12-17.

| # | File | Shows |
|---|---|---|
| 1 | [`01-terraform-apply.txt`](01-terraform-apply.txt) | `terraform apply` from an empty project: 30 resources, first pass, no errors. |
| 2 | [`02-verify.txt`](02-verify.txt) | `make verify`: both Argo CD apps Synced/Healthy at the Git revision, server pods Ready, mesh `CONFIG_API_GATEWAY` with the managed control plane ACTIVE, server log `xDS serving mode changed … SERVING` on `0.0.0.0:50051`, and the last 60 client calls split **20 / 20 / 20** across the 3 server pods. |
| 3 | [`06-csds-server.json`](06-csds-server.json) | CSDS dump from a server pod: the Listener `grpc/server?xds.resource.listening_address=0.0.0.0:50051` that Cloud Service Mesh pushed, **ACKED**. |
| 4 | [`07-admin-services.txt`](07-admin-services.txt) | Services on the plaintext admin port (CSDS, channelz, health, reflection). |
| 5 | [`08-scale-out.txt`](08-scale-out.txt) | Servers scaled 3 → 5 **through a Git commit**. Within ~90s the same client channel (no restart) splits calls **10 / 10 / 10 / 10 / 10** across all five pods, with **0 errors**. This is the scale-out case that breaks with DNS + kube-proxy (write-up, issue 2). |
| 6 | [`09-graceful-drain.txt`](09-graceful-drain.txt) | A server pod deleted mid-traffic: the client keeps going with **0 errors**, and the replacement pod gets traffic as soon as it is Ready. |
| 7 | [`10-gcp-resources.txt`](10-gcp-resources.txt) | What the mesh built in GCP from the HTTPRoute: the CSM `Mesh` and route, an `INTERNAL_SELF_MANAGED` backend service on the GKE NEG (5 endpoints), the fleet membership, cluster settings (Dataplane V2, private nodes, authorized networks, Workload Identity), both image tags, and the namespace-scoped `trafficdirector.client` binding. |
| 8 | [`screenshots/`](screenshots) | Argo CD and GCP console, below. |

## Screenshots

**Argo CD: `greeter` application tree.** Healthy and Synced to `main`, auto-sync on. Every resource comes from the Helm chart: the Service with its GKE NEG, the HTTPRoute (the mesh route), service accounts, NetworkPolicies, the PDB, and 5 server pods plus the client. The last sync is the Git commit that scaled the servers 3 → 5 (see `08-scale-out.txt`).

![Argo CD greeter app tree](screenshots/01-argocd-greeter-tree.png)

**GKE Workloads, namespace `grpc-mesh`.** `greeter-client` 1/1 and `greeter-server` 5/5, both OK, on the `grpc-mesh` cluster, which is registered in the project's fleet.

![GKE workloads](screenshots/02-gke-workloads.png)

**Cloud Service Mesh.** The backend service the mesh created from the HTTPRoute, on `mesh-vpc`, with its NEG backend, reported **healthy**. "0 of 1 service have routing rule map attached" and the *Configure* hint are expected here. In Gateway API mode the routing is not a URL map (the older Traffic Director model this page was built for). It is a Network Services `Mesh` plus a route resource generated from the Kubernetes `HTTPRoute`; both are listed in [`10-gcp-resources.txt`](10-gcp-resources.txt). The xDS Listener the servers received is in [`06-csds-server.json`](06-csds-server.json).

![Cloud Service Mesh](screenshots/03-cloud-service-mesh.png)

**Artifact Registry.** The `grpc-mesh` Docker repository (us-central1) created by Terraform. The image tags (`6063fef`, `6bca228`, one per app commit) are listed in [`10-gcp-resources.txt`](10-gcp-resources.txt).

![Artifact Registry](screenshots/04-artifact-registry.png)

## Notes

* The first two client calls after the very first deploy failed with `no targets to pick from`. The client started before any server was Ready, so the mesh had no healthy endpoints yet. Readiness gating did its job; nothing failed after that.
* The deploy surfaced one real bug, fixed in [utila-grpc-app@6bca228](https://github.com/liranZiv27/utila-grpc-app/commit/6bca228). With a plain `"tcp"` listener, Go reports `[::]:50051` on GKE's dual-stack nodes. The xDS server asks the mesh for the Listener named after that address, and Cloud Service Mesh only serves `0.0.0.0:<port>`, so the servers stayed NOT_SERVING (unready, so no traffic was lost). Binding `tcp4` `0.0.0.0` fixed it. The rollout went through Git and Argo CD like any release.
