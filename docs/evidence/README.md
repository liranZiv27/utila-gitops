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
| 8 | `screenshots/` | Argo CD UI and GCP console (Cloud Service Mesh, GKE workloads). |

## Notes

* The first two client calls after the very first deploy failed with `no targets to pick from`. The client started before any server was Ready, so the mesh had no healthy endpoints yet. Readiness gating did its job; nothing failed after that.
* The deploy surfaced one real bug, fixed in [utila-grpc-app@6bca228](https://github.com/liranZiv27/utila-grpc-app/commit/6bca228). With a plain `"tcp"` listener, Go reports `[::]:50051` on GKE's dual-stack nodes. The xDS server asks the mesh for the Listener named after that address, and Cloud Service Mesh only serves `0.0.0.0:<port>`, so the servers stayed NOT_SERVING (unready, so no traffic was lost). Binding `tcp4` `0.0.0.0` fixed it. The rollout went through Git and Argo CD like any release.
