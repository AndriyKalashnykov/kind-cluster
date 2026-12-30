.DEFAULT_GOAL := help

SHELL := /bin/bash

# mise shims (shellcheck, actionlint, gitleaks, trivy, hadolint, act, jq, kind,
# kubectl — pinned in .mise.toml) must be on PATH for every recipe's fresh
# subshell. ~/.local/bin stays on PATH for the mise installer itself.
export PATH := $(HOME)/.local/share/mise/shims:$(HOME)/.local/bin:$(PATH)

# Operator overrides: load .env (gitignored) BEFORE the `?=` defaults below so
# `.env` is authoritative for `make` too — not just for scripts. `-include`
# silently skips a missing .env. Committed source of truth: .env.example.
-include .env

# === Tool versions pinned in .mise.toml (Renovate-tracked via the mise manager).
# The constants below track tools NOT managed by mise: docker-image pins
# (MERMAID_CLI_VERSION, PLANTUML_VERSION, KIND_NODE_IMAGE) and a shared
# dual-use pin (KUBECTL_VERSION also feeds images/Dockerfile as a --build-arg,
# so it lives here AND in .mise.toml — keep them in sync).
# renovate: datasource=docker depName=minlag/mermaid-cli
MERMAID_CLI_VERSION := 12.0.1
# renovate: datasource=docker depName=plantuml/plantuml
PLANTUML_VERSION := 1.2026.10
# renovate: datasource=docker depName=ghcr.io/andriykalashnykov/puml2drawio
PUML2DRAWIO_VERSION := 1.6.1
# renovate: datasource=github-tags depName=kubernetes/kubernetes
KUBECTL_VERSION := v1.38.0
# KIND_NODE_IMAGE is bumped together with kind in .mise.toml per KinD release notes.
# Digest-pinned for reproducibility; Renovate bumps tag + @sha256 together.
# renovate: datasource=docker depName=kindest/node
KIND_NODE_IMAGE := kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5
# CLOUD_PROVIDER_KIND_VERSION is consumed only as a CONTAINER-IMAGE tag
# (registry.k8s.io/.../cloud-controller-manager:v$(VERSION) in
# scripts/kind-add-cloud-provider-kind.sh), so it MUST track the registry that
# serves the image, NOT the upstream GitHub release. The CPK image is published
# to registry.k8s.io via a manual kpromo promotion PR to kubernetes/k8s.io that
# lags the GitHub release by hours-to-days; a github-releases bump pins a tag the
# registry can't yet serve (`manifest unknown`), which breaks `docker run` before
# any LB IP is assigned. extractVersion strips the v-prefix from the docker tags
# (and filters cosign .sig entries) so the bare-semver var keeps working with
# v$(VERSION) at the use site. The {custom.regex + docker, pinDigests:false} rule
# in renovate.json covers this pin (no @sha256 appended to a bare-semver var).
# renovate: datasource=docker depName=registry.k8s.io/cloud-provider-kind/cloud-controller-manager extractVersion=^v(?<version>.*)$
CLOUD_PROVIDER_KIND_VERSION := 0.12.0
export CLOUD_PROVIDER_KIND_VERSION
# catthehacker/ubuntu tags use loose `act-YY.MM` format (Ubuntu LTS cadence);
# bumps require also updating runs-on in .github/workflows/*.yml.
# renovate: datasource=docker depName=catthehacker/ubuntu versioning=loose
ACT_UBUNTU_VERSION := act-26.04
# The runs-on label ci-run maps onto that image, derived from the tag so the
# two cannot drift. act SKIPS a job whose label has no -P mapping and still
# exits 0 ("Skipping unsupported platform"), so check-act-runner fails when
# ci.yml's runs-on labels differ from this one.
ACT_RUNNER_LABEL := $(patsubst act-%,ubuntu-%,$(ACT_UBUNTU_VERSION))

# Cluster identity. Defaults to `kind` for backward compat with existing
# tooling and docs that reference the `kind-kind` context. Override per-project
# with `KIND_CLUSTER_NAME=foo make ...` to coexist with another KinD project
# on the same workstation. Exported so every downstream script sees it.
KIND_CLUSTER_NAME ?= kind
export KIND_CLUSTER_NAME

# Host port for the local dev registry (`make registry`). Externalized so a
# second registry cluster — or a host process already bound to 5001 — can
# coexist. Consumed by scripts/kind-with-registry.sh via ${REGISTRY_PORT:-5001}.
REGISTRY_PORT ?= 5001
export REGISTRY_PORT

# Host-side ingress ports (templated into the kind-config extraPortMappings) and
# the Headlamp port-forward local port. Externalized so a host already bound to
# 80/443/8081 — or a second cluster — can coexist by overriding these.
INGRESS_HTTP_PORT ?= 80
export INGRESS_HTTP_PORT
INGRESS_HTTPS_PORT ?= 443
export INGRESS_HTTPS_PORT
HEADLAMP_LOCAL_PORT ?= 8081
export HEADLAMP_LOCAL_PORT

# Every recipe and script call uses an explicit `--context=kind-$(KIND_CLUSTER_NAME)`
# rather than bare `kubectl`. Bare `kubectl` follows the kubeconfig's
# current-context, which a parallel `make` invocation in another KinD project
# can flip out from under us via `kubectl config use-context` — the silent
# multi-session race the skill warns about. Explicit context closes that gap:
# kubectl errors out clearly if the context doesn't exist (no silent
# wrong-cluster hits). This var is a convention anchor — recipes here call no
# kubectl directly (every kubectl invocation lives in scripts/, which each define
# their own KUBECTL=(kubectl --context=...) array), so it is intentionally unused.
KUBECTL := kubectl --context=kind-$(KIND_CLUSTER_NAME)

#help: @ List available tasks
help:
	@echo "Usage: make COMMAND"
	@echo "Commands :"
	@grep -E '[a-zA-Z\.\-]+:.*?@ .*$$' $(MAKEFILE_LIST)| tr -d '#' | awk 'BEGIN {FS = ":.*?@ "}; {printf "\033[32m%-36s\033[0m - %s\n", $$1, $$2}'

#deps-tools: @ Install pinned CLI tools via mise (auto-bootstraps mise). Used by quality gates (no docker/helm/curl/base64 required).
deps-tools:
	@# Local-only: bootstrap mise on first run. jdx/mise-action handles this in CI.
	@if [ -z "$$CI" ] && ! command -v mise >/dev/null 2>&1; then \
		echo "Installing mise (no root required, installs to ~/.local/bin)..."; \
		curl -fsSL https://mise.run | sh; \
		echo ""; \
		echo "mise installed. Activate it in your shell, then re-run 'make deps':"; \
		echo "  bash: echo 'eval \"\$$(~/.local/bin/mise activate bash)\"' >> ~/.bashrc"; \
		echo "  zsh:  echo 'eval \"\$$(~/.local/bin/mise activate zsh)\"'  >> ~/.zshrc"; \
		exit 0; \
	fi
	@# Install every tool pinned in .mise.toml. Runs in both local and CI
	@# (idempotent; no-op when already at the pinned version).
	@if command -v mise >/dev/null 2>&1; then \
		mise install; \
	else \
		echo "Error: mise required. Re-run 'make deps' after activating mise."; \
		exit 1; \
	fi

#deps-docker: @ Verify docker CLI is on PATH (used by image-build, mermaid-lint, diagrams, ci-run)
deps-docker:
	@command -v docker >/dev/null 2>&1 || { echo "Error: docker required. See README Prerequisites."; exit 1; }

#deps: @ deps-tools + deps-docker + verify cluster-runtime deps (helm, curl, base64)
deps: deps-tools deps-docker
	@for tool in helm curl base64; do \
		command -v $$tool >/dev/null 2>&1 || { echo "Error: $$tool required. See README Prerequisites."; exit 1; }; \
	done

#deps-multipass: @ Verify Multipass is installed (required for vm-* targets)
deps-multipass:
	@command -v multipass >/dev/null 2>&1 || { echo "Error: multipass required. Install from https://multipass.run/install"; exit 1; }

#deps-renovate: @ Verify npx is available (required for renovate-validate)
deps-renovate:
	@command -v npx >/dev/null 2>&1 || { echo "Error: npx required (install Node.js)."; exit 1; }

#lint: @ Run shellcheck + executable-mode check on scripts, actionlint on workflows, hadolint on Dockerfile
lint: deps-tools
	@# Catch shell scripts committed without +x — they exit 126 "Permission
	@# denied" in CI. `make ci-run` only exercises the static-check job (docker
	@# + e2e are tag-only, so `act push` skips them), so scripts called from the
	@# e2e path slip through locally.
	@NONEXEC=$$(find scripts -name '*.sh' -not -executable -print); \
	if [ -n "$$NONEXEC" ]; then \
		echo "Error: shell scripts missing +x (run 'chmod +x <file>'):"; \
		echo "$$NONEXEC" | sed 's/^/  /'; \
		exit 1; \
	fi
	@# -x: follow `# shellcheck source=` directives into scripts/lib.sh.
	@shellcheck -x scripts/*.sh
	@actionlint .github/workflows/*.yml
	@hadolint images/Dockerfile

#secrets: @ Scan for leaked secrets (gitleaks)
secrets: deps-tools
	@gitleaks detect --source . --config .gitleaks.toml --verbose --redact --no-git

#trivy-fs: @ Scan filesystem for vulnerabilities, secrets, misconfigurations (fails on findings)
trivy-fs: deps-tools
	@trivy fs --scanners vuln,secret,misconfig --severity CRITICAL,HIGH --exit-code 1 --ignorefile .trivyignore.yaml .

#trivy-config: @ Scan K8s manifests for security misconfigurations (fails on findings)
trivy-config: deps-tools
	@trivy config --severity CRITICAL,HIGH --exit-code 1 --ignorefile .trivyignore.yaml k8s/

# mmdc exits 0 on a block it does not recognise (~~~ fence, attributes after
# the language, inside a quote, never closed), so its own count must match the opening fences.
# The mmdc and puppeteer paths copy the image's ENTRYPOINT: re-check on a bump.
#mermaid-lint: @ Validate Mermaid diagrams in all *.md files
mermaid-lint: deps-tools deps-docker
	@set -euo pipefail; \
	FENCE='^[[:space:]]*(([>*+-]|[0-9]+[.)])[[:space:]]*)*(`{3,}|~{3,})[[:space:]]*mermaid'; \
	MD_FILES=$$(git ls-files '*.md' 2>/dev/null | xargs -r grep -lE "$$FENCE" 2>/dev/null || true); \
	if [ -z "$$MD_FILES" ]; then echo "No Mermaid blocks found — skipping."; exit 0; fi; \
	echo "Pulling minlag/mermaid-cli:$(MERMAID_CLI_VERSION)..."; \
	PULL_OK=0; \
	for attempt in 1 2 3; do \
		if docker pull minlag/mermaid-cli:$(MERMAID_CLI_VERSION) >/dev/null 2>&1; then PULL_OK=1; break; fi; \
		echo "  pull attempt $$attempt failed; retrying..."; sleep $$((attempt * 5)); \
	done; \
	[ "$$PULL_OK" -eq 1 ] || { echo "Could not pull mermaid-cli after 3 attempts (registry/network issue, not a diagram error)."; exit 1; }; \
	FAILED=0; \
	for md in $$MD_FILES; do \
		echo "Validating Mermaid blocks in $$md..."; \
		LOG=$$(mktemp); \
		if docker run --rm -i --entrypoint sh minlag/mermaid-cli:$(MERMAID_CLI_VERSION) \
			-c 'cat > /tmp/in.md && exec /home/mermaidcli/node_modules/.bin/mmdc -p /puppeteer-config.json -i /tmp/in.md -o /tmp/out.svg' \
			< "$$md" >"$$LOG" 2>&1 \
			&& WANT=$$(grep -cE "$$FENCE" "$$md") \
			&& GOT=$$(sed -n 's/^Found \([0-9]*\) mermaid charts.*/\1/p' "$$LOG") \
			&& { [ "$${GOT:-0}" -eq "$$WANT" ] || { echo "mmdc rendered $${GOT:-0} of $$WANT mermaid blocks" >>"$$LOG"; false; }; }; then \
			echo "  ✓ All blocks rendered cleanly."; \
		else \
			echo "  ✗ mermaid-cli failed:"; sed 's/^/    /' "$$LOG"; FAILED=$$((FAILED + 1)); \
		fi; \
		rm -f "$$LOG"; \
	done; \
	if [ "$$FAILED" -gt 0 ]; then echo "Mermaid lint: $$FAILED file(s) failed."; exit 1; fi

DIAGRAM_DIR := docs/diagrams
DIAGRAM_SRC := $(wildcard $(DIAGRAM_DIR)/*.puml)
DIAGRAM_OUT := $(patsubst $(DIAGRAM_DIR)/%.puml,$(DIAGRAM_DIR)/out/%.png,$(DIAGRAM_SRC))
# Stamp whose filename encodes PLANTUML_VERSION. It is a prerequisite of every
# rendered PNG, so bumping the pinned image with no .puml edit changes the
# stamp's name — the old stamp no longer satisfies the prereq, the stamp rule
# re-fires, and (being newer than every PNG) forces a full re-render. Without
# it `make diagrams` no-ops on a version-only bump and `diagrams-check`'s
# git-diff misleadingly reports the stale PNGs as in sync. Gitignored.
DIAGRAM_STAMP := $(DIAGRAM_DIR)/out/.plantuml-$(PLANTUML_VERSION).stamp

# Sources are piped, not mounted: under `make ci-run` a -v mount resolves on the
# HOST, so the render rewrote the real repo's PNGs while the job's git diff
# compared its own untouched copy. A relative !include cannot work on stdin.
#diagrams: @ Render PlantUML architecture diagrams to PNG via pinned plantuml/plantuml docker image
diagrams: deps-docker $(DIAGRAM_OUT)

$(DIAGRAM_DIR)/out/%.png: $(DIAGRAM_DIR)/%.puml $(DIAGRAM_STAMP)
	@mkdir -p $(DIAGRAM_DIR)/out
	@[ "$$(grep -c '^@startuml' $<)" -eq 1 ] || { echo "ERROR: $< must have exactly one @startuml line"; exit 1; }
	@TMP=$@.tmp; \
	docker run --rm -i -e HOME=/tmp -e _JAVA_OPTIONS=-Duser.home=/tmp \
		plantuml/plantuml:$(PLANTUML_VERSION) -tpng -pipe < $< > "$$TMP" \
		|| { echo "ERROR: PlantUML failed on $< (its error image: $$TMP)"; exit 1; }; \
	mv "$$TMP" $@

# Re-render trigger — see DIAGRAM_STAMP above. Clears stale stamps so only the
# stamp for the current PLANTUML_VERSION exists.
$(DIAGRAM_STAMP):
	@mkdir -p $(DIAGRAM_DIR)/out
	@rm -f $(DIAGRAM_DIR)/out/.plantuml-*.stamp
	@touch $@

# PlantUML draws its own warnings INTO the diagram (a yellow box), so a render
# that "succeeds" can still ship a warning in every README image and the
# git-diff below happily accepts it. 1.2026.10 started warning on variables
# declared without '$'; the raw-URL C4-PlantUML v2.14.0 !include tripped it in
# all three C4 diagrams. Renders each source to SVG and fails on the warning
# box's style (observed at 1.2026.10: fill="#FFC" stroke:#FD8) or the word
# "deprecated". RED-proven 2026-11-21 against that raw-URL include.
# Sources go in on stdin, not through a -v mount: under `make ci-run` act works
# on a COPY of the repo while the docker CLI talks to the HOST daemon, so a
# scratch dir made in the job does not exist on the host ("No file found") and
# docker leaves an empty root-owned one there instead.
#diagrams-warnings: @ Fail if PlantUML draws a warning box into any diagram
diagrams-warnings: deps-docker
	@TMP=$$(mktemp -d); trap 'rm -rf "$$TMP"' EXIT; N=0; \
	for src in $(DIAGRAM_SRC); do \
		svg="$$TMP/$$(basename "$$src" .puml).svg"; \
		docker run --rm -i -e HOME=/tmp -e _JAVA_OPTIONS=-Duser.home=/tmp \
			plantuml/plantuml:$(PLANTUML_VERSION) -tsvg -pipe < "$$src" > "$$svg" \
			|| { echo "ERROR: PlantUML failed on $$src"; exit 1; }; \
		if grep -q '<svg' "$$svg"; then N=$$((N + 1)); fi; \
	done; \
	if [ "$$N" -eq 0 ] || [ "$$N" -ne $(words $(DIAGRAM_SRC)) ]; then \
		echo "ERROR: diagrams-warnings rendered $$N SVGs for $(words $(DIAGRAM_SRC)) sources"; exit 1; fi; \
	BAD=$$(grep -liE 'stroke:#FD8|deprecated' "$$TMP"/*.svg || true); \
	if [ -n "$$BAD" ]; then \
		echo "ERROR: PlantUML drew a warning into: $$(echo $$BAD | sed 's#[^ ]*/##g')"; \
		grep -ohiE '[^<>]{0,60}deprecated[^<>]{0,80}' "$$TMP"/*.svg | sort -u; exit 1; fi; \
	echo "Diagram warnings: none ($$N of $(words $(DIAGRAM_SRC)) diagrams checked)."

#diagrams-check: @ Verify committed diagram PNGs match current .puml source and carry no PlantUML warning
diagrams-check: diagrams diagrams-warnings
	@git diff --exit-code -- $(DIAGRAM_DIR)/out >/dev/null 2>&1 || \
		{ echo "ERROR: Diagram source changed but rendered PNG was not committed. Run 'make diagrams' and commit."; exit 1; }
	@NEW=$$(git ls-files --others --exclude-standard -- $(DIAGRAM_DIR)/out); \
	[ -z "$$NEW" ] || { echo "ERROR: rendered PNG not committed: $$NEW"; exit 1; }
	@echo "Diagrams in sync."

#diagrams-clean: @ Remove rendered diagram PNGs + .drawio exports
diagrams-clean:
	@rm -rf $(DIAGRAM_DIR)/out $(DIAGRAM_DIR)/drawio

#diagrams-drawio: @ Convert PlantUML .puml sources to editable draw.io .drawio XML (pinned ghcr.io/andriykalashnykov/puml2drawio)
diagrams-drawio: deps-docker
	@mkdir -p $(DIAGRAM_DIR)/drawio
	@docker run --rm --user $$(id -u):$$(id -g) \
		-v "$(CURDIR)/$(DIAGRAM_DIR):/work" -w /work \
		ghcr.io/andriykalashnykov/puml2drawio:$(PUML2DRAWIO_VERSION) \
		. -o drawio/
	@echo "Wrote $(DIAGRAM_DIR)/drawio/*.drawio"

#test: @ Run bats tests (scripts/lib.sh helpers, toolchain-alignment gate, kind-create failure path)
test: deps-tools
	@bats tests/

#check-env: @ Fail if the committed .env.example source-of-truth for operator tunables is missing
check-env:
	@test -f .env.example || { echo "ERROR: .env.example is missing (committed source of truth for operator tunables per rules/common/configuration.md)."; exit 1; }
	@echo ".env.example present."

# Host ports probed by `make check-ports` — the ingress binds (80/443) by
# default. Override to probe a different fixed bind, e.g. the local registry:
# `make check-ports CHECK_PORTS=$(REGISTRY_PORT)`.
CHECK_PORTS ?= $(INGRESS_HTTP_PORT) $(INGRESS_HTTPS_PORT)

#check-ports: @ Fail early (naming the holder) if a fixed host port is already bound (default: ingress 80/443; override CHECK_PORTS)
check-ports:
	@bash -c '. scripts/lib.sh && check_ports $(CHECK_PORTS)'

#check-toolchain-alignment: @ Fail (naming the file) if the kubectl/kind versions mirrored across Makefile, .mise.toml, Dockerfile and cloud-init disagree, or a pin is missing
check-toolchain-alignment:
	@./scripts/check-toolchain-alignment.sh

#check-act-runner: @ Fail if ci.yml's runs-on labels differ from the label ci-run maps to the act image (ACT_UBUNTU_VERSION)
check-act-runner:
	@LABELS=$$(grep -hE '^[[:space:]]*runs-on:' .github/workflows/ci.yml | sed -E 's/^[[:space:]]*runs-on:[[:space:]]*([^[:space:]#]*).*/\1/' | sort -u | tr '\n' ' ' | sed 's/ $$//'); \
	if [ "$$LABELS" != "$(ACT_RUNNER_LABEL)" ]; then \
		echo "ERROR: .github/workflows/ci.yml runs-on labels [$$LABELS] != ci-run's act mapping [$(ACT_RUNNER_LABEL)] (from ACT_UBUNTU_VERSION=$(ACT_UBUNTU_VERSION)). act would skip the unmapped jobs and exit 0 — move both together."; \
		exit 1; fi; \
	echo "act runner label OK ($(ACT_RUNNER_LABEL))."

#static-check: @ Composite quality gate (alignment + lint + test + secrets + trivy + mermaid-lint + diagrams-check)
static-check: check-env check-toolchain-alignment check-act-runner lint test secrets trivy-fs trivy-config mermaid-lint diagrams-check
	@echo "Static check passed."

#ci: @ Full local CI pipeline (static-check + renovate-validate)
ci: static-check renovate-validate
	@echo "Local CI pipeline passed."

#ci-run: @ Run GitHub Actions workflow locally via act (static-check only; docker + e2e are tag-only, so `act push` skips them — run `make image-test` / `make e2e` directly to exercise those)
ci-run: deps-tools deps-docker check-act-runner
	@docker container prune -f 2>/dev/null || true
	@# Random artifact port + dir so concurrent ci-run invocations from other
	@# projects don't collide on act's host-global defaults (34567, /tmp/act-artifacts).
	@# --pull=false: act force-pulls the runner image by default; on Docker's
	@# containerd image store (this host) re-pulling while a container references
	@# the layers triggers the snapshotter "RWLayer ... unexpectedly nil" race
	@# (misleading exit 137). Cached image is reused; first run still pulls.
	@# Forward a GitHub token to act so mise's aqua: backends authenticate against
	@# the GitHub release API (60 req/h anonymous → 403 on a cold cache). Derived
	@# from `gh auth token` when unset and passed via the env-only `--secret KEY`
	@# form (never `KEY=value`) so the token never lands in argv (ps/proc leak).
	@ACT_PORT=$$(shuf -i 40000-59999 -n 1); \
	ARTIFACT_PATH=$$(mktemp -d -t act-artifacts.XXXXXX); \
	GITHUB_TOKEN="$${GITHUB_TOKEN:-$$(gh auth token 2>/dev/null || true)}"; export GITHUB_TOKEN; \
	SECRET_FLAG=""; [ -n "$$GITHUB_TOKEN" ] && SECRET_FLAG="--secret GITHUB_TOKEN"; \
	for j in static-check; do \
		echo "==== act push --job $$j ===="; \
		act push --job $$j \
			--container-architecture linux/amd64 \
			--pull=false \
			-P $(ACT_RUNNER_LABEL)=catthehacker/ubuntu:$(ACT_UBUNTU_VERSION) \
			$$SECRET_FLAG \
			--artifact-server-port "$$ACT_PORT" \
			--artifact-server-path "$$ARTIFACT_PATH" || exit 1; \
	done

#install-all: @ Install all (kind cluster, Traefik ingress, cloud-provider-kind LoadBalancer, demo workloads; override with LB=metallb)
install-all: deps
	@./scripts/kind-install-all.sh yes

#install-all-no-demo-workloads: @ Install all (kind cluster, Traefik ingress, cloud-provider-kind LoadBalancer; override with LB=metallb)
install-all-no-demo-workloads: deps
	@./scripts/kind-install-all.sh no

#kind-up: @ docker-compose-style alias for install-all (bring the whole stack up)
kind-up: install-all

#kind-down: @ docker-compose-style alias for kind-destroy (tear the whole stack down)
kind-down: kind-destroy

#lb-cpk: @ Install cloud-provider-kind (primary LoadBalancer — alternative: 'make lb-metallb')
lb-cpk: deps-docker
	@./scripts/kind-add-cloud-provider-kind.sh

#kind-create: @ Create k8s cluster (pinned to KIND_NODE_IMAGE; cluster name = KIND_CLUSTER_NAME)
kind-create: deps
	@KIND_NODE_IMAGE=$(KIND_NODE_IMAGE) ./scripts/kind-create.sh

#create-cluster: @ Alias for kind-create (backwards compatible)
create-cluster: kind-create

#export-cert: @ Export k8s keys (client) and certificates (client, cluster CA)
export-cert: deps
	@./scripts/kind-export-cert.sh

#headlamp-install: @ Install Headlamp (Helm chart 0.43.x) and admin ServiceAccount — successor to the archived kubernetes/dashboard
headlamp-install: deps
	@./scripts/kind-add-headlamp.sh

#headlamp-forward: @ Port-forward Headlamp to http://localhost:8081 and open browser
headlamp-forward: deps
	@./scripts/kind-forward-headlamp.sh

#headlamp-token: @ Print the admin-user token for the Headlamp login screen
headlamp-token: deps
	@./scripts/kind-headlamp-token.sh

#ingress-traefik: @ Install Traefik ingress controller (replaces ingress-nginx which entered retirement Mar 2026)
ingress-traefik: deps
	@./scripts/kind-add-traefik.sh

#ingress-haproxy: @ Opt-in: install HAProxy (haproxytech) as an alternative classic Ingress controller (own LB IP, same apps via ingressClassName: haproxy)
ingress-haproxy: deps
	@./scripts/kind-add-ingress-haproxy.sh

#ingress-nginx: @ Opt-in: install NGINX Inc. (F5 OSS) as an alternative classic Ingress controller (own LB IP, same apps via ingressClassName: nginx)
ingress-nginx: deps
	@./scripts/kind-add-ingress-nginx.sh

#gateway-api-crds: @ Install Kubernetes Gateway API CRDs (experimental channel, pinned)
gateway-api-crds: deps
	@./scripts/kind-add-gateway-api-crds.sh

#gateway-traefik: @ Opt-in: enable Traefik's Gateway API provider + demo HTTPRoutes (see docs/gateway-api-ingress.md)
gateway-traefik: deps
	@./scripts/kind-add-gateway-traefik.sh

#gateway-istio: @ Opt-in: install Istio as another Gateway API controller routing to the same apps (see docs/gateway-api-ingress.md)
gateway-istio: deps
	@./scripts/kind-add-gateway-istio.sh

#gateway-nginx: @ Opt-in: install NGINX Gateway Fabric as another Gateway API controller routing to the same apps (see docs/gateway-api-ingress.md)
gateway-nginx: deps
	@./scripts/kind-add-gateway-nginx.sh

#gateway-contour: @ Opt-in: install Project Contour (Gateway provisioner) as another Gateway API controller routing to the same apps (see docs/gateway-api-ingress.md)
gateway-contour: deps
	@./scripts/kind-add-gateway-contour.sh

#gateway-envoy: @ Opt-in: install Envoy Gateway (CNCF) as another Gateway API controller routing to the same apps (see docs/gateway-api-ingress.md)
gateway-envoy: deps
	@./scripts/kind-add-gateway-envoy.sh

#gateway-kgateway: @ Opt-in: install kgateway (CNCF, formerly Gloo OSS) as another Gateway API controller routing to the same apps (see docs/gateway-api-ingress.md)
gateway-kgateway: deps
	@./scripts/kind-add-gateway-kgateway.sh

#gateway-kong: @ Opt-in: install Kong (KIC, unmanaged Gateway) as another Gateway API controller routing to the same apps (see docs/gateway-api-ingress.md)
gateway-kong: deps
	@./scripts/kind-add-gateway-kong.sh

#cilium-cluster: @ Opt-in: create a DEDICATED KinD cluster with Cilium (CNI-integrated) Gateway API + demo HTTPRoute on a Node-IPAM LB IP (separate cluster — Cilium must be the CNI; see docs/gateway-api-ingress.md)
cilium-cluster: deps
	@KIND_NODE_IMAGE=$(KIND_NODE_IMAGE) ./scripts/kind-cilium-cluster.sh

#cilium-cluster-destroy: @ Delete the dedicated Cilium cluster created by 'make cilium-cluster'
cilium-cluster-destroy:
	@kind delete cluster --name "$${CILIUM_CLUSTER_NAME:-cilium}"

#cert-manager: @ Opt-in: install cert-manager + a local self-signed CA (local-ca ClusterIssuer); exports lab-ca.crt for trusted HTTPS (no -k). See README "HTTPS with a locally-trusted CA"
cert-manager: deps
	@./scripts/kind-add-cert-manager.sh

#tls: @ Opt-in: trusted HTTPS on the default Traefik classic Ingress (*.localdev.me, local-CA cert). Run 'make cert-manager' first
tls: deps
	@./scripts/kind-add-tls.sh

#tls-all: @ Opt-in: trusted HTTPS on every installed Gateway API controller via per-LB-IP *.sslip.io certs. Run 'make cert-manager' (+ gateway-* targets) first
tls-all: deps
	@./scripts/kind-add-tls-all.sh

#lb-metallb: @ Install MetalLB load balancer (alternative to 'make lb-cpk'; use LB=metallb with install-all)
lb-metallb: deps
	@./scripts/kind-add-metallb.sh

#metrics-server: @ Install metrics-server for kubectl top / HPA
metrics-server: deps
	@./scripts/kind-add-metrics-server.sh

#kube-prometheus-stack: @ Install kube-prometheus-stack (Prometheus + Grafana + Alertmanager)
kube-prometheus-stack: deps
	@./scripts/kind-add-kube-prometheus-stack.sh

#nfs-incluster: @ Install in-cluster NFS server + csi-driver-nfs (RWX, no host config)
nfs-incluster: deps
	@./scripts/kind-add-nfs-incluster.sh

#nfs-host-setup: @ Configure HOST as NFS server (Ubuntu/Debian, requires sudo)
nfs-host-setup:
	@./scripts/kind-add-nfs-host-setup.sh

#nfs-host-provisioner: @ Install csi-driver-nfs + StorageClass pointing at host NFS (pass NFS_SERVER=<ip>)
nfs-host-provisioner: deps
	@if [ -z "$(NFS_SERVER)" ]; then echo "Error: NFS_SERVER=<ip> required. Example: make nfs-host-provisioner NFS_SERVER=192.168.1.27"; exit 1; fi
	@./scripts/kind-add-nfs-host-provisioner.sh $(NFS_SERVER) $(if $(NFS_PATH),$(NFS_PATH),)

#deploy-app-ingress-localhost: @ Deploy httpd with Ingress at http://demo.localdev.me/
deploy-app-ingress-localhost: deps
	@./scripts/kind-deploy-app-ingress-localhost.sh

#deploy-app-helloweb: @ Deploy helloweb
deploy-app-helloweb: deps
	@./scripts/kind-deploy-app-helloweb.sh

#deploy-app-golang-hello-world-web: @ Deploy golang-hello-world-web app
deploy-app-golang-hello-world-web: deps
	@./scripts/kind-deploy-app-golang-hello-world-web.sh

#deploy-app-foo-bar-service: @ Deploy foo-bar-service app
deploy-app-foo-bar-service: deps
	@./scripts/kind-deploy-app-foo-bar-service.sh

#image-build: @ Build kubectl-test Docker image
image-build: deps-docker
	@docker build --build-arg KUBECTL_VERSION=$(KUBECTL_VERSION) -f ./images/Dockerfile -t kubectl-test .

#image-test: @ Verify kubectl-test image runs and kubectl is available inside it
image-test: image-build
	@docker run --rm kubectl-test kubectl version --client >/dev/null
	@echo "kubectl-test image runtime check passed."

#registry: @ Create a KinD cluster wired to a local Docker registry (localhost:5001)
registry: deps
	@./scripts/kind-with-registry.sh

#registry-test: @ Push hello-app:2.0 to the local registry and deploy it (run after 'make registry')
registry-test: deps
	@./scripts/test-registry.sh

#vm-up: @ Launch Ubuntu VM via Multipass with the full stack pre-provisioned (NAME=kind-host)
vm-up: deps-multipass
	@./scripts/vm-up.sh $(if $(NAME),$(NAME),) $(if $(CPUS),$(CPUS),) $(if $(MEMORY),$(MEMORY),) $(if $(DISK),$(DISK),)

#vm-down: @ Stop, delete and purge the VM (NAME=kind-host)
vm-down: deps-multipass
	@./scripts/vm-down.sh $(if $(NAME),$(NAME),)

#vm-ssh: @ Open an interactive shell inside the VM (NAME=kind-host)
vm-ssh: deps-multipass
	@./scripts/vm-ssh.sh $(if $(NAME),$(NAME),)

#vm-install-all: @ Run 'make install-all' inside the VM (NAME=kind-host)
vm-install-all: deps-multipass
	@./scripts/vm-install-all.sh $(if $(NAME),$(NAME),)

#renovate-validate: @ Validate renovate.json configuration
renovate-validate: deps-renovate
	@npx --yes --package renovate -- renovate-config-validator

#kind-destroy: @ Delete k8s cluster + clean up cloud-provider-kind sidecars
kind-destroy: deps
	@./scripts/kind-delete.sh

#delete-cluster: @ Alias for kind-destroy (backwards compatible)
delete-cluster: kind-destroy

#e2e: @ Bring up the full stack and run the body-asserting smoke test (fresh-checkout convenience)
e2e: install-all e2e-smoke

#e2e-smoke: @ Smoke-test deployed services on an already-running cluster (no install)
e2e-smoke: deps
	@./scripts/e2e-smoke.sh

#vulncheck: @ Alias for trivy-fs (portfolio-standard target name)
vulncheck: trivy-fs

#clean: @ Tear down cluster and remove generated scratch artifacts (certs, tokens)
clean:
	@./scripts/kind-delete.sh 2>/dev/null || true
	@rm -f client.crt client.key client.pfx cluster-ca.crt headlamp-admin-token.txt

.PHONY: help check-act-runner deps deps-tools deps-docker deps-multipass deps-renovate \
	lint test secrets trivy-fs trivy-config vulncheck mermaid-lint check-env check-ports check-toolchain-alignment static-check ci ci-run \
	install-all install-all-no-demo-workloads kind-up kind-down \
	lb-cpk lb-metallb kind-create create-cluster export-cert \
	headlamp-install headlamp-forward headlamp-token ingress-traefik \
	gateway-api-crds gateway-traefik gateway-istio gateway-nginx gateway-contour gateway-envoy gateway-kgateway gateway-kong \
	ingress-haproxy ingress-nginx \
	cilium-cluster cilium-cluster-destroy \
	cert-manager tls tls-all \
	metrics-server kube-prometheus-stack \
	nfs-incluster nfs-host-setup nfs-host-provisioner \
	deploy-app-ingress-localhost deploy-app-helloweb \
	deploy-app-golang-hello-world-web deploy-app-foo-bar-service \
	image-build image-test registry registry-test renovate-validate \
	kind-destroy delete-cluster \
	e2e e2e-smoke clean diagrams diagrams-check diagrams-warnings diagrams-clean diagrams-drawio \
	vm-up vm-down vm-ssh vm-install-all
