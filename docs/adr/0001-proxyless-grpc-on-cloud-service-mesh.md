# ADR 0001: Proxyless gRPC on Cloud Service Mesh

**Status:** accepted (also required by the assignment)

## Context
Go services talk gRPC over long-lived HTTP/2 connections. With a ClusterIP Service, kube-proxy balances per *connection*, so one client sticks to one pod. We need per-*request* balancing, fast endpoint updates, and room to grow into mTLS and traffic policy, on GCP, without a heavy ops burden.

## Decision
Use Cloud Service Mesh as a managed xDS control plane, with gRPC's built-in xDS support (`xds:///` resolver on clients, `xds.NewGRPCServer` on servers). No sidecars.

## Consequences
* Per-request load balancing inside the client, straight to pod IPs. No proxy hop, no sidecar CPU or memory.
* Google runs the control plane (SLA-backed); we run no istiod.
* Only languages with xDS support (Go, Java, C++, Python). Fewer L7 features than Envoy (see the proxyless limitations page).
* Pods depend on `trafficdirector.googleapis.com` at startup. Running clients keep the last good config if it is unreachable.

Alternatives (Linkerd, Envoy/Istio sidecars, Istio ambient, client-side round_robin over a headless Service) are compared in the Part 1 write-up.
