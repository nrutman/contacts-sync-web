#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/../.." && pwd)
temp_dir=$(mktemp -d)
trap '/bin/rm -rf "$temp_dir"' EXIT

mkdir -p "$temp_dir/app/scripts" "$temp_dir/bin" "$temp_dir/home with spaces"
cp "$repo_root/scripts/deploy.sh" "$temp_dir/app/scripts/deploy.sh"
ln -s "$(command -v dirname)" "$temp_dir/bin/dirname"
ln -s "$(command -v sed)" "$temp_dir/bin/sed"
ln -s "$(command -v tail)" "$temp_dir/bin/tail"

cat > "$temp_dir/bin/php" <<'STUB'
#!/bin/bash
printf '%s' "${0##*/}" >> "$DEPLOY_TEST_LOG"
printf ' <%s>' "$@" >> "$DEPLOY_TEST_LOG"
printf '\n' >> "$DEPLOY_TEST_LOG"
if [ "${FAIL_INSTALL:-0}" = 1 ] && [[ " $* " == *' install '* ]]; then
    exit 42
fi
STUB
chmod +x "$temp_dir/bin/php"

export HOME="$temp_dir/home with spaces"
export PATH="$temp_dir/bin"
export APP_ENV=prod
export DEPLOY_TEST_LOG="$temp_dir/commands.log"
unset COMPOSER_BINARY PHP_BINARY
printf 'APP_ENV=prod\n' > "$temp_dir/app/.env.local"

assert_log() {
    local actual
    actual=$(< "$DEPLOY_TEST_LOG")
    if [ "$actual" != "$1" ]; then
        printf 'Unexpected command log:\n%s\n' "$actual" >&2
        exit 1
    fi
}

# An installed executable takes precedence over an available PHAR.
: > "$HOME/composer.phar"
/bin/cp "$temp_dir/bin/php" "$temp_dir/bin/composer"
/bin/bash "$temp_dir/app/scripts/deploy.sh" > "$temp_dir/output"
assert_log 'composer <install> <--no-dev> <--optimize-autoloader> <--no-interaction>
php <bin/console> <doctrine:migrations:migrate> <--no-interaction> <--allow-no-migration>
composer <run-script> <build>'
printf 'PASS: Composer executable preferred\n'

# Shell configuration takes precedence over both PATH and .env.local.
/bin/cp "$temp_dir/bin/php" "$HOME/custom composer"
printf 'COMPOSER_BINARY=/missing/from/dotenv\n' > "$temp_dir/app/.env.local"
: > "$DEPLOY_TEST_LOG"
COMPOSER_BINARY="$HOME/custom composer" /bin/bash "$temp_dir/app/scripts/deploy.sh" > "$temp_dir/output"
assert_log 'custom composer <install> <--no-dev> <--optimize-autoloader> <--no-interaction>
php <bin/console> <doctrine:migrations:migrate> <--no-interaction> <--allow-no-migration>
custom composer <run-script> <build>'
printf 'PASS: Shell executable overrides dotenv and PATH\n'

# The PHAR need not be executable, and its quoted path remains one argument.
: > "$HOME/custom composer.phar"
printf 'COMPOSER_BINARY="%s"\n' "$HOME/custom composer.phar" > "$temp_dir/app/.env.local"
: > "$DEPLOY_TEST_LOG"
/bin/bash "$temp_dir/app/scripts/deploy.sh" > "$temp_dir/output"
assert_log "php <$HOME/custom composer.phar> <install> <--no-dev> <--optimize-autoloader> <--no-interaction>
php <bin/console> <doctrine:migrations:migrate> <--no-interaction> <--allow-no-migration>
php <$HOME/custom composer.phar> <run-script> <build>"
printf 'PASS: Dotenv PHAR overrides PATH and preserves spaces\n'

/bin/cp "$temp_dir/bin/php" "$HOME/custom php"
printf 'COMPOSER_BINARY="%s"\nPHP_BINARY=\x27%s\x27\n' "$HOME/custom composer.phar" "$HOME/custom php" > "$temp_dir/app/.env.local"
: > "$DEPLOY_TEST_LOG"
/bin/bash "$temp_dir/app/scripts/deploy.sh" > "$temp_dir/output"
assert_log "custom php <$HOME/custom composer.phar> <install> <--no-dev> <--optimize-autoloader> <--no-interaction>
custom php <bin/console> <doctrine:migrations:migrate> <--no-interaction> <--allow-no-migration>
custom php <$HOME/custom composer.phar> <run-script> <build>"
printf 'PASS: Dotenv PHP path with spaces runs PHAR and migrations\n'

/bin/cp "$temp_dir/bin/php" "$temp_dir/bin/php85"
: > "$DEPLOY_TEST_LOG"
PHP_BINARY=php85 /bin/bash "$temp_dir/app/scripts/deploy.sh" > "$temp_dir/output"
assert_log "php85 <$HOME/custom composer.phar> <install> <--no-dev> <--optimize-autoloader> <--no-interaction>
php85 <bin/console> <doctrine:migrations:migrate> <--no-interaction> <--allow-no-migration>
php85 <$HOME/custom composer.phar> <run-script> <build>"
printf 'PASS: Shell PHP command overrides dotenv PHP\n'

for invalid_php in 'php; exit 0' '/missing/php' "$HOME" "$HOME/custom composer.phar"; do
    : > "$DEPLOY_TEST_LOG"
    if PHP_BINARY="$invalid_php" /bin/bash "$temp_dir/app/scripts/deploy.sh" > "$temp_dir/output" 2>&1; then
        printf 'Invalid PHP override unexpectedly succeeded: %s\n' "$invalid_php" >&2
        exit 1
    fi
    assert_log ''
    [[ $(< "$temp_dir/output") == *'PHP_BINARY is not an executable'* ]]
    printf 'PASS: Invalid PHP rejected before Composer: %s\n' "$invalid_php"
done

printf 'COMPOSER_BINARY="%s"\n' "$HOME/custom composer.phar" > "$temp_dir/app/.env.local"
: > "$DEPLOY_TEST_LOG"
if COMPOSER_BINARY='composer; exit 0' /bin/bash "$temp_dir/app/scripts/deploy.sh" > "$temp_dir/output" 2>&1; then
    printf 'Invalid override unexpectedly succeeded\n' >&2
    exit 1
fi
assert_log ''
[[ $(< "$temp_dir/output") == *'COMPOSER_BINARY is not an executable or readable PHAR'* ]]
printf 'PASS: Invalid override fails without shell evaluation or fallback\n'

printf 'APP_ENV=prod\n' > "$temp_dir/app/.env.local"
/bin/rm "$temp_dir/bin/composer"
: > "$DEPLOY_TEST_LOG"
/bin/bash "$temp_dir/app/scripts/deploy.sh" > "$temp_dir/output"
assert_log "php <$HOME/composer.phar> <install> <--no-dev> <--optimize-autoloader> <--no-interaction>
php <bin/console> <doctrine:migrations:migrate> <--no-interaction> <--allow-no-migration>
php <$HOME/composer.phar> <run-script> <build>"
printf 'PASS: PHAR fallback preserves paths with spaces\n'

: > "$DEPLOY_TEST_LOG"
PHP_BINARY="$HOME/custom php" /bin/bash "$temp_dir/app/scripts/deploy.sh" > "$temp_dir/output"
assert_log "custom php <$HOME/composer.phar> <install> <--no-dev> <--optimize-autoloader> <--no-interaction>
custom php <bin/console> <doctrine:migrations:migrate> <--no-interaction> <--allow-no-migration>
custom php <$HOME/composer.phar> <run-script> <build>"
printf 'PASS: Home PHAR fallback uses configured PHP\n'

: > "$DEPLOY_TEST_LOG"
if FAIL_INSTALL=1 /bin/bash "$temp_dir/app/scripts/deploy.sh" > "$temp_dir/output" 2>&1; then
    printf 'Failed install unexpectedly succeeded\n' >&2
    exit 1
fi
assert_log "php <$HOME/composer.phar> <install> <--no-dev> <--optimize-autoloader> <--no-interaction>"
printf 'PASS: Failed install prevents migrations and build\n'

/bin/rm "$HOME/composer.phar"
: > "$DEPLOY_TEST_LOG"
if /bin/bash "$temp_dir/app/scripts/deploy.sh" > "$temp_dir/output" 2>&1; then
    printf 'Missing Composer unexpectedly succeeded\n' >&2
    exit 1
fi
assert_log ''
[[ $(< "$temp_dir/output") == *'Composer not found'* ]]
printf 'PASS: Missing Composer fails before deployment\n'

if APP_ENV=dev /bin/bash "$temp_dir/app/scripts/deploy.sh" > "$temp_dir/output" 2>&1; then
    printf 'Non-production deployment unexpectedly succeeded\n' >&2
    exit 1
fi
assert_log ''
printf 'PASS: Non-production environment rejected\n'
