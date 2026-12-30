#!/usr/bin/env bats
# kind-create.sh / kind-install-all.sh must FAIL when `kind create cluster`
# fails. Regression of record (2026-12-26/27/30): a failed :443 bind left
# "Create cluster" green and surfaced as an unrelated Headlamp/Traefik error.
# Run via `make test` (bats). Stubs stand in for kind/docker/kubectl; no cluster.

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    STUBS="$BATS_TEST_TMPDIR/bin"
    mkdir -p "$STUBS"
    cat > "$STUBS/kind" <<'STUB'
#!/usr/bin/env bash
if [ "$1 $2" = "create cluster" ]; then
    echo "STUB kind create cluster"
    exit "${STUB_KIND_RC:-0}"
fi
exit 0
STUB
    printf '#!/usr/bin/env bash\necho "STUB docker $*"\n' > "$STUBS/docker"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$STUBS/kubectl"
    chmod +x "$STUBS"/*
    export PATH="$STUBS:$PATH"
    # The port preflight is lib.bats' subject; port 0 is never listening.
    export INGRESS_HTTP_PORT=0 INGRESS_HTTPS_PORT=0
}

@test "kind-create: a failed 'kind create cluster' fails the script" {
    STUB_KIND_RC=1 run "$REPO/scripts/kind-create.sh"
    [[ "$output" == *"STUB kind create cluster"* ]]
    [ "$status" -ne 0 ]
    [[ "$output" == *"failed to create kind cluster"* ]]
}

@test "kind-create: a successful create still exits 0 and lists containers" {
    STUB_KIND_RC=0 run "$REPO/scripts/kind-create.sh"
    [ "$status" -eq 0 ]
    [[ "$output" == *"STUB docker container ls"* ]]
    [[ "$output" != *"failed to create kind cluster"* ]]
}

@test "kind-install-all: stops at a failed cluster create" {
    # Run a copy so the later install steps are recording stubs, not real ones.
    local tree="$BATS_TEST_TMPDIR/tree" s
    mkdir -p "$tree/scripts"
    cp "$REPO/scripts/kind-install-all.sh" "$tree/scripts/"
    for s in kind-export-cert kind-add-cloud-provider-kind kind-add-headlamp kind-add-traefik; do
        printf '#!/usr/bin/env bash\necho "REACHED %s"\n' "$s" > "$tree/scripts/$s.sh"
    done
    printf '#!/usr/bin/env bash\necho "CREATE rc=$CREATE_RC"; exit "$CREATE_RC"\n' > "$tree/scripts/kind-create.sh"
    chmod +x "$tree"/scripts/*.sh

    CREATE_RC=1 LB=cpk run "$tree/scripts/kind-install-all.sh" no
    [[ "$output" == *"CREATE rc=1"* ]]
    [ "$status" -ne 0 ]
    [[ "$output" != *"REACHED"* ]]

    # Positive control: the same tree proceeds when create succeeds.
    CREATE_RC=0 LB=cpk run "$tree/scripts/kind-install-all.sh" no
    [[ "$output" == *"REACHED kind-add-traefik"* ]]
}
