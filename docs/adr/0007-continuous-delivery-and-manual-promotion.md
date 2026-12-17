# ADR 0007: Continuous delivery to dev, manual promotion to prod

**Status:** accepted

## Context
Releases were started from a laptop (`release.sh`). That depends on one person's machine and credentials, and nothing guaranteed that the deployed image had passed CI. We want every merge to reach a running environment quickly, but production changes should be a deliberate, reviewable decision.

## Decision
* **Environments as values files.** One chart; `values-dev.yaml` and `values-prod.yaml` carry each environment's image tag and replicas. Each has its own Argo CD Application and namespace (`greeter` → `grpc-mesh`, `greeter-prod` → `grpc-mesh-prod`).
* **dev is continuous.** On a push to `main`, the app repo's CI runs every check and then a `deploy-dev` job builds and pushes `greeter:<sha>`, and commits that tag to `values-dev.yaml`. Argo CD auto-syncs it.
* **prod is promoted by pull request.** The `promote-to-prod` workflow (manual trigger) opens a PR that copies a tag already running in dev into `values-prod.yaml`. Merging the PR is the gate. Argo CD auto-syncs prod too, but only ever to what was merged, so Git history is the audit log and `git revert` is the rollback.
* **Build once, promote the artifact.** Prod runs the identical image digest that ran in dev; nothing is rebuilt for prod.
* **Keyless cloud access.** GitHub Actions authenticates to Google through Workload Identity Federation. The provider only accepts the subject `repo:liranZiv27/utila-grpc-app:ref:refs/heads/main`, so forks, pull requests and other branches cannot push images. The service account can write to one Artifact Registry repository and nothing else.

## Alternatives considered
* **Argo CD Image Updater** watching the registry: fewer moving parts, but the change no longer starts from a reviewed commit, and it needs registry credentials inside the cluster.
* **Manual sync on the prod Application** (auto-sync off): puts the gate in the Argo CD UI instead of Git, so the approval is not reviewable or reproducible, and the live state drifts from `main`.
* **Cloud Build triggers** instead of GitHub Actions: equally valid on GCP. GitHub Actions was chosen so that tests, scans and deploy live in one pipeline next to the code.

## Consequences
* The only stored secret is an SSH deploy key that can write to the GitOps repo. In production it would be a GitHub App installation token, and `main` would be protected with CODEOWNERS approval on `values-prod.yaml`.
* For cost, dev and prod share one cluster here. In production, prod would be its own cluster and project, and `greeter-prod` would target it.
* A failed rollout in dev never reaches prod unless someone promotes it.
