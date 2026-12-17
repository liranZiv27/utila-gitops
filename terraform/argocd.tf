# Argo CD itself, plus one root Application ("app of apps") that points at
# argocd/apps in this repo. Everything after this is driven from Git.
resource "helm_release" "argocd" {
  name             = "argocd"
  namespace        = "argocd"
  create_namespace = true
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = var.argocd_chart_version
  wait             = true
  timeout          = 900

  values = [yamlencode({
    configs = {
      params = { "server.insecure" = true } # reached with kubectl port-forward only
    }
    dex           = { enabled = false }
    notifications = { enabled = false }
  })]

  depends_on = [google_container_node_pool.default, google_compute_router_nat.nat]
}

resource "helm_release" "argocd_root_app" {
  name       = "argocd-root"
  namespace  = "argocd"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = var.argocd_apps_chart_version

  values = [yamlencode({
    # Dedicated project: only this repo, only the app and argocd namespaces,
    # and Namespace as the only cluster-scoped kind.
    projects = {
      grpc-mesh = {
        namespace   = "argocd"
        description = "Proxyless gRPC demo"
        sourceRepos = [var.gitops_repo_url]
        destinations = concat(
          [for ns in var.app_namespaces : { server = "https://kubernetes.default.svc", namespace = ns }],
          [{ server = "https://kubernetes.default.svc", namespace = "argocd" }],
        )
        clusterResourceWhitelist   = [{ group = "", kind = "Namespace" }]
        namespaceResourceWhitelist = [{ group = "*", kind = "*" }]
      }
    }
    applications = {
      root = {
        namespace  = "argocd"
        project    = "grpc-mesh"
        finalizers = ["resources-finalizer.argocd.argoproj.io"]
        source = {
          repoURL        = var.gitops_repo_url
          targetRevision = var.gitops_revision
          path           = "argocd/apps"
        }
        destination = {
          server    = "https://kubernetes.default.svc"
          namespace = "argocd"
        }
        syncPolicy = {
          automated   = { prune = true, selfHeal = true }
          syncOptions = ["CreateNamespace=true"]
        }
      }
    }
  })]

  depends_on = [helm_release.argocd]
}
