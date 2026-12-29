#!/usr/bin/env bash
#
# npm-lan-only.sh
# Attach the NPM access list "LAN only" to every proxy host whose names all end in
# ".kingma" (the LAN names), so they are no longer reachable from the internet by
# sending their Host header to the WAN forward.
#
# Safe by default: without -y it only prints what it would change (dry run).
# Before changing anything it saves the current proxy hosts to a JSON file.
# Hosts that already have an access list are left alone. Public names (anything
# ending in .kingma.ch, .king.ma, ...) are never touched. Re-running is harmless.
#
# Requires: curl, jq
#
# Env / flags:
#   NPM_URL        -u  NPM admin API base URL (default https://npm.kingma)
#   NPM_EMAIL      -e  NPM admin e-mail (env, flag or prompt)
#   NPM_PASSWORD       NPM admin password (env or prompt only, never a flag)
#   ACCESS_LIST    -a  access list name (default "LAN only")
#   SUFFIX         -s  name suffix that marks a LAN host (default ".kingma")
#   INSECURE_NPM       true -> curl -k for a self-signed NPM endpoint
#   -c                 create the access list if it does not exist
#                      (allow 192.168.111.0/26, deny all, no authorization)
#   -y                 apply the changes (default: dry run)
#   -f                 also replace an access list that is already set
#   -h                 help

set -euo pipefail

: "${NPM_URL:=https://npm.kingma}"
: "${NPM_EMAIL:=}"
: "${NPM_PASSWORD:=}"
: "${ACCESS_LIST:=LAN only}"
: "${SUFFIX:=.kingma}"
: "${INSECURE_NPM:=false}"
LAN_CIDR=192.168.111.0/26
APPLY=false; CREATE=false; FORCE=false

usage() { awk 'NR>1 && /^#/ {sub(/^# ?/,""); print; next} NR>1 {exit}' "$0"; exit "${1:-0}"; }

while getopts "u:e:a:s:cyfh" opt; do
  case $opt in
    u) NPM_URL=$OPTARG ;;
    e) NPM_EMAIL=$OPTARG ;;
    a) ACCESS_LIST=$OPTARG ;;
    s) SUFFIX=$OPTARG ;;
    c) CREATE=true ;;
    y) APPLY=true ;;
    f) FORCE=true ;;
    h) usage 0 ;;
    *) usage 1 ;;
  esac
done

for bin in curl jq; do
  command -v "$bin" >/dev/null || { echo "missing: $bin" >&2; exit 1; }
done

CURL_OPTS=(-sS)
[[ $INSECURE_NPM == true ]] && CURL_OPTS+=(-k)
BODY=$(mktemp); trap 'rm -f "$BODY"' EXIT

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

# ---------- login ----------
[[ -n $NPM_EMAIL ]] || read -r -p "NPM e-mail: " NPM_EMAIL
if [[ -z $NPM_PASSWORD ]]; then read -r -s -p "NPM password: " NPM_PASSWORD; echo; fi
TOKEN=$(api POST /tokens -H 'Content-Type: application/json' \
  -d "$(jq -n --arg i "$NPM_EMAIL" --arg s "$NPM_PASSWORD" '{identity:$i,secret:$s}')" | jq -r .token)
unset NPM_PASSWORD
[[ -n $TOKEN && $TOKEN != null ]] || { echo "login failed" >&2; exit 1; }

# ---------- access list ----------
ACLS=$(api GET /nginx/access-lists)
ACL_ID=$(jq -r --arg n "$ACCESS_LIST" '[.[] | select(.name == $n)][0].id // empty' <<<"$ACLS")
if [[ -z $ACL_ID ]]; then
  if [[ $CREATE == true && $APPLY == true ]]; then
    ACL_ID=$(api POST /nginx/access-lists -H 'Content-Type: application/json' -d "$(jq -n \
      --arg n "$ACCESS_LIST" --arg c "$LAN_CIDR" \
      '{name:$n, satisfy_any:false, pass_auth:false, items:[],
        clients:[{address:$c,directive:"allow"},{address:"all",directive:"deny"}]}')" | jq -r .id)
    echo "created access list \"$ACCESS_LIST\" (id $ACL_ID): allow $LAN_CIDR, deny all"
  elif [[ $CREATE == true ]]; then
    ACL_ID=0
    echo "[dry run] would create access list \"$ACCESS_LIST\": allow $LAN_CIDR, deny all"
  else
    echo "access list \"$ACCESS_LIST\" does not exist." >&2
    if [[ $(jq length <<<"$ACLS") -gt 0 ]]; then
      echo "existing access lists (use one of them with -a '<name>'):" >&2
      jq -r '.[] | "  id \(.id): \(.name)"' <<<"$ACLS" >&2
    else
      echo "there are no access lists yet." >&2
    fi
    echo "or create \"$ACCESS_LIST\" with -c (allow $LAN_CIDR, deny all)." >&2
    exit 1
  fi
else
  echo "access list \"$ACCESS_LIST\" = id $ACL_ID:"
  api GET "/nginx/access-lists/$ACL_ID?expand=clients,items" \
    | jq -r '"  satisfy_any=\(.satisfy_any) pass_auth=\(.pass_auth)", (.clients[]? | "  \(.directive) \(.address)"), (.items[]? | "  user \(.username)")'
fi

# ---------- proxy hosts ----------
HOSTS=$(api GET /nginx/proxy-hosts)
BACKUP="npm-proxy-hosts-$(date +%Y%m%d-%H%M%S).json"
(umask 077; printf '%s\n' "$HOSTS" > "$BACKUP")
echo "current proxy hosts saved to $BACKUP"
echo

# A host is a LAN host when EVERY one of its names ends with $SUFFIX.
mapfile -t ROWS < <(jq -r --arg s "$SUFFIX" '
  .[] | select(all(.domain_names[]; endswith($s)))
  | [.id, (.domain_names | join(",")), .access_list_id, .enabled] | @tsv' <<<"$HOSTS")

changed=0; skipped=0
for row in "${ROWS[@]}"; do
  IFS=$'\t' read -r id names cur enabled <<<"$row"
  if [[ $cur != 0 && $cur != null ]]; then
    if [[ $cur == "$ACL_ID" ]]; then
      printf '  ok       #%-3s %-28s already "%s"\n' "$id" "$names" "$ACCESS_LIST"; skipped=$((skipped+1)); continue
    elif [[ $FORCE != true ]]; then
      printf '  keep     #%-3s %-28s has access list id %s (use -f to replace)\n' "$id" "$names" "$cur"; skipped=$((skipped+1)); continue
    fi
  fi
  if [[ $APPLY != true ]]; then
    printf '  [dry]    #%-3s %-28s -> "%s"\n' "$id" "$names" "$ACCESS_LIST"; changed=$((changed+1)); continue
  fi
  # Send only the editable fields of the host, with the new access list.
  payload=$(jq --argjson acl "$ACL_ID" '
    .[] | select(.id == '"$id"')
    | {domain_names, forward_scheme, forward_host, forward_port, certificate_id,
       ssl_forced, hsts_enabled, hsts_subdomains, http2_support, block_exploits,
       caching_enabled, allow_websocket_upgrade, advanced_config, enabled, meta,
       locations, access_list_id: $acl}' <<<"$HOSTS")
  api PUT "/nginx/proxy-hosts/$id" -H 'Content-Type: application/json' -d "$payload" >/dev/null
  printf '  set      #%-3s %-28s -> "%s"\n' "$id" "$names" "$ACCESS_LIST"; changed=$((changed+1))
done

echo
if [[ $APPLY == true ]]; then
  echo "$changed host(s) changed, $skipped unchanged. Backup: $BACKUP"
else
  echo "dry run: $changed host(s) would change, $skipped unchanged. Run again with -y to apply."
fi
echo "Not touched (public names): $(jq -r --arg s "$SUFFIX" '[.[] | select(all(.domain_names[]; endswith($s)) | not) | .domain_names[]] | join(", ")' <<<"$HOSTS")"
