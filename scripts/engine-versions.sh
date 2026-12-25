# Shared by provisioning and packaging. Update pnpm's digest with its version.
LO_KIT_VER="${LO_KIT_VER:-0.2.5}"
PNPM_VER="${PNPM_VER:-10.34.9}"
PNPM_SHA256="${PNPM_SHA256:-7e8a946108e7baab119e51d27c24d6178b46545422643dbc91e34e2f1ee32e0f}"

verify_pnpm() {
  [[ "$PNPM_SHA256" =~ ^[a-f0-9]{64}$ ]] || return 1
  printf '%s  %s\n' "$PNPM_SHA256" "$1" | sha256sum -c -
}
