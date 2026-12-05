#!/usr/bin/env bash
# Reconciles homelab.oidc.clients with the Pocket ID admin API.
#
# The static API key, client definitions and secret paths are supplied by
# pocket-id-clients.service. Client secrets are read from their sops paths at
# runtime and never enter the Nix store.

set -euo pipefail

# All four are supplied by pocket-id-clients.service.
api="${POCKET_ID_API_URL:-}"
clients_file="${POCKET_ID_CLIENTS_FILE:-}"
api_key_file="${POCKET_ID_API_KEY_FILE:-}"
state_dir="${STATE_DIRECTORY:-}"
if [[ -z "$api" || -z "$clients_file" || -z "$api_key_file" || -z "$state_dir" ]]; then
  echo "POCKET_ID_API_URL, POCKET_ID_CLIENTS_FILE, POCKET_ID_API_KEY_FILE and STATE_DIRECTORY are required" >&2
  exit 1
fi
api="${api%/}"

api_key=$(tr -d '\n' < "$api_key_file")
if [[ -z "$api_key" ]]; then
  echo "Pocket ID static API key file is empty" >&2
  exit 1
fi

tmp=$(mktemp)
auth_file=$(mktemp)
trap 'rm -f "$tmp" "$auth_file"' EXIT
# Keep the admin key out of curl's argv (and therefore /proc/<pid>/cmdline).
printf 'X-API-KEY: %s\n' "$api_key" > "$auth_file"
auth=(-H "@$auth_file")

# Pocket ID starts just before this unit; give it a few seconds to answer.
ready=false
for _ in {1..30}; do
  # -g: the bracketed pagination key would otherwise be read as a curl glob.
  status=$(curl -g -sS -o /dev/null -w '%{http_code}' "${auth[@]}" "$api/api/oidc/clients?pagination[limit]=1" || true)
  case "$status" in
    200)
      ready=true
      break
      ;;
    401 | 403)
      echo "Pocket ID rejected the static API key (HTTP $status)" >&2
      exit 1
      ;;
    *) sleep 1 ;;
  esac
done
if [[ "$ready" != true ]]; then
  echo "Pocket ID API did not become ready at $api" >&2
  exit 1
fi

mapfile -t client_ids < <(jq -r '.[].id' "$clients_file")
for id in "${client_ids[@]}"; do
  client=$(jq -c --arg id "$id" '.[] | select(.id == $id)' "$clients_file")
  if [[ -z "$client" ]]; then
    echo "Client definition for $id disappeared while provisioning" >&2
    exit 1
  fi

  desired=$(jq -c '{
    name,
    callbackURLs: .callbackUrls,
    logoutCallbackURLs: .logoutCallbackUrls,
    launchURL: .launchUrl,
    isPublic,
    pkceEnabled,
    skipConsent
  }' <<<"$client")

  status=$(curl -sS -o "$tmp" -w '%{http_code}' "${auth[@]}" "$api/api/oidc/clients/$id")
  case "$status" in
    200)
      # Pocket ID 2.19.3 has PUT, not PATCH, for the client update; the DTO is
      # a full update and the omitted fields are reset to their defaults.
      curl -fsS -X PUT "${auth[@]}" -H 'Content-Type: application/json' \
        --data "$desired" "$api/api/oidc/clients/$id" >/dev/null
      ;;
    404)
      create=$(jq -c --arg id "$id" '. + {id: $id}' <<<"$desired")
      curl -fsS -X POST "${auth[@]}" -H 'Content-Type: application/json' \
        --data "$create" "$api/api/oidc/clients" >/dev/null
      ;;
    *)
      echo "Unexpected HTTP $status while ensuring client $id" >&2
      cat "$tmp" >&2
      exit 1
      ;;
  esac

  if [[ "$(jq -r '.isPublic' <<<"$client")" == true ]]; then
    continue
  fi

  secret_file=$(jq -r '.secretFile' <<<"$client")
  if [[ -z "$secret_file" || "$secret_file" == null ]]; then
    echo "Client $id is confidential but has no secretFile" >&2
    exit 1
  fi
  if [[ ! -r "$secret_file" ]]; then
    echo "Client secret file for $id is not readable by pocket-id-clients: $secret_file" >&2
    echo "The unit runs as root without CAP_DAC_OVERRIDE, so the file must be" >&2
    echo "root-owned (owner = \"root\"; use group = \"<app>\" and mode = \"0440\"" >&2
    echo "when the app also reads it directly)." >&2
    exit 1
  fi

  secret=$(tr -d '\n' < "$secret_file")
  if [[ -z "$secret" ]]; then
    echo "Client secret file for $id is empty" >&2
    exit 1
  fi

  hash=$(printf '%s' "$secret" | sha256sum | cut -d' ' -f1)
  state_file="$state_dir/$id.sha256"
  secrets=$(curl -fsS "${auth[@]}" "$api/api/oidc/clients/$id/secrets")
  # Pocket ID only keeps the first four characters in clear text.
  prefix=${secret:0:4}

  if [[ "$(cat "$state_file" 2>/dev/null || true)" == "$hash" ]] \
    && jq -e --arg prefix "$prefix" 'any(.[]; .prefix == $prefix)' <<<"$secrets" >/dev/null; then
    continue
  fi

  created=$(jq -n --arg secret "$secret" '{secret: $secret}' \
    | curl -fsS -X POST "${auth[@]}" -H 'Content-Type: application/json' \
        --data @- "$api/api/oidc/clients/$id/secrets")
  keep=$(jq -r '.id' <<<"$created")

  mapfile -t secret_ids < <(jq -r --arg keep "$keep" '.[] | select(.id != $keep) | .id' <<<"$secrets")
  for secret_id in "${secret_ids[@]}"; do
    curl -fsS -X DELETE "${auth[@]}" "$api/api/oidc/clients/$id/secrets/$secret_id" >/dev/null
  done

  printf '%s' "$hash" > "$state_file"
done
