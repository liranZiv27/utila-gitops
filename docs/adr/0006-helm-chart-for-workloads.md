# ADR 0006: A small Helm chart for the workloads

**Status:** accepted

## Context
The server and client share a lot of pod spec (bootstrap init container, env vars, volume, security context). Plain manifests duplicate it. The image tag must change on every release.

## Decision
One chart, `charts/greeter`, rendered by Argo CD from Git. Shared pieces are named templates in `_helpers.tpl`, and `image.tag` is required (no `latest`).

## Consequences
* A release is a one-line change to `values.yaml` (`release.sh`), which is easy to review and to revert with `git revert`.
* `helm lint` and `kubeconform` run in CI against the rendered output.
