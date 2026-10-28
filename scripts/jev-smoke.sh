#!/usr/bin/env bash
# One live Jev call, using the same credential order as the app:
#   OPENCODE_API_KEY -> OPENROUTER_API_KEY -> TYPESAFE_API_KEY -> OpenCode's stored credentials
#
# It prints the answer or the carrier's error. It never prints the key.
set -euo pipefail

endpoint="https://opencode.ai/inference/systemone/v1/systemone"
model="jev-1.13"
carrier="OpenCode"
key="${OPENCODE_API_KEY:-}"
# Attribution headers OpenRouter asks for; other carriers ignore unknown headers, so they are always
# sent rather than branching the request (and bash 3.2 treats an empty array as unbound under `set -u`).
attribution=(-H "HTTP-Referer: https://github.com/jkudish/jev-browser" -H "X-Title: CrabScape")

if [[ -z "$key" && -n "${OPENROUTER_API_KEY:-}" ]]; then
  endpoint="https://openrouter.ai/api/alpha/decisions"
  model="~typesafe/jev-latest"
  carrier="OpenRouter"
  key="$OPENROUTER_API_KEY"
fi

if [[ -z "$key" && -n "${TYPESAFE_API_KEY:-}" ]]; then
  endpoint="https://api.typesafe.ai/v1/systemone"
  model="jev-latest"
  carrier="TypeSafe"
  key="$TYPESAFE_API_KEY"
fi

if [[ -z "$key" ]]; then
  key=$(python3 - <<'PY'
import json, os
path = os.path.expanduser("~/.local/share/opencode/auth.json")
try:
    store = json.load(open(path))
except Exception:
    raise SystemExit(0)
for name in ("opencode", "opencode-go"):
    value = (store.get(name) or {}).get("key") or ""
    if value.strip():
        print(value)
        break
PY
)
fi

if [[ -z "$key" ]]; then
  echo "No Jev key found. Set OPENCODE_API_KEY, sign in to OpenCode, set OPENROUTER_API_KEY, or set TYPESAFE_API_KEY." >&2
  exit 2
fi

echo "carrier: $carrier ($endpoint, $model)" >&2

curl -sS --fail-with-body -m 30 "$endpoint" \
  -H "Authorization: Bearer $key" \
  -H "Content-Type: application/json" \
  "${attribution[@]}" \
  -d "{\"model\":\"$model\",\"state\":\"A page about espresso.\",\"questions\":{\"is_coffee\":{\"type\":\"noul\",\"instructions\":\"Is this page about coffee?\"}}}"
echo
