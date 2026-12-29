# Shared by provisioning and packaging. Update pnpm's digest with its version.
LO_KIT_VER="${LO_KIT_VER:-0.3.1}"
PNPM_VER="${PNPM_VER:-10.34.10}"
PNPM_SHA256="${PNPM_SHA256:-e1e379211d52c551571212c14ec5def5de6634ca3833e522088ae0ef9b796bc9}"

verify_pnpm() {
  [[ "$PNPM_SHA256" =~ ^[a-f0-9]{64}$ ]] || return 1
  printf '%s  %s\n' "$PNPM_SHA256" "$1" | sha256sum -c -
}
