# ADR 0004: Namespace-scoped Workload Identity for the xDS client role

**Status:** accepted

## Context
Every pod that talks to the mesh needs `roles/trafficdirector.client`. Google's quick-start grants it to `group:PROJECT.svc.id.goog:/allAuthenticatedUsers/`, which is every workload in every namespace.

## Decision
Grant the role to the `principalSet://…/namespace/grpc-mesh` principal (Workload Identity Federation for GKE). No Google service accounts and no keys.

## Consequences
* Least privilege: only workloads in the app namespace can read mesh config.
* Adding a namespace to the mesh is a one-line change to the `app_namespaces` list (dev and prod are both in it).
* IAM changes can take a few minutes to propagate on first apply, which the server's startup probe allows for.
