#!/usr/bin/env bash
# Sets up the Edgegap side of the EdgegapAllocator module through the Edgegap API, no dashboard needed:
#   registry -> short-lived credentials -> docker push -> app + app version (with the port the allocator waits for)
#
#   export EDGEGAP_API_TOKEN="token <your API token>"      # console: User Settings > Tokens
#   scripts/edgegap-setup.sh --image my-server:local
#
# Options: --image <local docker image>   linux/amd64 dedicated server image (omit: only registry + app are created)
#          --app <name>      default: ugs-matchmaker-app          (EdgegapAllocator.cs ApplicationName)
#          --version <name>  default: UTC YYYYMMDD-HHMM            (EdgegapAllocator.cs VersionName)
#          --port <number>   default: 7777
#          --port-name <n>   default: gameport                     (EdgegapAllocator.cs PortName)
#          --protocol <p>    default: UDP  (TCP, UDP, TCP/UDP, WS, WSS)
# Idempotent: reuses the registry and app; an existing version gets the new image tag.
# Requires curl, jq, docker.
set -euo pipefail

APP="ugs-matchmaker-app"; VERSION="$(date -u +%Y%m%d-%H%M)"; PORT=7777; PORT_NAME="gameport"; PROTO="UDP"; IMAGE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --image) IMAGE="$2"; shift 2;; --app) APP="$2"; shift 2;; --version) VERSION="$2"; shift 2;;
    --port) PORT="$2"; shift 2;; --port-name) PORT_NAME="$2"; shift 2;; --protocol) PROTO="$2"; shift 2;;
    *) echo "Unknown option $1" >&2; exit 1;;
  esac
done
[ -n "${EDGEGAP_API_TOKEN:-}" ] || { echo 'Set EDGEGAP_API_TOKEN (the value starts with "token ").' >&2; exit 1; }
AUTH="$EDGEGAP_API_TOKEN"; case "$AUTH" in token\ *|Bearer\ *) ;; *) AUTH="token $AUTH";; esac
API="${EDGEGAP_API_URL:-https://api.edgegap.com}"

call() { # method path [json]  -> prints body, sets STATUS
  local out; out="$(curl -sS -w '\n%{http_code}' -X "$1" "$API$2" -H "authorization: $AUTH" -H 'content-type: application/json' ${3:+-d "$3"})"
  STATUS="${out##*$'\n'}"; BODY="${out%$'\n'*}"
}
need() { case " $2 " in *" $STATUS "*) ;; *) echo "$1 -> $STATUS ${BODY:0:300}" >&2; exit 1;; esac; }

call POST /v3/container-registry; need "POST /v3/container-registry" "200 201 409"
if [ "$STATUS" = 409 ]; then call GET /v3/container-registry; need "GET /v3/container-registry" "200"; fi
HOST="$(jq -r '.registry_host // "registry.edgegap.com"' <<<"$BODY")"; PROJECT="$(jq -r '.project' <<<"$BODY")"
echo "Registry: $HOST/$PROJECT"

ICON="iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
call POST /v1/app "$(jq -nc --arg n "$APP" --arg i "$ICON" '{name:$n,is_active:true,image:$i}')"; need "POST /v1/app" "200 201 409"
echo "App: $APP"

if [ -z "$IMAGE" ]; then echo "No --image given: registry and app are ready; run again with --image to push and create the version."; exit 0; fi

call POST /v3/container-registry/short-lived-credentials '{"label":"ugs-allocator-setup"}'; need "short-lived credentials" "200 201"
CRED_ID="$(jq -r .id <<<"$BODY")"; CRED_USER="$(jq -r .username <<<"$BODY")"; CRED_SECRET="$(jq -r .secret <<<"$BODY")"
cleanup() { call DELETE "/v3/container-registry/short-lived-credentials/$CRED_ID" || true; docker logout "$HOST" >/dev/null 2>&1 || true; }
trap cleanup EXIT
REMOTE="$HOST/$PROJECT/$APP:$VERSION"
docker tag "$IMAGE" "$REMOTE"
for attempt in 1 2 3 4; do # new credentials can take a few seconds to be accepted
  printf '%s' "$CRED_SECRET" | docker login "$HOST" --username "$CRED_USER" --password-stdin >/dev/null && docker push "$REMOTE" && break
  [ "$attempt" = 4 ] && { echo "docker push failed" >&2; exit 1; }
  sleep 5
done

TAGS="$(jq -nc --arg t "$VERSION" --arg i "$PROJECT/$APP" '{docker_tag:$t,docker_image:$i}')"
call PATCH "/v1/app/$APP/version/$VERSION" "$TAGS"
if [ "$STATUS" = 404 ]; then
  BODYREQ="$(jq -nc --arg n "$VERSION" --arg h "$HOST" --arg t "$VERSION" --arg i "$PROJECT/$APP" --arg pn "$PORT_NAME" --arg pr "$PROTO" --argjson p "$PORT" \
    '{name:$n,is_active:true,docker_repository:$h,registry_profile:"Edgegap",docker_tag:$t,docker_image:$i,req_cpu:256,req_memory:512,req_video:0,max_duration:30,ports:[{port:$p,protocol:$pr,to_check:true,tls_upgrade:false,name:$pn}]}')"
  call POST "/v1/app/$APP/version" "$BODYREQ"; need "POST version" "200 201"
else need "PATCH version" "200"; fi
echo "Version: $VERSION"
echo
echo "Set these constants in modules/EdgegapAllocator/Project/EdgegapAllocator.cs:"
echo "  ApplicationName = \"$APP\"; VersionName = \"$VERSION\"; PortName = \"$PORT_NAME\";"
echo "Then store your token as the Unity secret EDGEGAP_API_TOKEN (with the 'token ' prefix)."
