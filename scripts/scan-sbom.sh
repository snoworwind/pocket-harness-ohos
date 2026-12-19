#!/usr/bin/env bash
# Linux x86_64. Verify the scanner before executing it. Grype verifies its own DB.
set -euo pipefail
cd "$(dirname "$0")/.."
out=dist/security
mkdir -p "$out"
rm -f "$out/sbom.cdx.json" "$out/grype.json" "$out/summary.md"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
version=0.124.0
sha=eac3d7bfde660dcf286c32da3e470e1dd957fe5fe31bf4b32967587b35fb28fe
curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 \
  "https://github.com/anchore/grype/releases/download/v$version/grype_${version}_linux_amd64.tar.gz" \
  -o "$tmp/grype.tar.gz"
echo "$sha  $tmp/grype.tar.gz" | sha256sum -c -
tar -xzf "$tmp/grype.tar.gz" -C "$tmp" grype
export GRYPE_CHECK_FOR_APP_UPDATE=false
"$tmp/grype" db update
export GRYPE_DB_AUTO_UPDATE=false
"$tmp/grype" db status
python3 scripts/sbom.py "$@" --output "$out/sbom.cdx.json"
"$tmp/grype" "sbom:$out/sbom.cdx.json" -o json > "$tmp/grype.json"
mv "$tmp/grype.json" "$out/grype.json"
python3 scripts/sbom-report.py "$out/grype.json" | tee "$out/summary.md"
