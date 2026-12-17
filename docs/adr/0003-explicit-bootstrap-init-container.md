# ADR 0003: xDS bootstrap through an explicit init container

**Status:** accepted

## Context
A proxyless gRPC app needs a bootstrap file (control plane address, node identity, server listener template). CSM can inject it automatically (`mesh.cloud.google.com/csm-injection=proxyless`), or the pod can run Google's `td-grpc-bootstrap` as an init container.

## Decision
Use the init container, defined once in the Helm chart's helpers and written to an in-memory `emptyDir`.

## Consequences
* Pod startup does not depend on a Google-run mutating webhook (Google's guide flags this dependency for the injector).
* Everything that shapes the pod is visible and reviewable in Git.
* The bootstrap image version is pinned by us and must be bumped by us.
