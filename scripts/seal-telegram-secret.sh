#!/usr/bin/env bash
# Stores the Telegram bot token and chat id for Alertmanager as a SealedSecret.
#
#   ./scripts/seal-telegram-secret.sh
#
# It asks for the two values, checks them against Telegram by sending one test
# message, encrypts them with the cluster's Sealed Secrets key and writes
#   platform/monitoring/manifests/alertmanager-telegram.sealedsecret.yaml
# Only that encrypted file is meant to be committed. The values themselves are
# never written to the repository, the shell history or the process list.
#
# Optional environment variables:
#   CONTEXT               kubectl context of the cluster (default: kind-orderflow)
#   OUT                   output file (default: the path above)
#   SKIP_TELEGRAM_CHECK   set to 1 to seal without contacting Telegram
set -euo pipefail

CONTEXT="${CONTEXT:-kind-orderflow}"
cd "$(dirname "$0")/.."
OUT="${OUT:-platform/monitoring/manifests/alertmanager-telegram.sealedsecret.yaml}"

read -r -s -p "Telegram bot token (input is hidden): " TOKEN
echo
read -r -p "Telegram chat id (negative for a group): " CHAT_ID

if ! [[ "$TOKEN" =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]]; then
  echo "That does not look like a bot token (expected <digits>:<letters>)." >&2
  exit 1
fi
if ! [[ "$CHAT_ID" =~ ^-?[0-9]+$ ]]; then
  echo "The chat id must be a whole number." >&2
  exit 1
fi

if [ "${SKIP_TELEGRAM_CHECK:-0}" != "1" ]; then
  echo "==> Sending a test message"
  # The request is passed to curl on standard input, so the token does not
  # show up in the process list.
  response="$(curl --silent --show-error --config - <<EOF
url = "https://api.telegram.org/bot${TOKEN}/sendMessage"
data-urlencode = "chat_id=${CHAT_ID}"
data-urlencode = "text=orderflow: this chat will receive alerts from Alertmanager."
EOF
  )"
  if ! grep -q '"ok":true' <<<"$response"; then
    echo "Telegram rejected it: ${response}" >&2
    echo "Check the token, that the bot was added to the chat, and the chat id." >&2
    exit 1
  fi
  echo "    delivered: check the chat"
fi

echo "==> Sealing for cluster context '${CONTEXT}'"
workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT
chmod 700 "$workdir"
printf '%s' "$TOKEN" > "$workdir/bot-token"
printf '%s' "$CHAT_ID" > "$workdir/chat-id"

kubectl --context "$CONTEXT" create secret generic alertmanager-telegram \
  --namespace monitoring \
  --from-file=bot-token="$workdir/bot-token" \
  --from-file=chat-id="$workdir/chat-id" \
  --dry-run=client --output yaml \
  | kubeseal --context "$CONTEXT" --format yaml > "$OUT"

kubeseal --context "$CONTEXT" --validate < "$OUT"
echo "Wrote ${OUT}"
