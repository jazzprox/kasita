#!/usr/bin/env bash
# Deploy the web app built by GitHub Actions (.github/workflows/web.yml):
# fetch the web-dist branch, put it in server/web, rebuild the container.
# The server never runs `flutter build web` itself (dart2js needs >1.5 GB RAM).
set -euo pipefail
cd "$(dirname "$0")/.."
git fetch -q origin web-dist
built=$(git show origin/web-dist:BUILD_COMMIT)
echo "web-dist was built from ${built:0:7} (main is $(git rev-parse --short origin/main))"
tmp=$(mktemp -d)
git archive origin/web-dist | tar -x -C "$tmp"
find server/web -mindepth 1 ! -name .gitkeep -delete
cp -r "$tmp"/. server/web/ && rm -rf "$tmp" server/web/BUILD_COMMIT
scripts/deploy-vps.sh   # Kasita runs on kasita-vps since 2026-12-17
# Static files (canvaskit.wasm, main.dart.js, assets) are cached at Cloudflare's edge for a day by a Cache Rule;
# purge this host so the new build is served at once. Token: ~/.config/pokesync-ddns/cf_token (Cache Purge).
curl -fsS -X POST -H "Authorization: Bearer $(cat ~/.config/pokesync-ddns/cf_token)" -H "Content-Type: application/json" \
  "https://api.cloudflare.com/client/v4/zones/cc2b39940bfd392e6952921ea911fb10/purge_cache" \
  -d '{"hosts":["kasita.jazzproxy.com"]}' >/dev/null && echo "Cloudflare cache purged for kasita.jazzproxy.com"
