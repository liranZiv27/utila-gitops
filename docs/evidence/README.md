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
| 8 | [`screenshots/`](screenshots) | Argo CD and GCP console (GKE, Cloud Service Mesh, Artifact Registry), below. |
| 9 | [`11-continuous-delivery.txt`](11-continuous-delivery.txt) | A merge to `main` in the app repo deployed itself to dev: CI pushed `a894a51` keylessly, committed the tag here, and Argo CD rolled 5 servers with 0 client errors. Prod stayed on `6bca228` until its promotion PR ([PR 1](https://github.com/liranZiv27/utila-gitops/pull/1)) was merged, then rolled to the same image with 0 client errors. |

## Screenshots

**Argo CD: `greeter` application tree.** Healthy and Synced to `main`, auto-sync on. Every resource comes from the Helm chart: the Service with its GKE NEG, the HTTPRoute (the mesh route), service accounts, NetworkPolicies, the PDB, and 5 server pods plus the client. The last sync is the Git commit that scaled the servers 3 → 5 (see `08-scale-out.txt`).

![Argo CD greeter app tree](screenshots/01-argocd-greeter-tree.png)

**GKE Workloads, namespace `grpc-mesh`.** `greeter-client` 1/1 and `greeter-server` 5/5, both OK, on the `grpc-mesh` cluster, which is registered in the project's fleet.

![GKE workloads](screenshots/02-gke-workloads.png)

**Cloud Service Mesh.** The backend service the mesh created from the HTTPRoute, on `mesh-vpc`, with its NEG backend, reported **healthy**. "0 of 1 service have routing rule map attached" and the *Configure* hint are expected here. In Gateway API mode the routing is not a URL map (the older Traffic Director model this page was built for). It is a Network Services `Mesh` plus a route resource generated from the Kubernetes `HTTPRoute`; both are listed in [`10-gcp-resources.txt`](10-gcp-resources.txt). The xDS Listener the servers received is in [`06-csds-server.json`](06-csds-server.json).

![Cloud Service Mesh](screenshots/03-cloud-service-mesh.png)

**Artifact Registry: `greeter` image.** Two immutable tags, one per app commit: `6063fef` (first deploy) and `6bca228` (the listener-address fix), each built by Cloud Build and rolled out by bumping `image.tag` in Git.

![Artifact Registry](screenshots/04-artifact-registry.png)

**GKE Service Mesh view.** Cloud Service Mesh lists `greeter-client` and `greeter-server` as mesh services. They are identified by the `service.istio.io/canonical-name` labels and `CSM_*` env vars from Google's guide. The request, error and latency columns are empty, and there is no edge between them, **because the binaries do not export CSM metrics**. For proxyless gRPC those come from the gRPC CSM OpenTelemetry plugin (`csm.EnableObservability`) plus a metrics exporter, which I listed as a next step rather than build. Traffic is proven instead by the client logs: the 20 / 20 / 20 and 10 / 10 / 10 / 10 / 10 splits in [`02-verify.txt`](02-verify.txt) and [`08-scale-out.txt`](08-scale-out.txt).

![GKE Service Mesh](screenshots/05-gke-service-mesh-topology.png)

## Notes

* The first two client calls after the very first deploy failed with `no targets to pick from`. The client started before any server was Ready, so the mesh had no healthy endpoints yet. Readiness gating did its job; nothing failed after that.
* The deploy surfaced one real bug, fixed in [utila-grpc-app@6bca228](https://github.com/liranZiv27/utila-grpc-app/commit/6bca228). With a plain `"tcp"` listener, Go reports `[::]:50051` on GKE's dual-stack nodes. The xDS server asks the mesh for the Listener named after that address, and Cloud Service Mesh only serves `0.0.0.0:<port>`, so the servers stayed NOT_SERVING (unready, so no traffic was lost). Binding `tcp4` `0.0.0.0` fixed it. The rollout went through Git and Argo CD like any release.
