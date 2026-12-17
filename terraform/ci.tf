locals {
  github_app_repo = "${var.github_owner}/${var.github_app_repo_name}"
}

# Keyless CI: GitHub Actions in the app repo exchanges its OIDC token for a
# short-lived Google token (Workload Identity Federation). No service account
# keys exist anywhere. Only main-branch runs of that one repository qualify.
resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "github"
  display_name              = "GitHub Actions"

  depends_on = [time_sleep.apis]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github-oidc"
  display_name                       = "GitHub OIDC"

  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.repository" = "assertion.repository"
    "attribute.ref"        = "assertion.ref"
  }
  # Exact subject: this repository, main branch, no environment. Forks, other
  # branches and pull requests are rejected at the token exchange. GitHub's
  # immutable subject format embeds the numeric owner and repository IDs, so a
  # renamed or re-created repository with the same name cannot match.
  # checkov:skip=CKV_GCP_125: the check's parser predates the owner@id/repo@id subject format; the subject is matched exactly
  attribute_condition = "assertion.sub == 'repo:${var.github_owner}@${var.github_owner_id}/${var.github_app_repo_name}@${var.github_app_repo_id}:ref:refs/heads/main'"

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

# Identity the CI impersonates: it can push images to this one repository and
# nothing else.
resource "google_service_account" "ci_publisher" {
  account_id   = "ci-image-publisher"
  display_name = "CI image publisher (${local.github_app_repo})"
}

resource "google_artifact_registry_repository_iam_member" "ci_push" {
  repository = google_artifact_registry_repository.images.name
  location   = google_artifact_registry_repository.images.location
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.ci_publisher.member
}

resource "google_service_account_iam_member" "ci_wif" {
  service_account_id = google_service_account.ci_publisher.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/attribute.repository/${local.github_app_repo}"
}
