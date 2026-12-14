#!/usr/bin/env bash
# Production deploy steps — run after pulling new code on the prod server.
#
# Invoked automatically by .githooks/post-merge after `git pull` / `git merge`,
# gated on APP_ENV=prod. Can also be run manually: `./scripts/deploy.sh`.

set -euo pipefail

cd "$(dirname "$0")/.."

# Symfony reads APP_ENV from .env.local at runtime, but the shell (and git
# hooks) don't — so fall back to parsing it out when it's not in the env.
if [ -z "${APP_ENV:-}" ] && [ -f .env.local ]; then
    APP_ENV=$(grep -E '^\s*APP_ENV\s*=' .env.local | tail -1 \
        | sed -E "s/^\s*APP_ENV\s*=\s*//; s/^[\"']//; s/[\"']$//")
fi

if [ "${APP_ENV:-}" != "prod" ]; then
    echo "[deploy] APP_ENV is '${APP_ENV:-unset}', not 'prod' — refusing to run."
    echo "[deploy] Set APP_ENV=prod (in .env.local or the shell) before running deploy."
    exit 1
fi

if [ -z "${PHP_BINARY:-}" ] && [ -f .env.local ]; then
    PHP_BINARY=$(sed -nE 's/^[[:space:]]*PHP_BINARY[[:space:]]*=[[:space:]]*(.*)/\1/p' .env.local \
        | tail -1 | sed -E "s/^[\"']//; s/[\"']$//")
fi

if ! php_binary=$(command -v "${PHP_BINARY:-php}") || [ ! -f "$php_binary" ] || [ ! -x "$php_binary" ]; then
    echo "[deploy] PHP_BINARY is not an executable: ${PHP_BINARY:-php}" >&2
    exit 1
fi

if [ -z "${COMPOSER_BINARY:-}" ] && [ -f .env.local ]; then
    COMPOSER_BINARY=$(sed -nE 's/^[[:space:]]*COMPOSER_BINARY[[:space:]]*=[[:space:]]*(.*)/\1/p' .env.local \
        | tail -1 | sed -E "s/^[\"']//; s/[\"']$//")
fi

if [ -n "${COMPOSER_BINARY:-}" ]; then
    if [[ "$COMPOSER_BINARY" = *.phar ]] && [ -r "$COMPOSER_BINARY" ]; then
        composer_command=("$php_binary" "$COMPOSER_BINARY")
    elif command -v "$COMPOSER_BINARY" >/dev/null 2>&1; then
        composer_command=("$COMPOSER_BINARY")
    else
        echo "[deploy] COMPOSER_BINARY is not an executable or readable PHAR: $COMPOSER_BINARY" >&2
        exit 1
    fi
elif command -v composer >/dev/null 2>&1; then
    composer_command=(composer)
elif [ -f "$HOME/composer.phar" ]; then
    composer_command=("$php_binary" "$HOME/composer.phar")
else
    echo "[deploy] Composer not found on PATH or at $HOME/composer.phar." >&2
    exit 1
fi

echo "[deploy] Installing PHP dependencies (no dev, optimized autoloader)..."
"${composer_command[@]}" install --no-dev --optimize-autoloader --no-interaction

echo "[deploy] Running database migrations..."
"$php_binary" bin/console doctrine:migrations:migrate --no-interaction --allow-no-migration

echo "[deploy] Building (clears cache, compiles assets)..."
"${composer_command[@]}" run-script build

echo
echo "[deploy] Done."
echo "[deploy] If the messenger worker (messenger:consume) is running under"
echo "[deploy] systemd / supervisor / similar, restart it now so it picks up"
echo "[deploy] the new code. Example:"
echo "[deploy]   sudo systemctl restart contacts-sync-worker"
