#!/usr/bin/env bash
# Helper: set or clear Telegram webhooks for the foreman bot
#
# Usage:
#   ./curl-setwebhook.sh set https://bot.your-domain.com <TELEGRAM_BOT_TOKEN>
#   ./curl-setwebhook.sh clear <TELEGRAM_BOT_TOKEN>

set -euo pipefail

ACTION="${1:-}"
DOMAIN="${2:-}"
TOKEN="${3:-}"

if [ "$ACTION" = "clear" ]; then
    [ -z "$TOKEN" ] && { echo "Usage: $0 clear <TOKEN>"; exit 1; }
    echo "Clearing webhook..."
    curl -s "https://api.telegram.org/bot${TOKEN}/deleteWebhook" | jq
    exit 0
fi

if [ "$ACTION" = "set" ]; then
    [ -z "$DOMAIN" ] || [ -z "$TOKEN" ] && { echo "Usage: $0 set <DOMAIN> <TOKEN>"; exit 1; }
    echo "Setting main webhook → ${DOMAIN}/webhook/telegram"
    curl -s "https://api.telegram.org/bot${TOKEN}/setWebhook?url=${DOMAIN}/webhook/telegram" | jq
    echo ""
    echo "Setting callback webhook → ${DOMAIN}/webhook/telegram-callback"
    curl -s "https://api.telegram.org/bot${TOKEN}/setWebhook?url=${DOMAIN}/webhook/telegram-callback?allowed_updates=[\"callback_query\",\"message\"]" | jq
    echo ""
    echo "Verification:"
    curl -s "https://api.telegram.org/bot${TOKEN}/getWebhookInfo" | jq
    exit 0
fi

echo "Usage: $0 {set <DOMAIN> <TOKEN> | clear <TOKEN>}"
exit 1
