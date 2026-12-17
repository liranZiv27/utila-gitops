# gRPC Load Balancing on Kubernetes: Analysis and Recommendation

**Author:** Liran Ziv · **Date:** December 2026 · **Scope:** Part 1 of the Senior DevOps home assignment, and the reasoning behind Part 2

References are in brackets, like [1]. **My take** marks my own conclusions.

---

## TL;DR

- Kubernetes Services balance connections, and gRPC sends all of a client's requests over one long-lived HTTP/2 connection. Each client gets pinned to one pod, and adding pods doesn't spread the load.
- DNS doesn't help. A regular Service resolves to one virtual IP, and with a headless Service the Go client uses only the first address and rarely re-resolves.
- The fix is to balance per request, in the client, in a proxy beside it, or in a shared proxy.
- **Recommendation for GCP:** Cloud Service Mesh (CSM) with proxyless gRPC for Go-to-Go traffic. It balances per request and adds mesh features without a sidecar, and Google runs the control plane. The trade-offs are GCP lock-in and fewer features than Envoy.

Part 2 requires CSM proxyless gRPC. It happens to match my recommendation, but the analysis stands on its own.

---

## 1. The problem

Running example: 3 `greeter-client` pods calling a `greeter-server` Service with 10 pods in one GKE cluster.

1. **One long-lived HTTP/2 connection per client.** All RPCs are multiplexed over it, and it can stay open for days.
2. **Services balance per connection.** kube-proxy (or eBPF, as in GKE Dataplane V2) picks a pod when the TCP connection opens; everything after that goes to the same pod.
3. **DNS gives the client nothing to balance between.**
   - A ClusterIP name resolves to one virtual IP.
   - A headless Service returns all pod IPs, but Go defaults to `pick_first`, which uses one.
   - Even with `round_robin`, the DNS resolver ignores TTLs. It re-resolves only when a connection breaks or closes, at most every 30 seconds [3].

So at most 3 of the 10 pods get traffic, and fewer if two clients land on the same pod.

```mermaid
flowchart LR
    c1[client-1] -- one HTTP/2 connection --> s1["server-1 (busy)"]
    c2[client-2] -- one HTTP/2 connection --> s4["server-4 (busy)"]
    c3[client-3] -- one HTTP/2 connection --> s7["server-7 (busy)"]
    idle["server-2, 3, 5, 6, 8, 9, 10 (idle)"]
```

---

## 2. Issues this causes

| # | Issue | In the example | Impact |
|---|---|---|---|
| 1 | **Hot pods** | 3 pods take all traffic and 7 sit idle. | CPU throttling or OOMKills on hot pods while the service looks under-used. |
| 2 | **Scaling out doesn't help** | Hot pods at ~90% CPU, idle at ~5%: the HPA sees ~30% ((3 × 90 + 7 × 5) / 10) and doesn't scale. Added replicas get no traffic anyway. | Autoscaling stops working; we pay for idle replicas and over-provision. |
| 3 | **Deploys and scale-down** | In a rolling update, all clients reconnect at once onto the first Ready pods. In-flight RPCs on closing connections fail without graceful shutdown. | Error and latency spikes on every deploy; the new imbalance lasts until the next one. |
| 4 | **Slow pods keep their traffic** | A pod on a noisy node or in a long GC pause stays pinned to its client. | One bad pod degrades a third of requests. In Buoyant's benchmark, a connection pinned to a pod with 200 ms added delay had p99 ≈ 203 ms [7]. |

---

## 3. Why HTTP/1.1 doesn't have this problem

HTTP/1.1 carries one request at a time per connection, so clients keep pools of connections that are constantly closed and reopened (idle timeouts, keep-alive limits, `Connection: close`). Each new connection is a new kube-proxy decision, so load evens out [1].

HTTP/2 removed the need for many connections. That makes it efficient, and it also breaks connection-level balancing for any HTTP/2 traffic between pods, gRPC or not.

---

## 4. Solutions compared

Every option moves the decision from per connection to per request [1][2]. They differ in where that decision is made.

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

**What the table doesn't show**

- **Linkerd:** a Rust sidecar that balances every request and prefers faster pods, with no configuration [5]. Since 2024, stable builds come through Buoyant Enterprise for Linkerd, which is free under 50 employees. The code is still Apache 2.0 [6].
- **Envoy:** the most capable L7 proxy, with many balancing algorithms, removal of failing pods, retries and zone-aware routing. It usually runs as a sidecar through Istio. As a shared proxy it adds a hop and one more component to scale.
- **Istio ambient:** a per-node L4 proxy plus an optional L7 proxy called a waypoint [8]. Without the waypoint, gRPC stays pinned [7].
- **Cilium (basis of GKE Dataplane V2):** it replaces kube-proxy with eBPF but still balances per connection by default. Per-request balancing needs its per-node Envoy plus extra configuration [7].
- **Cloud Service Mesh:** Google merged Traffic Director and Anthos Service Mesh into CSM in 2024 [9]. It supports Envoy sidecars and proxyless gRPC [9][10] and offers the Istio APIs with a managed control plane.
- **GKE internal Application Load Balancer:** configured through the Gateway API, it balances per request with no code changes, but every internal call pays a hop and a per-GB cost. It suits ingress better than service-to-service calls.
- **AWS App Mesh:** discontinued 30 September 2026 [13].

**My take:** I chose based on where the per-request decision should live. In the client there's no proxy but code has to change; in a proxy the code stays the same but every call pays extra resources and a hop. For an all-Go, all-gRPC codebase, I'd put it in the client.

---

## 5. Recommendation for GCP

**Decision:** CSM with proxyless gRPC for Go service-to-service traffic. If non-gRPC services need mesh features later, add them to the same mesh with CSM-managed Envoy sidecars.

**Why**

1. **Fixes the root cause.** The control plane pushes the live pod list to every client, which picks a pod per request. Nothing waits on DNS caches or broken connections, and CSM removes unhealthy pods centrally [10].
2. **No sidecar.** There's no extra hop, no proxy CPU and memory in every pod, and no sidecar start-up ordering or upgrade problems.
3. **Google runs the control plane.** Nothing to install, upgrade or scale, unlike Istio or Linkerd. GKE publishes the pod list automatically.
4. **Fits Go.** gRPC-Go supports it directly (the current GKE setup needs 1.68+ [11]). Every service gets the same small change: one import, an `xds:///` target and a bootstrap file.
5. **Low cost.** About $0.50 per pod per month [12], on our existing stack.

**Against the alternatives.** Linkerd and self-managed Istio fix balancing but add a sidecar to every pod and a control plane we'd run. Istio ambient and Cilium need a shared L7 proxy for gRPC. The internal Application Load Balancer adds a hop and a per-GB cost to every call. CSM proxyless avoids all three.

**When I'd choose differently**

- **Fix needed this week, or few services:** Go client-side settings, which are also a sensible step before a mesh.
- **Many languages, or no code changes possible:** CSM with Envoy sidecars, or Linkerd.
- **Multi-cloud or on-prem required:** Istio or Linkerd.

Trade-offs and how I mitigate them are in section 8.

---

## 6. Avoiding sidecars in a Go service mesh

There are three ways. Only the first gives mesh features with no proxy at all.

**1. Proxyless gRPC (recommended).** gRPC-Go talks xDS to the control plane and balances itself [17][19]:

```go
import (
    "google.golang.org/grpc"
    "google.golang.org/grpc/credentials/insecure"
    xdscreds "google.golang.org/grpc/credentials/xds"
    _ "google.golang.org/grpc/xds" // registers the xds:/// resolver and balancers
)

// Security comes from the mesh: mTLS if CSM pushes a policy, plaintext otherwise.
creds, err := xdscreds.NewClientCredentials(xdscreds.ClientOptions{
    FallbackCreds: insecure.NewCredentials(),
})
conn, err := grpc.NewClient(
    "xds:///greeter-server.demo.svc.cluster.local:50051",
    grpc.WithTransportCredentials(creds),
)
```

The bootstrap file (path in `GRPC_XDS_BOOTSTRAP`) tells the library where the control plane is. On GKE an init container generates it, or GKE injects it [11]. Balancing is client-side. On the server, `xds.NewGRPCServer` with `xdscreds.NewServerCredentials` [19][20] enables mTLS and authorization and reports its "serving mode" (whether it has received its configuration), which Part 2 uses for readiness. The same code works with CSM, Istio proxyless [15] or a self-hosted control plane.

**2. Client-side balancing without a mesh.** Not a mesh, but also no sidecar. The server's `MaxConnectionAge` closes connections so clients reconnect and re-resolve DNS [16]. Datadog runs this at scale [4]:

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

Plaintext keeps this example short. Without a mesh, production needs TLS with certificates we manage ourselves.

**3. Node-level proxies (Istio ambient, Cilium).** No sidecar or code changes, but gRPC still needs a shared L7 proxy (see section 4) [7][8].

---

## 7. How Part 2 applies this

A `helloworld` Service in namespace `grpc-mesh`, 3 `greeter-server` replicas, and a `greeter-client` dialing `xds:///helloworld.grpc-mesh.svc.cluster.local:50051`.

| Choice | Why |
|---|---|
| **CSM Gateway API mode:** `HTTPRoute` with the `helloworld` Service as parent | This is Google's current Kubernetes-native setup [11]. It's plain YAML in Git, managed by Argo CD, with no hand-built backend services or URL maps. The Service is only for discovery; clients never resolve it via kube-dns. |
| **`td-grpc-bootstrap` init container** (not the injector) | The bootstrap step is explicit, pinned (`0.19.0`) and reviewable in Git, and it writes to an in-memory volume. Google notes the injector makes pod start-up depend on Google's infrastructure [11]. |
| **Namespace-scoped Workload Identity**, `roles/trafficdirector.client` | Each Kubernetes service account can read mesh config and nothing else, with no keys and no broad node permissions. |
| **Readiness tied to xDS serving mode** | A server is Ready only once its xDS listener is serving, checked by gRPC health on admin port 8080, so clients never reach an unconfigured pod. It binds `0.0.0.0:50051` (IPv4) because the xDS server requests a listener named after its bound address, and CSM serves `0.0.0.0:<port>`. |
| **Graceful drain + `MaxConnectionAge`** | On SIGTERM, health flips to `NOT_SERVING` and serving continues for a 5 s drain while the mesh removes the endpoint, then `GracefulStop` finishes in-flight RPCs (20 s hard-stop budget, 35 s termination grace period). This fixes issue 3. `MaxConnectionAge` (5 min) recycles connections as a safety net if xDS updates lag. A PodDisruptionBudget keeps 2 of 3 servers up during node maintenance. |
| **3 replicas spread across nodes** | Three replicas show per-request balancing in the client logs, and losing one node doesn't take the service down. |

---

## 8. Trade-offs and mitigations

| Trade-off | Detail | Mitigation |
|---|---|---|
| GCP lock-in | Google runs the control plane. | xDS is an open standard [17]; the same Go code works with Istio proxyless or a self-hosted control plane [15]. |
| Fewer features than Envoy | gRPC supports a subset of Envoy [14]; CSM proxyless supports only round robin and ring hash; no `timeout` (use `maxStreamDuration`) or `perTryTimeout`; changes take ~1 minute to reach clients [18]. | Design policies within that subset. |
| Unsupported settings are rejected | Unknown fields are ignored, but an unsupported value in a field the client reads makes it reject the whole update [18]. | Pin gRPC-Go, check the xDS feature list [14], upgrade the library before enabling new features, and roll mesh changes to a test namespace first. |
| Not latency-aware | It rotates evenly and removes failing pods, but doesn't steer away from slow pods the way Linkerd does. | Watch per-pod latency in gRPC OpenTelemetry metrics; use Linkerd or Envoy on critical paths if needed. |
| Control plane dependency | New pods need xDS to become Ready. | Clients keep the last configuration; readiness makes start-up failures visible; alert on xDS connection errors. |
| No proxy-level metrics | No sidecar to emit them. | Use gRPC's built-in OpenTelemetry support. |
| gRPC only | Plain HTTP isn't covered. | Use CSM-managed Envoy sidecars, or a GKE Gateway at the edge. |

---

## 9. References

**Problem and background**

1. Kubernetes blog, *gRPC Load Balancing on Kubernetes without Tears* (2018). https://kubernetes.io/blog/2018/11/07/grpc-load-balancing-on-kubernetes-without-tears/ Why connection-level balancing breaks for HTTP/2 but works for HTTP/1.1.
2. gRPC blog, *gRPC Load Balancing*. https://grpc.io/blog/loadbalancing/ Proxy vs. client-side balancing.
3. gRPC-Go DNS resolver. https://pkg.go.dev/google.golang.org/grpc/internal/resolver/dns The 30-second minimum between lookups.
4. Datadog, *Lessons learned from running a large gRPC mesh at Datadog*. https://www.datadoghq.com/blog/grpc-at-datadog/ Headless Services + `round_robin` + `MAX_CONNECTION_AGE` in production.

**Solutions**

5. Linkerd docs, *Load Balancing*. https://linkerd.io/2/features/load-balancing/ Per-request, latency-aware balancing.
6. Buoyant, *How Linkerd Licensing Actually Works* (June 2026). https://www.buoyant.io/articles/how-linkerd-licensing-actually-works-apache-2-0-edge-releases-and-what-bel-pays-for Stable builds via Buoyant Enterprise; free under 50 employees.
7. Buoyant, *Benchmarking gRPC load balancing on Kubernetes: Linkerd vs Istio vs Cilium* (July 2026). https://buoyant.io/blog/benchmarking-grpc-load-balancing-on-kubernetes-linkerd-vs-istio-vs-cilium Pinning in practice, the ambient waypoint requirement, Cilium defaults. *Buoyant makes Linkerd, so I use it for how options behave, not to rank them.*
8. Istio docs, *Ambient mode overview*. https://istio.io/latest/docs/ambient/overview/ Per-node L4 proxy plus optional L7 proxy.
9. Google Cloud blog, *Introducing Cloud Service Mesh* (2024). https://cloud.google.com/blog/products/networking/introducing-cloud-service-mesh Traffic Director and Anthos Service Mesh merged.
10. Google Cloud docs, *Cloud Service Mesh with proxyless gRPC services overview*. https://docs.cloud.google.com/service-mesh/docs/proxyless-overview Endpoints, balancing and health checks for proxyless clients.
11. Google Cloud docs, *Set up a proxyless gRPC service mesh on GKE* (updated 15 Dec 2026). https://docs.cloud.google.com/service-mesh/docs/gateway/proxyless-grpc-mesh Current setup, gRPC versions, bootstrap injection.
12. Google Cloud, *Cloud Service Mesh pricing*. https://cloud.google.com/service-mesh/pricing Per-client pricing, including proxyless gRPC.
13. AWS blog, *Migrating from AWS App Mesh to Amazon ECS Service Connect*. https://aws.amazon.com/blogs/containers/migrating-from-aws-app-mesh-to-amazon-ecs-service-connect/ App Mesh discontinued 30 September 2026.
14. gRPC docs, *xDS Features in gRPC*. https://grpc.github.io/grpc/core/md_doc_grpc_xds_features.html Mesh features per gRPC language.
15. Istio blog, *gRPC Proxyless Service Mesh*. https://istio.io/latest/blog/2021/proxyless-grpc/ The same Go xDS code with Istio as control plane.

**gRPC design proposals and API**

16. gRFC A9, *Server-side Connection Management* (`MaxConnectionAge`). https://github.com/grpc/proposal/blob/master/A9-server-side-conn-mgt.md
17. gRFC A27, *xDS-Based Global Load Balancing*. https://github.com/grpc/proposal/blob/master/A27-xds-global-load-balancing.md How a gRPC client becomes an xDS client.
18. Google Cloud docs, *Proxyless gRPC limitations*. https://docs.cloud.google.com/service-mesh/docs/service-routing/limitations-proxyless Supported policies, unsupported settings, rejection of unsupported values.
19. gRPC-Go `xds` package. https://pkg.go.dev/google.golang.org/grpc/xds `xds.NewGRPCServer` and the serving-mode callback.
20. gRFC A36, *xDS-Enabled Servers*. https://github.com/grpc/proposal/blob/master/A36-xds-for-servers.md Server listener configuration and serving mode.
