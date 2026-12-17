# gRPC Load Balancing on Kubernetes: Analysis and Recommendation

**Author:** Liran Ziv · **Date:** December 2026 · **Scope:** Part 1 of the Senior DevOps home assignment, and the reasoning behind the Part 2 implementation

Numbers in brackets, like [1], point to the references at the end. Lines marked **My take** are my own conclusions.

---

## TL;DR

- Kubernetes Services balance **connections**. gRPC sends every request from a client over **one long-lived HTTP/2 connection**. The result: each client gets pinned to a single server pod, and adding pods does not spread the load.
- DNS does not help. A regular Service name resolves to one virtual IP. Even with a headless Service, the default Go gRPC client uses only the first address and rarely looks the name up again.
- The fix is to balance **per request** instead of per connection: in the client, in a proxy next to the client, or in a shared proxy.
- **My recommendation for GCP:** Google Cloud Service Mesh with **proxyless gRPC** for Go-to-Go traffic. It balances every request and adds mesh features without a sidecar, and Google runs the control plane. The main trade-offs are GCP lock-in and a smaller feature set than Envoy.
- If a fix is needed right away, or there are only a few services, Go client-side settings (headless Service + `round_robin` + `MaxConnectionAge`) are a good first step.

Part 2 of the assignment requires Cloud Service Mesh with proxyless gRPC. Here it happens to match my recommendation, but the analysis below stands on its own.

---

## 1. The problem

Throughout this document I use one example: **3 `greeter-client` pods** calling a **`greeter-server` Service with 10 pods** over gRPC, inside one GKE cluster.

Three things combine:

1. **gRPC uses one long-lived HTTP/2 connection per client.** All RPCs from that client are multiplexed over it, and the connection can stay open for hours or days.
2. **Kubernetes Services balance per connection.** kube-proxy (or its eBPF replacement, such as GKE Dataplane V2) picks a backend pod when the TCP connection is opened. After that, everything on that connection goes to the same pod.
3. **DNS gives the client nothing to balance between.**
   - A regular (ClusterIP) Service name resolves to one virtual IP, so the client sees a single address.
   - A headless Service returns all pod IPs, but the Go gRPC client defaults to `pick_first`, which uses only one of them.
   - Even with `round_robin` turned on, the gRPC DNS resolver ignores DNS TTLs. It looks the name up again only when a connection breaks or is closed, and no more than once every 30 seconds [3].

In the example, each of the 3 clients opens one connection and kube-proxy picks one pod for each. **At most 3 of the 10 server pods receive traffic**, and fewer if two clients land on the same pod.

```mermaid
flowchart LR
    c1[client-1] -- one HTTP/2 connection --> s1["server-1 (busy)"]
    c2[client-2] -- one HTTP/2 connection --> s4["server-4 (busy)"]
    c3[client-3] -- one HTTP/2 connection --> s7["server-7 (busy)"]
    idle["server-2, 3, 5, 6, 8, 9, 10 (idle)"]
```

---

## 2. Issues this causes

| # | Issue | What happens in the example | Impact |
|---|---|---|---|
| 1 | **Uneven load ("hot pods")** | 3 pods handle all the traffic; 7 are idle. | Hot pods hit their CPU limit (throttling) or memory limit (OOMKilled). Latency and errors rise while the service looks under-used overall. |
| 2 | **Scaling out does not help** | Hot pods run at ~90% CPU and idle pods at ~5%, so the HPA sees an average of ~30% ((3 × 90 + 7 × 5) / 10) and does not scale. If replicas are added anyway, they get no traffic, because existing connections never move. | Autoscaling stops working, and we pay for replicas that take no load. Teams over-provision to compensate. |
| 3 | **Deployments and scale-down** | During a rolling update, old pods close their connections and all clients reconnect at the same time, crowding onto the first new pods that become Ready. RPCs that are in flight on a closing connection can fail unless the server shuts down gracefully. | Error and latency spikes on every deploy. The imbalance created during a deploy stays until the next one. |
| 4 | **A slow or unhealthy pod keeps its traffic** | A pod on a noisy node, or in a long GC pause, stays pinned to its client. Nothing moves the traffic away. | One bad pod degrades a third of all requests. In Buoyant's 2026 benchmark, a connection pinned to a pod with 200 ms of added delay had a p99 of about 203 ms [7]. |

**In short:**

- **Reliability:** latency and errors depend on which pod a client happened to land on, and every deploy causes a spike.
- **Scaling:** capacity cannot be added by adding pods, so the HPA and capacity planning based on averages both give wrong answers.

---

## 3. Why HTTP/1.1 does not have this problem

HTTP/1.1 carries only one request at a time on a connection. To send requests in parallel, clients keep a pool of connections, and those connections are regularly closed and reopened (idle timeouts, keep-alive limits, `Connection: close`). Every new connection is a new balancing decision for kube-proxy, so across many connections the load evens out [1].

HTTP/2 removed the need for many connections. That is exactly what makes it efficient, and exactly what breaks connection-level balancing. This is not specific to gRPC: any HTTP/2 traffic between pods has the same issue.

---

## 4. Solutions compared

Every solution does the same thing in principle: it moves the balancing decision from **per connection** to **per request** [1][2]. They differ in **where** that decision is made.

### 4.1 The options

**Go client-side changes (no mesh).** Make the Service headless, turn on `round_robin` in the client, and set `MaxConnectionAge` on the server so connections are closed every few minutes and clients look DNS up again [16]. Datadog uses this pattern at scale [4]. It is cheap and adds no proxy. On the other hand, the pod list can be minutes old, every service has to be configured correctly, and there is no mTLS, retries or traffic splitting.

**Linkerd.** A lightweight sidecar proxy (written in Rust) in every pod. It balances every request automatically and prefers faster pods, with no configuration [5]. Since 2024, stable builds are distributed through Buoyant Enterprise for Linkerd, which is free for companies under 50 employees and paid above that. The code itself is still Apache 2.0 [6]. The cost is a sidecar in every pod and a control plane to operate.

**Envoy.** The most capable L7 proxy: many balancing algorithms, automatic removal of failing pods, retries and zone-aware routing. It needs a control plane to configure it. It is usually deployed as a sidecar through Istio, which gives the most flexibility and the highest operational effort. It can also run as a shared proxy in front of a service: fewer proxies, but an extra network hop and one more component to scale.

**Istio ambient mode.** Istio without sidecars. A shared proxy on each node handles encryption and connection-level traffic, and an optional shared L7 proxy (a "waypoint") handles request-level work [8]. For gRPC balancing the waypoint is required; without it, connections are still pinned [7].

**Cilium (GKE Dataplane V2 is based on it).** By default, Cilium replaces kube-proxy with eBPF but still balances per connection, so gRPC stays pinned. Per-request balancing requires turning on its per-node Envoy and adding extra configuration [7].

**Managed service meshes.**

- **Google Cloud Service Mesh (CSM).** In 2024 Google merged Traffic Director and Anthos Service Mesh into one product [9]. Google runs the control plane, and it supports both Envoy sidecars and proxyless gRPC [9][10]. Standalone pricing is per mesh client, about $0.50 per pod per month [12].
- **AWS App Mesh.** Discontinued on 30 September 2026 [13], so it is no longer an option.

**Other: GKE internal Application Load Balancer.** Through the Gateway API, GKE can put a Google-managed L7 load balancer in front of the gRPC service, using HTTP/2 to the pods. It balances every request with no code changes. However, every internal call takes an extra network hop through the load balancer and is billed per GB processed. It suits traffic coming into the cluster better than service-to-service calls.

### 4.2 Comparison

| Option | Where the per-request decision is made | Code changes | Extra proxy in the request path | Ops effort | mTLS / retries / traffic split | Main drawback |
|---|---|---|---|---|---|---|
| Go client-side settings | gRPC client | Small (config) | No | Low | No | Pod list can be minutes old; every service must get it right |
| Linkerd | Sidecar in every pod | None | Yes (2 per call) | Medium | Yes | Sidecar in every pod; stable builds are paid above 50 employees |
| Istio + Envoy sidecars | Sidecar in every pod | None | Yes (2 per call) | High | Yes (most features) | Heaviest sidecar; Istio is complex to run |
| Istio ambient | Shared L7 proxy (waypoint) | None | Yes (node + waypoint) | Medium–High | Yes (with waypoint) | gRPC is still pinned unless a waypoint is used |
| Cilium / Dataplane V2 | Per-node Envoy (opt-in) | None | Yes (node Envoy) | High | Partial | Per connection by default |
| GKE internal App LB | Google-managed proxy | Target address only | Yes (network hop) | Low | Partial | Extra hop and per-GB cost on every call |
| CSM + Envoy sidecars | Sidecar in every pod | None | Yes (2 per call) | Low (managed) | Yes | Sidecar cost; GCP lock-in |
| **CSM proxyless gRPC** | **gRPC client** | **Small** | **No** | **Low (managed)** | **Yes (subset)** | **gRPC only; fewer features than Envoy; GCP lock-in** |

**My take:** the real question is not "which mesh" but "where should the per-request decision live". It can live in the client (no extra proxy, but it needs code changes) or in a proxy (no code changes, but extra resources and an extra step on every call). For a codebase that is all Go and all gRPC, putting it in the client is the better trade.

---

## 5. Recommendation for GCP

**Decision:** Use **Cloud Service Mesh with proxyless gRPC** for service-to-service gRPC between our Go services. If non-gRPC services ever need mesh features, add them to the same mesh with CSM-managed Envoy sidecars.

**Why**

1. **It fixes the root cause.** The control plane pushes the live list of pods to every gRPC client, and the client picks a pod for each request. There is no DNS caching and no waiting for a connection to break. Pods that fail health checks are removed centrally [10].
2. **No sidecar.** There is no extra proxy in the request path, no proxy CPU and memory in every pod, and no sidecar start-up ordering or upgrade problems.
3. **Google runs the control plane.** There is nothing for us to install, upgrade or scale, unlike Istio or Linkerd. GKE publishes the pod list to it automatically.
4. **It fits a Go codebase.** The Go gRPC library supports it directly (the current GKE setup needs gRPC-Go 1.68 or later [11]). The change is small and the same in every service: one import, an `xds:///` target, and a bootstrap file.
5. **Low cost.** About $0.50 per pod per month [12], on the GCP stack we already run.

**What I gave up**

- **Lock-in to Google's control plane.** The mitigation is that the protocol between the client and the control plane (xDS) is an open standard [17], so the same Go code also works with Istio's proxyless mode or a self-hosted control plane [15].
- **Fewer features than Envoy.** gRPC supports a subset of what Envoy does [14], and CSM proxyless supports only **round robin** and **ring hash** balancing [18]. Unknown fields in the xDS configuration are ignored, but **an unsupported value in a field the client reads makes it reject the entire update** [18]. Every traffic policy we rely on has to be tested against the gRPC version we run, and the library has to be upgraded before a new mesh feature is turned on.
- **A code change in every service,** plus a bootstrap file at pod start-up. The file is generated by an init container, or injected automatically when the namespace is labeled [11].
- **Not latency-aware by default.** It rotates requests evenly and removes failing pods, but it does not steer away from slow pods the way Linkerd's latency-aware balancing does.
- **No proxy-level metrics.** Request metrics have to come from the gRPC library's built-in OpenTelemetry support inside the app.
- **gRPC only.** Plain HTTP services still need a sidecar or another solution.
- **Smaller limits worth knowing.** Some routing settings are not supported (for example `timeout`, replaced by `maxStreamDuration`, and `perTryTimeout`), and configuration changes can take up to about a minute to reach clients [18].

**When I would choose differently**

- **A fix is needed this week, or there are only a few services:** Go client-side settings. This is also a sensible first step before adopting a mesh.
- **Many languages, or code changes are not possible:** CSM with Envoy sidecars (same managed control plane), or Linkerd.
- **Multi-cloud or on-prem is a hard requirement:** Istio or Linkerd, which run anywhere.

**Why not the alternatives (on GCP)**

- **Linkerd:** excellent balancing, but it brings a sidecar in every pod, a control plane we operate, and a paid license for stable builds above 50 employees, while GCP already offers a managed control plane.
- **Istio, self-managed:** the most features, but the highest operational effort. CSM offers the same Istio APIs with a Google-managed control plane.
- **Istio ambient / Cilium:** no sidecars, but gRPC balancing needs an extra shared L7 proxy that we would have to run and scale.
- **GKE internal Application Load Balancer:** the simplest option, but it adds a network hop and a per-GB cost to every service-to-service call.

---

## 6. Avoiding sidecars in a Go service mesh

There are three ways to avoid sidecars. Only the first gives mesh features with no proxy at all.

**1. Proxyless gRPC (recommended).** The Go gRPC library talks to the mesh control plane directly over xDS and does the balancing itself [17][19]. Client side:

```go
import (
    "google.golang.org/grpc"
    "google.golang.org/grpc/credentials/insecure"
    _ "google.golang.org/grpc/xds" // registers the xds:/// resolver and balancers
)

conn, err := grpc.NewClient(
    "xds:///greeter-server.demo.svc.cluster.local:50051",
    grpc.WithTransportCredentials(insecure.NewCredentials()),
)
```

The library finds the control plane through a bootstrap file whose path is in the `GRPC_XDS_BOOTSTRAP` environment variable. On GKE, an init container generates it, or GKE injects it automatically [11]. Load balancing is a client-side feature. On the server, `xds.NewGRPCServer` [19][20] is what enables server-side features such as mTLS and authorization. It also reports whether the server has received its configuration from the control plane (its "serving mode"), and in Part 2 I use that to drive the pod's readiness. The same code works with CSM, with Istio's proxyless mode [15], or with a self-hosted control plane.

**2. Client-side balancing without a mesh.** Not a mesh, but also no sidecar:

```go
// client: headless Service + round_robin
conn, err := grpc.NewClient(
    "dns:///greeter-server-headless.demo.svc.cluster.local:50051",
    grpc.WithTransportCredentials(insecure.NewCredentials()),
    grpc.WithDefaultServiceConfig(`{"loadBalancingConfig":[{"round_robin":{}}]}`),
)

// server: close connections every few minutes so clients look DNS up again
srv := grpc.NewServer(grpc.KeepaliveParams(keepalive.ServerParameters{
    MaxConnectionAge:      5 * time.Minute,
    MaxConnectionAgeGrace: 30 * time.Second,
}))
```

**3. Node-level proxies (Istio ambient, Cilium).** No sidecar and no code changes, but there is still a proxy in the path, and gRPC balancing needs a shared L7 proxy [7][8].

**My take:** for a Go-only gRPC codebase, option 1 is the only one that removes the proxy entirely while keeping mesh features. Option 2 is a good stop-gap, and option 3 makes sense when code changes are not possible.

---

## 7. How Part 2 applies this

Part 2 builds a small version of the recommended setup: a `helloworld` Service in the `grpc-mesh` namespace, backed by 3 `greeter-server` replicas, called by a `greeter-client` over `xds:///helloworld.grpc-mesh.svc.cluster.local:50051`. These are the main choices and why I made them.

| Choice | Why |
|---|---|
| **CSM in Gateway API mode:** an `HTTPRoute` whose parent is the `helloworld` Service | This is Google's current, Kubernetes-native way to configure the mesh on GKE [11]. It is plain YAML in Git, so Argo CD manages it like everything else, with no hand-built backend services or URL maps. The Service is used only for discovery; clients never resolve it through kube-dns. |
| **Bootstrap file from the `td-grpc-bootstrap` init container**, not the automatic injector | The bootstrap step is explicit, pinned to a version (`0.19.0`) and reviewable in Git. It writes to an in-memory volume. Google's own guide notes that the automatic injector makes pod start-up depend on Google's infrastructure [11]. |
| **Workload Identity, scoped to the namespace**, with `roles/trafficdirector.client` | Each workload's Kubernetes service account can read mesh configuration and nothing else. No service-account keys and no broad node-level permissions. |
| **Readiness tied to the xDS serving mode** | A server pod reports Ready only after its xDS listener is serving, checked through gRPC health on a separate admin port (8080). Clients are never sent to a pod that has not received its configuration yet. The server binds `0.0.0.0:50051` (IPv4) because the xDS server asks the mesh for a listener named after its bound address, and Cloud Service Mesh serves `0.0.0.0:<port>`. |
| **Graceful drain + `MaxConnectionAge`** | On SIGTERM the server first flips its health to `NOT_SERVING` and keeps serving for a 5s drain delay while the mesh removes the endpoint. Then `GracefulStop` finishes the RPCs in flight, with a 20s hard-stop budget inside a 35s termination grace period. This removes the deploy-time errors from issue 3. `MaxConnectionAge` (5 min) recycles connections periodically, as a safety net if an xDS update is delayed. A PodDisruptionBudget keeps at least 2 of 3 servers up during node maintenance. |
| **3 replicas spread across nodes** | Enough to show per-request balancing in the client logs, and losing one node does not take the service down. |

---

## 8. Risks and mitigations

| Risk | Mitigation |
|---|---|
| The control plane is unreachable | Running clients keep using the last configuration they received. New pods cannot start serving until it is reachable, which readiness makes visible. Alert on xDS connection errors. |
| An unsupported mesh setting is rejected by clients | Pin gRPC-Go, check the xDS feature list [14] before enabling a feature, and roll out mesh changes to a test namespace first. |
| GCP lock-in | xDS is an open standard [17]; the same binaries work with Istio's proxyless mode or a self-hosted control plane [15]. |
| Round robin does not avoid slow pods | Watch per-pod latency from the gRPC OpenTelemetry metrics. If this becomes a real problem on a critical path, use Linkerd or Envoy for that path. |
| Non-gRPC traffic is not covered | Add CSM-managed Envoy sidecars, or a GKE Gateway at the edge, for those services. |

---

## 9. References

**Problem and background**

1. Kubernetes blog, *gRPC Load Balancing on Kubernetes without Tears* (2018). https://kubernetes.io/blog/2018/11/07/grpc-load-balancing-on-kubernetes-without-tears/ Why connection-level balancing breaks for HTTP/2 but works for HTTP/1.1.
2. gRPC blog, *gRPC Load Balancing*. https://grpc.io/blog/loadbalancing/ The official overview of proxy vs. client-side balancing.
3. gRPC-Go source docs, DNS resolver. https://pkg.go.dev/google.golang.org/grpc/internal/resolver/dns The 30-second minimum interval between DNS lookups.
4. Datadog, *Lessons learned from running a large gRPC mesh at Datadog*. https://www.datadoghq.com/blog/grpc-at-datadog/ Headless Services + `round_robin` + `MAX_CONNECTION_AGE` in production.

**Solutions**

5. Linkerd docs, *Load Balancing*. https://linkerd.io/2/features/load-balancing/ Per-request, latency-aware balancing with no configuration.
6. Buoyant, *How Linkerd Licensing Actually Works* (June 2026). https://www.buoyant.io/articles/how-linkerd-licensing-actually-works-apache-2-0-edge-releases-and-what-bel-pays-for Stable builds through Buoyant Enterprise for Linkerd; free under 50 employees.
7. Buoyant, *Benchmarking gRPC load balancing on Kubernetes: Linkerd vs Istio vs Cilium* (July 2026). https://buoyant.io/blog/benchmarking-grpc-load-balancing-on-kubernetes-linkerd-vs-istio-vs-cilium Connection pinning in practice, the ambient waypoint requirement and Cilium's defaults. *Buoyant makes Linkerd, so I use this source for how each option behaves, not to rank them.*
8. Istio docs, *Ambient mode overview*. https://istio.io/latest/docs/ambient/overview/ A per-node L4 proxy plus an optional L7 proxy.
9. Google Cloud blog, *Introducing Cloud Service Mesh* (2024). https://cloud.google.com/blog/products/networking/introducing-cloud-service-mesh Traffic Director and Anthos Service Mesh merged; proxyless gRPC support.
10. Google Cloud docs, *Cloud Service Mesh with proxyless gRPC services overview*. https://docs.cloud.google.com/service-mesh/docs/proxyless-overview How proxyless gRPC clients get endpoints, balancing and health checks from CSM.
11. Google Cloud docs, *Set up a proxyless gRPC service mesh on GKE* (updated 15 Dec 2026). https://docs.cloud.google.com/service-mesh/docs/gateway/proxyless-grpc-mesh The current setup, gRPC version requirements and automatic bootstrap injection.
12. Google Cloud, *Cloud Service Mesh pricing*. https://cloud.google.com/service-mesh/pricing Per-client pricing, including proxyless gRPC instances.
13. AWS blog, *Migrating from AWS App Mesh to Amazon ECS Service Connect*. https://aws.amazon.com/blogs/containers/migrating-from-aws-app-mesh-to-amazon-ecs-service-connect/ App Mesh discontinued on 30 September 2026.
14. gRPC docs, *xDS Features in gRPC*. https://grpc.github.io/grpc/core/md_doc_grpc_xds_features.html Which mesh features each gRPC language supports.
15. Istio blog, *gRPC Proxyless Service Mesh*. https://istio.io/latest/blog/2021/proxyless-grpc/ The same Go xDS code works with Istio as the control plane.

**gRPC design proposals and API**

16. gRFC A9, *Server-side Connection Management* (`MaxConnectionAge`). https://github.com/grpc/proposal/blob/master/A9-server-side-conn-mgt.md
17. gRFC A27, *xDS-Based Global Load Balancing*. https://github.com/grpc/proposal/blob/master/A27-xds-global-load-balancing.md How a gRPC client becomes an xDS client.
18. Google Cloud docs, *Proxyless gRPC limitations*. https://docs.cloud.google.com/service-mesh/docs/service-routing/limitations-proxyless Supported balancing policies, unsupported settings, and rejection of configuration with unsupported values.
19. gRPC-Go, `xds` package. https://pkg.go.dev/google.golang.org/grpc/xds `xds.NewGRPCServer` and the serving-mode callback.
20. gRFC A36, *xDS-Enabled Servers*. https://github.com/grpc/proposal/blob/master/A36-xds-for-servers.md How servers get their listener configuration and serving mode.
