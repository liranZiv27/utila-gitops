# ADR 0005: Terraform bootstraps Argo CD, Argo CD owns the workloads

**Status:** accepted

## Context
Something has to install the GitOps controller before GitOps can start.

## Decision
Terraform installs Argo CD and one root Application ("app of apps") with Helm, plus a dedicated AppProject restricted to this repo and the app namespaces. Everything under `argocd/apps` and `charts/` is then reconciled by Argo CD (automated sync, prune, self-heal).

## Consequences
* One `terraform apply` brings up a working platform. After that, every change to the workloads is a Git commit.
* Argo CD's own upgrades go through Terraform. A next step is to let Argo CD manage its own chart after bootstrap.
* The helm provider reads cluster credentials at apply time. That works with helm provider 3.x. Larger setups should split `infra/` and `bootstrap/` into separate states.
