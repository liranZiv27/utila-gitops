# gRPC Load Balancing on Kubernetes: Analysis and Architecture Decision

*Senior DevOps home assignment, Part 1 write-up and the reasoning behind the Part 2 implementation. Sources were checked in December 2026.*

## TL;DR

- **The problem.** A Kubernetes `ClusterIP` Service balances **TCP connections**, not requests. gRPC sends all of a client's RPCs over **one long-lived, multiplexed HTTP/2 connection**. Once that connection reaches a pod, every RPC from that client lands on the same pod for as long as the connection lives. DNS-based discovery doesn't help, because DNS returns either a single virtual IP or a list of pod IPs that the client reads only when a connection breaks.
- **The effects.** Hot pods, new pods from HPA scale-out that get no traffic, imbalance that lasts after rollouts, slow reaction to endpoint changes, and one slow pod raising tail latency for all of its pinned clients.
- **The fix.** Balancing must happen **per request (L7)**, using a **live list of endpoints**. That can live in the client library, in a sidecar or node proxy, or in a gRPC library configured by a control plane.
- **Recommendation for GCP:** **Cloud Service Mesh (CSM) with proxyless gRPC (xDS)** for Go-to-Go gRPC traffic. It balances per request inside the grpc-go library, Google runs the control plane, it adds no sidecar hop or sidecar CPU, and it fits GKE natively (Gateway API, Workload Identity, Cloud Monitoring). **Linkerd** is the strongest sidecar-based alternative if we need a portable, multi-protocol mesh. Envoy-based CSM or Istio is the choice for non-gRPC and ingress traffic.

---

## 1. Root cause: why gRPC over HTTP/2 with DNS balances badly

### 1.1 HTTP/2 multiplexing on one long-lived connection
HTTP/2 carries many concurrent requests ("streams") over a single TCP connection. gRPC is built on that and deliberately keeps connections open for hours, with keepalives, to avoid handshake and TLS costs. A gRPC `ClientConn` therefore usually holds **one connection per backend address it knows about**, and reuses it for every RPC.

### 1.2 kube-proxy balances at L4, once per connection
A `ClusterIP` Service is a virtual IP. kube-proxy (iptables, IPVS or nftables), or an eBPF replacement such as Cilium's, picks a backend pod **when the TCP connection is opened** and then forwards packets for that connection. It never sees individual HTTP/2 streams. One connection means one pod, permanently.

### 1.3 DNS gives either one VIP or a list the client reads too rarely
- **Normal Service:** DNS returns **one A record**, the VIP, so client-side balancing has nothing to choose between.
- **Headless Service (`clusterIP: None`):** DNS returns **every ready pod IP**. But:
  - grpc-go's default policy is **`pick_first`**. It connects to one address and ignores the rest, unless the service config selects `round_robin`.
  - The grpc-go DNS resolver **re-resolves only when a connection fails or closes**, not on a timer and not according to TTL. New pods stay invisible until something breaks.
  - CoreDNS caching and TTLs add more delay on top of that.

### 1.4 Why HTTP/1.1 doesn't suffer from this
HTTP/1.1 has no multiplexing: **one connection carries one request at a time**. To run requests concurrently, clients open **pools of connections**, and those connections are closed and reopened all the time (idle timeouts, `Connection: close`, pool limits). Every new connection gets a fresh L4 decision from kube-proxy, so load spreads across pods statistically and **new pods start receiving traffic as soon as new connections open**. The same L4 balancer that fails for gRPC works acceptably for HTTP/1.1 because connections are many and short-lived.

---

## 2. Issues and how they affect Kubernetes reliability and scaling

| # | Issue | Kubernetes example | Effect |
|---|---|---|---|
| 1 | **Hot pods / skew** | 3 client pods call a 10-replica `orders` Deployment through a ClusterIP. At most 3 server pods get any traffic and the other 7 idle. | Uneven CPU, latency spikes and OOMs on hot pods; capacity you pay for goes unused. |
| 2 | **HPA scale-out doesn't help** | A traffic spike pushes CPU to 90%, so the HPA grows the Deployment from 4 to 12 pods. Existing clients stay on the original 4 connections. | Autoscaling "works" on paper, but hot pods stay saturated while new pods idle. The HPA may keep scaling to its maximum. |
| 3 | **Imbalance persists after rollouts** | During a rolling update, clients reconnect to whichever pods are ready first. Those early pods end up holding most connections until the next restart. | Each deploy leaves a lasting, random skew that looks like a "noisy pod". |
| 4 | **Stale endpoint lists (headless DNS)** | With `dns:///orders-headless:50051` and `round_robin`, pods added after the last resolution never get traffic. Removed pods are only dropped after errors. | Slow scale-out, failed RPCs during scale-in and node drains, longer recovery from incidents. |
| 5 | **One slow pod raises tail latency** | One pod on a noisy node becomes 50 ms slower. Every client pinned to it, or round-robin sending it 1/N of requests, sees its p99 go up. | SLO breaches with no single "down" signal, because health checks still pass. |

---

## 3. Solution options

### 3.1 Go client-side changes (no mesh)
- **Headless Service + `dns:///` + `round_robin`** in the service config (`grpc.WithDefaultServiceConfig(`{"loadBalancingConfig":[{"round_robin":{}}]}`)`). The client holds connections to every pod and rotates RPCs between them.
- **Server-side `MaxConnectionAge` / `MaxConnectionAgeGrace`** (keepalive.ServerParameters, [gRFC A9](https://github.com/grpc/proposal/blob/master/A9-server-side-conn-mgt.md)). The server politely closes connections (GOAWAY) every few minutes. Clients reconnect and **re-resolve DNS**, which slowly corrects skew and finds new pods. This is the "three lines of configuration" fix described by [Jamf](https://medium.com/jamf-engineering/how-three-lines-of-configuration-solved-our-grpc-scaling-issues-in-kubernetes-ca1ff13f7f06).
- **Pros:** No infrastructure, cheap, quick to adopt.
- **Cons:** Balancing is still only as fresh as the last DNS lookup (seconds to minutes). It must be added to every service in every language. No mTLS, retries policy, traffic splitting or uniform telemetry. Round-robin isn't latency-aware.

### 3.2 Linkerd (sidecar mesh)
- A Rust micro-proxy ("linkerd2-proxy") is injected next to every pod. It terminates HTTP/2 and balances **every request** using **EWMA (latency-weighted) load balancing** over endpoints it watches live from the Kubernetes API ([docs](https://linkerd.io/docs/reference/load-balancing/), [the original Kubernetes blog post](https://kubernetes.io/blog/2018/11/07/grpc-load-balancing-on-kubernetes-without-tears/)). It adds automatic mTLS and golden metrics.
- **Benchmark (vendor-run, take with care):** Buoyant, the company behind Linkerd, [published in June 2026](https://www.buoyant.io/blog/benchmarking-grpc-load-balancing-on-kubernetes-linkerd-vs-istio-vs-cilium-under-a-slow-pod) a test with 5 gRPC backends, one of them slow. Linkerd's EWMA kept p99 lowest and avoided the slow pod, while L4 or connection-level options (plain Kubernetes, Cilium L4, and Istio ambient in their setup) gave bimodal latency. **Buoyant has a commercial interest in this result.** The harness and raw data are public, but we treat it as directional evidence, not proof.
- **Pros:** Best-in-class latency-aware L7 balancing, simple to operate, language-agnostic.
- **Cons:** A sidecar per pod (memory, CPU, an extra hop each way). Not a GCP-managed service. Stable releases now come from Buoyant's distribution, while open source ships edge releases.

### 3.3 Envoy (sidecar or standalone)
- An L7 proxy with native HTTP/2 and gRPC support. It offers per-request balancing (round robin, least request, ring hash, Maglev), outlier detection, retries and circuit breaking. It can run as a **sidecar** (Istio, CSM with Envoy) or as a **standalone/middle proxy** in front of a service.
- **Pros:** The most features, the industry-standard xDS data plane, works with every language and protocol.
- **Cons:** Heavier per pod than Linkerd's proxy. Complex to run yourself without a control plane. A standalone proxy adds a network hop and becomes a scaling point of its own.

### 3.4 Istio: sidecar vs ambient
- **Sidecar mode:** Envoy per pod, per-request L7 balancing. Solves the problem, at a sidecar's cost.
- **Ambient mode:** a per-node **ztunnel** handles L4 and mTLS only. **ztunnel alone does not fix gRPC pinning**, because it is connection-level. Per-request L7 balancing needs a **waypoint proxy** (Envoy) per namespace or service ([ambient data plane](https://istio.io/latest/docs/ambient/architecture/data-plane/)).
- **Pros:** Ambient removes sidecars and lowers cost.
- **Cons:** You must deploy waypoints to get L7 balancing for gRPC. It is more moving parts to run yourself unless you use a managed offering.

### 3.5 Managed service mesh: Cloud Service Mesh (Envoy or proxyless)
Google's [Cloud Service Mesh](https://docs.cloud.google.com/service-mesh/docs/proxyless-overview) provides a **Google-managed, global xDS control plane** (the former Traffic Director) with two data planes:
- **Envoy sidecars:** any protocol, the full Istio-compatible feature set.
- **Proxyless gRPC:** the gRPC library itself is the xDS client. No sidecar, no extra hop.

**Pros:** Managed control plane, integration with GKE and Gateway API, Workload Identity, Cloud Monitoring and Trace.
**Cons:** Ties you to GCP. Proxyless is gRPC-only and supports fewer features than Envoy (see section 5.3).

### 3.6 Other options found during research
- **Cilium:** eBPF L4 by default, which is connection-level and does **not** fix gRPC pinning. L7 balancing goes through a per-node Envoy, at higher latency and with less isolation between tenants.
- **Istio proxyless gRPC:** Istio's istiod can also serve xDS directly to gRPC clients ([Istio blog](https://istio.io/latest/blog/2021/proxyless-grpc/)). It is still experimental and supports fewer features than CSM.
- **Lookaside balancing (grpclb):** deprecated in favour of xDS.
- **Custom LB policies** ([grpc.io](https://grpc.io/docs/guides/custom-load-balancing)) and **weighted round robin with ORCA load reports**: powerful, but custom code to maintain.

### 3.7 Comparison matrix

| Option | Balancing granularity | Added latency | Ops cost | Languages | mTLS | L7 features (retries, splitting, outlier detection) | GCP fit |
|---|---|---|---|---|---|---|---|
| Client-side (headless + `round_robin` + `MaxConnectionAge`) | Per request, DNS-fresh only | None | Low infra, high per-service code | Per language | No (DIY) | Minimal | OK as a stopgap |
| Linkerd | Per request, EWMA latency-aware | Low (Rust proxy) | Medium (self-run control plane, sidecars) | Any | Yes, automatic | Good | Works, but not managed |
| Envoy sidecar (self-run) | Per request | Medium | High | Any | Yes, with control plane | Best | Possible but heavy |
| Istio sidecar | Per request | Medium | High | Any | Yes | Best | Possible |
| Istio ambient (ztunnel only) | **Per connection** | Very low | Medium | Any | Yes | No (needs waypoint) | Doesn't fix gRPC |
| Istio ambient + waypoint | Per request | Medium | Medium–High | Any | Yes | Good | Possible |
| Cilium (L4 / L7) | Per connection / per request | Low / Medium–High | Medium | Any | Yes (WireGuard/IPsec or mTLS mode) | Limited | GKE Dataplane V2 is Cilium-based but L4 |
| CSM with Envoy | Per request | Medium | **Low (managed)** | Any | Yes | Best | **Native** |
| **CSM proxyless gRPC** | **Per request, in library** | **None (no proxy)** | **Low (managed)** | gRPC: Go, Java, C++, Python | Supported via xDS security (extra setup) | Routing, splitting, retries, fault injection; LB limited to round robin / ring hash | **Native** |

---

## 4. Decision for GCP: Cloud Service Mesh, proxyless gRPC

**Chosen:** CSM proxyless gRPC for Go-to-Go traffic.

**Why it beats the alternatives here:**
1. **It fixes the root cause directly.** The grpc-go client receives the live endpoint list over xDS (EDS), from the control plane's view of the GKE Service, and balances every RPC across every ready pod. New pods get traffic within seconds, and removed pods drop out without waiting for errors.
2. **No sidecar tax.** No extra hop, no proxy CPU or memory per pod, no sidecar startup or shutdown ordering. This matters most for chatty, latency-sensitive internal gRPC.
3. **Managed control plane.** Google runs and scales xDS, with its SLA. We don't operate istiod or a Linkerd control plane.
4. **Our services are Go and gRPC-only.** Proxyless's biggest limit, that it is gRPC-only and needs a supported library, doesn't affect us.
5. **Native GCP integration.** Gateway API configuration on GKE, Workload Identity for control-plane auth, Cloud Monitoring for gRPC metrics.

**When we would choose differently:**
- Mixed protocols (REST, Kafka, databases) or many languages → **CSM with Envoy** or **Linkerd**.
- Strong need for latency-aware balancing (EWMA) today → **Linkerd** (CSM proxyless offers round robin and ring hash).
- A multi-cloud or portability requirement → **Linkerd** or **Istio** (open source, not GCP-only).
- A quick fix this week, without a mesh → **headless + `round_robin` + `MaxConnectionAge`** as a stopgap.

**Hybrid that scales:** proxyless for internal Go gRPC, Envoy (CSM or a GKE Gateway) at the edge and for non-gRPC traffic, all under one CSM control plane.

---

## 5. Avoiding sidecars in Go: proxyless gRPC with xDS

### 5.1 How it works
gRPC implements xDS natively ([gRFC A27](https://github.com/grpc/proposal/blob/master/A27-xds-global-load-balancing.md), routing in [A28](https://github.com/grpc/proposal/blob/master/A28-xds-traffic-splitting-and-routing.md), servers in [A36](https://github.com/grpc/proposal/blob/master/A36-xds-for-servers.md)). The library connects to the control plane, receives listeners, routes, clusters and endpoints (LDS/RDS/CDS/EDS), and applies them inside the process. The [xDS feature matrix](https://github.com/grpc/grpc/blob/master/doc/grpc_xds_features.md) lists support per language and version.

### 5.2 What it takes in Go ([`google.golang.org/grpc/xds`](https://pkg.go.dev/google.golang.org/grpc/xds))
- **Client:** blank-import `google.golang.org/grpc/xds` to register the `xds` resolver and balancers, then dial `xds:///helloworld.grpc-mesh.svc.cluster.local:50051`.
- **Server:** use `xds.NewGRPCServer(...)` in place of `grpc.NewServer(...)`. The server fetches its listener configuration (security and filters) from the control plane, and reports a **serving mode** (`SERVING` / `NOT_SERVING`) through `xds.ServingModeCallback`.
- **Bootstrap:** the `GRPC_XDS_BOOTSTRAP` environment variable points to a JSON file with the control-plane URI (`trafficdirector.googleapis.com:443`), node identity and mesh ID. On GKE, Google's `td-grpc-bootstrap` generator creates it.
- **Versions:** Google's [GKE guide](https://docs.cloud.google.com/service-mesh/docs/gateway/proxyless-grpc-mesh) (updated 15 Dec 2026) requires grpc-go **1.68.0 or newer**.

### 5.3 Limitations to keep in mind ([CSM proxyless limitations](https://docs.cloud.google.com/service-mesh/docs/service-routing/limitations-proxyless))
- Only **round robin** and **ring hash** load balancing are supported.
- If a client sees an unsupported field, it **rejects the whole xDS update**. Upgrade the gRPC library before using new mesh features.
- Some URL map and backend settings aren't supported (for example `timeout` → use `maxStreamDuration`; no `perTryTimeout`).
- Configuration changes can take up to about a minute to reach clients.
- The control plane is now a **startup dependency**: if xDS is unreachable at boot, clients can't resolve and servers don't start serving.

---

## 6. How the Part 2 implementation reflects this analysis

| Choice | Why |
|---|---|
| **CSM in Gateway API mode** (`HTTPRoute` whose parent is the `helloworld` Service in `grpc-mesh`) | This is Google's current, Kubernetes-native configuration path. It is GitOps-friendly (plain manifests in Argo CD) and avoids hand-built backend services and URL maps. The Service is used only for discovery; clients never resolve it through kube-dns. |
| **`td-grpc-bootstrap` init container** instead of the automatic injector | The bootstrap is explicit, versioned in Git (pinned image `0.19.0`) and reviewable. It writes to an in-memory `emptyDir` with no mutating webhook, so pod startup doesn't depend on a Google-side injector, as Google's guide itself warns. |
| **Namespace-scoped Workload Identity** granting `roles/trafficdirector.client` | Each workload's Kubernetes service account in `grpc-mesh` gets only the right to read xDS configuration. No node-wide service-account keys or broad roles. |
| **Readiness tied to the xDS serving mode** | A pod reports ready only after its xDS listener is `SERVING`, checked through gRPC health on a plaintext admin port. The mesh never sends traffic to a pod that hasn't received its configuration. |
| **Graceful drain + `MaxConnectionAge`** | On SIGTERM the server first flips its health to `NOT_SERVING` and keeps serving for a short drain delay (5s) while the mesh removes the endpoint. Then `GracefulStop` finishes in-flight RPCs, with a 20s hard-stop budget inside a 35s termination grace period. `MaxConnectionAge` (5 min) recycles connections periodically, which is defence in depth if xDS updates are delayed. A PodDisruptionBudget keeps at least 2 of 3 servers up during node maintenance. |
| **3 replicas spread across nodes** | So per-request balancing across pods can be shown in the client logs, and so losing one node doesn't take down the service. |

---

## 7. Risks and mitigations

| Risk | Mitigation |
|---|---|
| Control plane or xDS unavailable | gRPC caches the last good configuration, so running clients keep working. Alert on xDS connection errors. Startup failures are visible through readiness. |
| Version drift between gRPC library and mesh features | Pin and regularly upgrade grpc-go. Check the xDS feature matrix before enabling a new mesh feature. |
| Lock-in to GCP | The data plane is open (xDS, gRPC). The same binaries can work with Istio proxyless or another xDS control plane. |
| Round robin doesn't avoid slow pods | Use outlier detection where supported. Consider Linkerd or Envoy for latency-critical paths if this matters. |
| Non-gRPC traffic not covered | Use CSM with Envoy or a GKE Gateway for those flows. |

---

## 8. References

**Problem and background**
- Kubernetes blog, *gRPC Load Balancing on Kubernetes without Tears*: https://kubernetes.io/blog/2018/11/07/grpc-load-balancing-on-kubernetes-without-tears/
- Jamf Engineering, *How three lines of configuration solved our gRPC scaling issues in Kubernetes*: https://medium.com/jamf-engineering/how-three-lines-of-configuration-solved-our-grpc-scaling-issues-in-kubernetes-ca1ff13f7f06
- Datadog, *Lessons learned from running a large gRPC mesh*: https://datadoghq.com/blog/grpc-at-datadog
- *Don't load balance gRPC or HTTP/2 using Kubernetes Service*: https://medium.com/@lapwingcloud/dont-load-balance-grpc-or-http2-using-kubernetes-service-ae71be026d7f

**gRPC**
- Service config: https://grpc.io/docs/guides/service-config/
- Custom load balancing policies: https://grpc.io/docs/guides/custom-load-balancing
- gRFC A9, server-side connection management (MaxConnectionAge): https://github.com/grpc/proposal/blob/master/A9-server-side-conn-mgt.md
- gRFC A27, xDS-based global load balancing: https://github.com/grpc/proposal/blob/master/A27-xds-global-load-balancing.md
- gRFC A28, xDS traffic splitting and routing: https://github.com/grpc/proposal/blob/master/A28-xds-traffic-splitting-and-routing.md
- gRFC A36, xDS-enabled servers: https://github.com/grpc/proposal/blob/master/A36-xds-for-servers.md
- gRPC xDS feature matrix: https://github.com/grpc/grpc/blob/master/doc/grpc_xds_features.md
- grpc-go xds package: https://pkg.go.dev/google.golang.org/grpc/xds

**Meshes and proxies**
- Linkerd load balancing: https://linkerd.io/docs/reference/load-balancing/
- Buoyant benchmark, June 2026 (**vendor-run**): https://www.buoyant.io/blog/benchmarking-grpc-load-balancing-on-kubernetes-linkerd-vs-istio-vs-cilium-under-a-slow-pod
- Istio ambient data plane: https://istio.io/latest/docs/ambient/architecture/data-plane/
- Istio, sidecar or ambient: https://istio.io/latest/docs/overview/dataplane-modes/
- Istio proxyless gRPC: https://istio.io/latest/blog/2021/proxyless-grpc/

**Google Cloud Service Mesh**
- Proxyless gRPC overview: https://docs.cloud.google.com/service-mesh/docs/proxyless-overview
- Set up a proxyless gRPC mesh on GKE (updated 15 Dec 2026): https://docs.cloud.google.com/service-mesh/docs/gateway/proxyless-grpc-mesh
- Proxyless gRPC limitations: https://docs.cloud.google.com/service-mesh/docs/service-routing/limitations-proxyless
- CSM GKE service mesh overview: https://cloud.google.com/service-mesh/docs/gke-gateway-overview
