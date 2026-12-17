# Reviewer entry points. Run `make help`.
SHELL       := /bin/bash
TF          := terraform -chdir=terraform
NS          := grpc-mesh
APP_REPO    ?= ../utila-grpc-app
PROJECT_ID  ?= $(shell $(TF) output -raw get_credentials 2>/dev/null | sed -E 's/.*--project ([^ ]+).*/\1/')

.PHONY: help lint plan apply credentials release verify evidence argocd-ui destroy

help: ## List targets
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-12s %s\n", $$1, $$2}'

lint: ## fmt/validate/tflint, checkov, trivy, helm lint, kubeconform (what CI runs)
	$(TF) fmt -check -recursive && $(TF) validate && (cd terraform && tflint)
	checkov -d terraform --framework terraform --quiet --compact
	trivy config --severity HIGH,CRITICAL --exit-code 1 --quiet .
	for env in dev prod; do \
	  helm lint charts/greeter -f charts/greeter/values-$$env.yaml && \
	  helm template greeter charts/greeter -n grpc-mesh-$$env -f charts/greeter/values-$$env.yaml | kubeconform -strict -summary \
	    -schema-location default -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' || exit 1; \
	done

plan: ## terraform plan
	$(TF) init -input=false && $(TF) plan -out=tfplan

apply: ## terraform apply the saved plan
	$(TF) apply tfplan

credentials: ## Point kubectl at the cluster
	$$($(TF) output -raw get_credentials)

release: ## Break-glass: build on Cloud Build and deploy to dev (CI does this on merge) (APP_REPO=...)
	cd $(APP_REPO) && scripts/release.sh $(PROJECT_ID) $(CURDIR)

promote: ## Open the PR that promotes dev's image to prod (TAG=<sha> to pick one)
	gh workflow run promote-to-prod -R liranZiv27/utila-gitops $(if $(TAG),-f tag=$(TAG))

verify: ## Check Argo CD, pods, xDS state and client load distribution
	scripts/verify.sh $(NS)

evidence: ## Save verify output to docs/evidence/
	scripts/verify.sh $(NS) | tee docs/evidence/verify-$$(date +%Y%m%d-%H%M).txt

argocd-ui: ## Port-forward the Argo CD UI to http://localhost:8081 and print the admin password
	@kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
	kubectl -n argocd port-forward svc/argocd-server 8081:80

destroy: ## Remove the Argo CD root app first (its finalizer prunes workloads), then terraform destroy
	kubectl -n argocd delete application root --wait=true --timeout=5m || true
	$(TF) destroy
