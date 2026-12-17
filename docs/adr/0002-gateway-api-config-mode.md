# ADR 0002: Gateway API config mode (HTTPRoute attached to a Service)

**Status:** accepted

## Context
Cloud Service Mesh on GKE can be configured with Istio APIs, the GCP service-routing APIs (Mesh/GRPCRoute resources in Network Services), or the Kubernetes Gateway API. Google's current proxyless-on-GKE guide uses the Gateway API mode.

## Decision
Use `configApi: gateway` on the fleet membership and express routing as Kubernetes `HTTPRoute`s whose `parentRef` is the `Service` (GAMMA pattern). I use `HTTPRoute` exactly as Google's guide does, rather than `GRPCRoute`, to stay on the documented path.

## Consequences
* Routing lives in Git next to the workloads, so Argo CD manages it. No gcloud or Terraform per service.
* The Terraform provider (8.12) has no field for `configApi`, so that one step runs `gcloud alpha container fleet mesh update` from a `terraform_data` resource, and fails the apply if the setting does not stick.
* Multi-cluster discovery is not supported in this mode (fine for one cluster). A fleet cannot mix gateway and istio clusters.
