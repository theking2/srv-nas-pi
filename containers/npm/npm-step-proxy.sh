#!/usr/bin/env bash
#
# npm-step-proxy.sh
# 1. Issues a certificate from step-ca (`step ca certificate`)
# 2. Uploads it to Nginx Proxy Manager as a custom certificate (API)
# 3. Creates a proxy host that uses that certificate and an access list
#
# NPM serves every proxy host on all its listeners, including the WAN
# forward (9080/9443). Without an access list a LAN-only name is reachable
# from the internet by sending its Host header. So every host gets the
# access list ACCESS_LIST (default "LAN only"); "-a none" makes a public
# host on purpose.
#
# Every parameter can be given as env var, as flag, or is asked interactively
# (with a default in brackets). Use -y to accept all defaults non-interactively.
#
# Requires: step, curl, jq
#
# Env / flags:
#   DOMAINS        -d  comma-separated domain names; first one is the CN
#   FWD_HOST       -H  upstream host/IP
#   FWD_PORT       -p  upstream port
#   FWD_SCHEME     -s  http | https
#   NPM_URL        -u  NPM admin API base URL
#   NPM_EMAIL      -e  NPM admin e-mail (no default: env, flag or prompt)
#   NPM_PASSWORD       NPM admin password (env or prompt only)
#   CA_URL             step-ca URL (default: from `step` defaults.json)
#   CA_ROOT            path to root CA cert (default: from `step` defaults.json)
#   PROVISIONER        step-ca provisioner name (default: asks / step default)
#   PROVISIONER_PWFILE file with the provisioner password (default: step prompts)
#   NOT_AFTER          cert validity, e.g. 720h (default 720h)
#   OUT_DIR            where cert/key are stored (default ./certs)
#   ACCESS_LIST    -a  name of an NPM access list (default "LAN only"),
#                      or "none" for a host reachable from everywhere
#   WEBSOCKETS         true|false   (default true)
#   BLOCK_EXPLOITS     true|false   (default true)
#   CACHING            true|false   (default false)
#   HSTS               true|false   (default false)
#   FORCE_SSL          true|false   (default true)
#   INSECURE_NPM       true  -> curl -k for a self-signed NPM endpoint
#   ENABLE_RENEWAL -n  true (default) | -n disables. Enables
#                      <RENEW_UNIT>@<npm-cert-id>.service on this host
#   RENEW_UNIT         systemd template name (default npm-cert-renew)

set -euo pipefail

# ---------- defaults ----------
: "${NPM_URL:=https://npm.kingma}"
: "${NPM_EMAIL:=}"
: "${ACCESS_LIST:=LAN only}"
: "${FWD_SCHEME:=http}"
: "${FWD_PORT:=80}"
: "${NOT_AFTER:=720h}"
: "${OUT_DIR:=./certs}"
: "${WEBSOCKETS:=true}"
: "${BLOCK_EXPLOITS:=true}"
: "${CACHING:=false}"
: "${HSTS:=false}"
: "${FORCE_SSL:=true}"
: "${INSECURE_NPM:=false}"
: "${ENABLE_RENEWAL:=true}"
: "${RENEW_UNIT:=npm-cert-renew}"
: "${DOMAINS:=}"
: "${FWD_HOST:=}"
: "${CA_URL:=}"
: "${CA_ROOT:=}"
: "${PROVISIONER:=}"
: "${PROVISIONER_PWFILE:=}"
: "${NPM_PASSWORD:=}"
ASSUME_YES=false

usage() { awk 'NR>1 && /^#/ {sub(/^# ?/,""); print; next} NR>1 {exit}' "$0"; exit "${1:-0}"; }

while getopts "d:H:p:s:u:e:a:nyh" opt; do
  case $opt in
    n) ENABLE_RENEWAL=false ;;
    d) DOMAINS=$OPTARG ;;
    H) FWD_HOST=$OPTARG ;;
    p) FWD_PORT=$OPTARG ;;
    s) FWD_SCHEME=$OPTARG ;;
    u) NPM_URL=$OPTARG ;;
    e) NPM_EMAIL=$OPTARG ;;
    a) ACCESS_LIST=$OPTARG ;;
    y) ASSUME_YES=true ;;
    h) usage 0 ;;
    *) usage 1 ;;
  esac
done

for bin in step curl jq; do
  command -v "$bin" >/dev/null || { echo "missing dependency: $bin" >&2; exit 1; }
done

# ask VAR "Prompt" [secret]  -- keeps current value as default; skips prompt with -y
ask() {
  local var=$1 prompt=$2 secret=${3:-} cur=${!1:-} reply
  if $ASSUME_YES && [[ -n $cur ]]; then return; fi
  if $ASSUME_YES; then echo "$var is required (-y given, no default)" >&2; exit 1; fi
  if [[ $secret == secret ]]; then
    read -r -s -p "$prompt: " reply; echo
  else
    read -r -p "$prompt${cur:+ [$cur]}: " reply
  fi
  printf -v "$var" '%s' "${reply:-$cur}"
  [[ -n ${!var} ]] || { echo "$var must not be empty" >&2; exit 1; }
}

ask DOMAINS  "Domain names (comma-separated, first = CN)"
ask FWD_HOST "Forward host/IP"
ask FWD_PORT "Forward port"
ask FWD_SCHEME "Forward scheme (http/https)"
ask NPM_URL  "NPM URL"
ask NPM_EMAIL "NPM e-mail"
ask ACCESS_LIST "Access list (name in NPM, or 'none' for public)"
[[ -n $NPM_PASSWORD ]] || ask NPM_PASSWORD "NPM password" secret

NPM_URL=${NPM_URL%/}
IFS=',' read -r -a DOMAIN_ARR <<<"${DOMAINS// /}"
CN=${DOMAIN_ARR[0]}
SAFE_CN=${CN//\*/_wildcard}
CRT="$OUT_DIR/$SAFE_CN/$SAFE_CN.crt"
KEY="$OUT_DIR/$SAFE_CN/$SAFE_CN.key"
mkdir -p "$OUT_DIR/$SAFE_CN"
chmod 700 "$OUT_DIR/$SAFE_CN"

# ---------- NPM API helper ----------
CURL_OPTS=(-sS)
[[ $INSECURE_NPM == true ]] && CURL_OPTS+=(-k)
BODY=$(mktemp); trap 'rm -f "$BODY"' EXIT

# api METHOD PATH [curl args...]  -> prints body, exits on HTTP >= 400
api() {
  local method=$1 path=$2; shift 2
  local code
  code=$(curl "${CURL_OPTS[@]}" -o "$BODY" -w '%{http_code}' -X "$method" \
        ${TOKEN:+-H "Authorization: Bearer $TOKEN"} "$@" "$NPM_URL/api$path")
  if (( code >= 400 )); then
    echo "NPM API $method $path -> HTTP $code" >&2
    jq -r '.error.message // .' "$BODY" >&2 || cat "$BODY" >&2
    exit 1
  fi
  cat "$BODY"
}

# ---------- 1. login ----------
echo ">> NPM login"
TOKEN=$(api POST /tokens -H 'Content-Type: application/json' \
  -d "$(jq -n --arg i "$NPM_EMAIL" --arg s "$NPM_PASSWORD" '{identity:$i,secret:$s}')" \
  | jq -r .token)
[[ -n $TOKEN && $TOKEN != null ]] || { echo "login failed" >&2; exit 1; }

# ---------- 2. access list (checked before anything is created) ----------
if [[ ${ACCESS_LIST,,} == none ]]; then
  ACL_ID=0
  echo "!! no access list: ${DOMAIN_ARR[*]} will be reachable from the internet too" >&2
else
  ACL_ID=$(api GET /nginx/access-lists \
    | jq -r --arg n "$ACCESS_LIST" '[.[] | select(.name == $n)][0].id // empty')
  if [[ -z $ACL_ID ]]; then
    echo "access list '$ACCESS_LIST' not found in NPM." >&2
    echo "Create it under Access Lists (e.g. allow 192.168.111.0/26, deny all)," >&2
    echo "or pass -a none for a host that is public on purpose. Nothing was created." >&2
    exit 1
  fi
  echo ">> access list '$ACCESS_LIST' (id $ACL_ID)"
fi

# ---------- 3. step ca certificate ----------
step_args=(ca certificate "$CN" "$CRT" "$KEY" --force --not-after "$NOT_AFTER")
for d in "${DOMAIN_ARR[@]:1}"; do step_args+=(--san "$d"); done
[[ -n $CA_URL ]]             && step_args+=(--ca-url "$CA_URL")
[[ -n $CA_ROOT ]]            && step_args+=(--root "$CA_ROOT")
[[ -n $PROVISIONER ]]        && step_args+=(--provisioner "$PROVISIONER")
[[ -n $PROVISIONER_PWFILE ]] && step_args+=(--provisioner-password-file "$PROVISIONER_PWFILE")

echo ">> step ${step_args[*]}"
step "${step_args[@]}"
chmod 600 "$KEY"

# ---------- 4. custom certificate ----------
NICE_NAME="step-ca: $CN"
echo ">> create custom certificate '$NICE_NAME'"
CERT_ID=$(api POST /nginx/certificates -H 'Content-Type: application/json' \
  -d "$(jq -n --arg n "$NICE_NAME" '{provider:"other",nice_name:$n}')" | jq -r .id)

echo ">> upload certificate (id $CERT_ID)"
api POST "/nginx/certificates/$CERT_ID/upload" \
  --form-string "nice_name=$NICE_NAME" \
  -F "certificate=@$CRT" \
  -F "certificate_key=@$KEY" >/dev/null

# ---------- 5. proxy host ----------
echo ">> create proxy host for ${DOMAIN_ARR[*]}"
PAYLOAD=$(jq -n \
  --argjson domains "$(printf '%s\n' "${DOMAIN_ARR[@]}" | jq -R . | jq -s .)" \
  --arg scheme "$FWD_SCHEME" --arg host "$FWD_HOST" --argjson port "$FWD_PORT" \
  --argjson cert "$CERT_ID" \
  --argjson ws "$WEBSOCKETS" --argjson bx "$BLOCK_EXPLOITS" --argjson cache "$CACHING" \
  --argjson hsts "$HSTS" --argjson force "$FORCE_SSL" --argjson acl "$ACL_ID" \
  '{
     domain_names: $domains,
     forward_scheme: $scheme,
     forward_host: $host,
     forward_port: $port,
     certificate_id: $cert,
     ssl_forced: $force,
     http2_support: true,
     hsts_enabled: $hsts,
     hsts_subdomains: false,
     block_exploits: $bx,
     caching_enabled: $cache,
     allow_websocket_upgrade: $ws,
     access_list_id: $acl,
     advanced_config: "",
     enabled: true,
     meta: {letsencrypt_agree: false, dns_challenge: false},
     locations: []
   }')
HOST_ID=$(api POST /nginx/proxy-hosts -H 'Content-Type: application/json' -d "$PAYLOAD" | jq -r .id)

# ---------- 6. renewal via systemd template unit on the docker host ----------
if [[ $ENABLE_RENEWAL == true ]]; then
  UNIT="$RENEW_UNIT@$CERT_ID.service"
  SUDO=""; [[ $EUID -ne 0 ]] && SUDO="sudo"
  if command -v systemctl >/dev/null && systemctl cat "$RENEW_UNIT@.service" >/dev/null 2>&1; then
    echo ">> enable + start $UNIT"
    $SUDO systemctl daemon-reload
    $SUDO systemctl enable --now "$UNIT"
  else
    echo "!! template unit $RENEW_UNIT@.service not found on this host -- renewal not enabled." >&2
    echo "   On the docker host run: systemctl enable --now $UNIT" >&2
  fi
fi

echo
echo "Done."
echo "  cert  : $CRT"
echo "  key   : $KEY"
echo "  NPM   : certificate id $CERT_ID, proxy host id $HOST_ID"
echo "  access: ${ACCESS_LIST} (id $ACL_ID)"
echo "  URL   : https://$CN -> $FWD_SCHEME://$FWD_HOST:$FWD_PORT"
