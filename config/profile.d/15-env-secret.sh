#!/bin/sh
#
# 15-env-secret.sh - Encrypted Secret Environment Variables (SOPS + age)
#
# Debug output can be enabled and will be written to $HOME/ENV_DEBUG
# when that file exists.
#
# Decrypts config/secrets/env-secret.sops.sh with SOPS (using an age key) and
# evals the result so that sensitive environment variables (API tokens,
# passwords, ...) can live in the dotfiles repository without ever being
# committed in plaintext. The encrypted payload is safe to push; the plaintext
# exists only in this shell's memory.
#
# !! LOAD ORDER IS LOAD-BEARING - DO NOT RENUMBER THIS FILE !!
# The "15-" prefix is deliberate. sops and age are installed into $HOME/bin or
# $HOME/.local/bin, which only reach PATH once 10-path.sh has run. Renaming
# this file to "06-" (or anything below 10) would make `command -v sops` fail
# on exactly the machines where it is installed, and because this loader
# degrades silently the breakage would be invisible. It must also stay below
# 20-functions.sh. (sh/profile sources profile.d/*.sh in lexical order.)
# No path construction in 10-path.sh depends on a secret value; if a future
# secret must influence PATH, use a ~/.paths.d entry rather than moving this
# loader earlier.
#
# Responsibilities:
# 1. Resolve the sops (and age) executables: first from PATH, then from an
#    explicit list of absolute fallback directories, because PATH can be
#    unusual (non-login `ssh host command`, cron-like environments, or
#    otherwise missing $HOME/.local/bin).
# 2. Discover the age private key file (path only - key material is never
#    read or printed here) and export SOPS_AGE_KEY_FILE.
# 3. Decrypt to stdout, check the exit status, syntax-check the output, and
#    only then eval it. No temp files, no plaintext cache.
#
# Never fails a shell:
# If sops is missing, the key is missing, the payload is missing, or decryption
# fails for any reason, this file emits nothing, leaves the environment
# untouched, and returns success. The reason is recorded in $HOME/ENV_DEBUG
# when debugging is enabled - that file is the only diagnostic.
#
# Fallback tool directories (probed in order after PATH fails):
#   $HOME/bin  $HOME/.local/bin  /opt/homebrew/bin  /usr/local/bin
#
# Age key file candidates (first readable wins; a pre-exported
# SOPS_AGE_KEY_FILE, SOPS_AGE_KEY or SOPS_AGE_KEY_CMD is always honored):
#   ${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/keys.txt
#   $HOME/.config/sops/age/keys.txt
#   $HOME/Library/Application Support/sops/age/keys.txt   (macOS sops default)
#
# On age: sops decrypts age recipients with the age Go library compiled into
# sops; it does not exec the `age` binary (checked against sops 3.13.3 - it
# decrypts with `age` absent from PATH). So a missing `age` binary is NOT
# fatal here; it is resolved and recorded for diagnostics only. (age-keygen is
# needed by scripts/secrets.sh keygen, not by this loader.)
#
# Payload format:
# The payload is a sops "binary" store: JSON on disk wrapping the original
# shell text in one encrypted blob. It is decrypted with
#   sops decrypt --input-type json --output-type binary FILE
# which returns the original `export FOO="value"` lines byte-for-byte. (A
# dotenv/yaml store would re-serialise the values and not round-trip shell.)
#
# Variables Set:
# - SOPS_AGE_KEY_FILE: when a key file was discovered
# - Whatever `export` lines the encrypted payload contains
#
# Variables Honored:
# - ENV_SECRET_FILE: override the payload path (used for testing)
# - DOTFILES_DIR: from 00-platform.sh (falls back to $HOME/.dotfiles)
# - OS, DistroBasedOn, MAJOR_REV, MACH, PLATFORM_ID: from 00-platform.sh,
#   logged only
#
# Dependencies:
# - 00-platform.sh (platform variables), 05-env.sh (XDG_CONFIG_HOME),
#   10-path.sh (PATH) - all earlier in the load order
# - sops (required at runtime, optional for the shell to start)
#
# Design Philosophy:
# - POSIX sh only (sourced by sh, bash and zsh): no bashisms, no `local`, no
#   process substitution, no unquoted word-splitting of variables (zsh does
#   not split), and safe under `set -u`.
# - Every external command is guarded with `command -v`/`[ -x ]`.
# - Single-pass `while :; do ... break; done` block so every skip path shares
#   one cleanup section instead of nesting or using a non-portable top-level
#   `return`.
# - Every helper variable is prefixed `es_` and unset at the end.
#
# Author: Jeff Putsch
# Part of: dotfiles configuration system
# Location: config/profile.d/15-env-secret.sh
#

# Setup debugging if ENV_DEBUG file exists
# Remember if ENV_DEBUG was already set
was_env_debug_set=
[ -n "${ENV_DEBUG-}" ] && was_env_debug_set=1

if [ -f "$HOME/ENV_DEBUG" ]; then
    ENV_DEBUG=1
    echo "15-env-secret.sh: Starting secret environment configuration" >> "$HOME/ENV_DEBUG"
fi

es_file="${ENV_SECRET_FILE:-${DOTFILES_DIR:-$HOME/.dotfiles}/config/secrets/env-secret.sops.sh}"
es_sops=
es_sops_from=
es_age=
es_age_from=
es_key_ok=
es_out=
es_rc=0

# Breadcrumbs that explain the most common "installed but not found" failures.
# PATH at entry is the evidence that 10-path.sh already ran (see header).
[ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: PATH at entry=${PATH-}" >> "$HOME/ENV_DEBUG"
[ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: Platform OS=${OS-} DistroBasedOn=${DistroBasedOn-} MAJOR_REV=${MAJOR_REV-} MACH=${MACH-} PLATFORM_ID=${PLATFORM_ID-}" >> "$HOME/ENV_DEBUG"
[ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: 10-path.sh branch: manual (\$HOME/.local/bin is NOT added to PATH here)" >> "$HOME/ENV_DEBUG"

while :; do
    # --- Payload -----------------------------------------------------------
    if [ ! -f "$es_file" ]; then
        [ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: Skipping: encrypted payload not found: $es_file" >> "$HOME/ENV_DEBUG"
        break
    fi
    if [ ! -r "$es_file" ]; then
        [ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: Skipping: encrypted payload not readable: $es_file" >> "$HOME/ENV_DEBUG"
        break
    fi

    # --- Resolve sops: PATH first, then the explicit fallback directories ---
    es_sops=$(command -v sops 2>/dev/null) || es_sops=
    if [ -n "$es_sops" ] && [ -x "$es_sops" ]; then
        es_sops_from=PATH
    else
        es_sops=
        for es_dir in "$HOME/bin" "$HOME/.local/bin" /opt/homebrew/bin /usr/local/bin; do
            if [ -x "$es_dir/sops" ]; then
                es_sops="$es_dir/sops"
                es_sops_from=fallback
                break
            fi
        done
    fi
    if [ -z "$es_sops" ]; then
        [ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: Skipping: sops not found on PATH or in fallback dirs (\$HOME/bin \$HOME/.local/bin /opt/homebrew/bin /usr/local/bin)" >> "$HOME/ENV_DEBUG"
        break
    fi
    [ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: Resolved sops=$es_sops (from $es_sops_from)" >> "$HOME/ENV_DEBUG"

    # --- Resolve age (diagnostic only; sops does not exec it) ---------------
    es_age=$(command -v age 2>/dev/null) || es_age=
    if [ -n "$es_age" ] && [ -x "$es_age" ]; then
        es_age_from=PATH
    else
        es_age=
        for es_dir in "$HOME/bin" "$HOME/.local/bin" /opt/homebrew/bin /usr/local/bin; do
            if [ -x "$es_dir/age" ]; then
                es_age="$es_dir/age"
                es_age_from=fallback
                break
            fi
        done
    fi
    if [ -n "$es_age" ]; then
        [ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: Resolved age=$es_age (from $es_age_from)" >> "$HOME/ENV_DEBUG"
    else
        [ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: age binary not found (not required: sops decrypts with its built-in age library)" >> "$HOME/ENV_DEBUG"
    fi

    # --- Age key discovery (path only; key material is never read) ----------
    if [ -n "${SOPS_AGE_KEY_FILE-}" ]; then
        if [ -r "$SOPS_AGE_KEY_FILE" ]; then
            es_key_ok=1
            [ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: Using pre-set SOPS_AGE_KEY_FILE=$SOPS_AGE_KEY_FILE" >> "$HOME/ENV_DEBUG"
        else
            [ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: Skipping: pre-set SOPS_AGE_KEY_FILE not readable: $SOPS_AGE_KEY_FILE" >> "$HOME/ENV_DEBUG"
            break
        fi
    elif [ -n "${SOPS_AGE_KEY-}" ] || [ -n "${SOPS_AGE_KEY_CMD-}" ]; then
        es_key_ok=1
        [ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: Using pre-set SOPS_AGE_KEY/SOPS_AGE_KEY_CMD" >> "$HOME/ENV_DEBUG"
    else
        for es_key in \
            "${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/keys.txt" \
            "$HOME/.config/sops/age/keys.txt" \
            "$HOME/Library/Application Support/sops/age/keys.txt"; do
            if [ -r "$es_key" ]; then
                SOPS_AGE_KEY_FILE="$es_key"
                export SOPS_AGE_KEY_FILE
                es_key_ok=1
                [ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: Discovered age key file: $es_key" >> "$HOME/ENV_DEBUG"
                break
            fi
        done
    fi
    if [ -z "$es_key_ok" ]; then
        [ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: Skipping: no age key file found (looked in \${XDG_CONFIG_HOME:-\$HOME/.config}/sops/age/keys.txt, \$HOME/.config/sops/age/keys.txt, \$HOME/Library/Application Support/sops/age/keys.txt)" >> "$HOME/ENV_DEBUG"
        break
    fi

    # --- Decrypt (stdout only; stderr discarded so a clean shell stays clean)
    # `&& ... || ...` keeps a failing substitution from tripping `set -e`.
    es_out=$("$es_sops" decrypt --input-type json --output-type binary "$es_file" 2>/dev/null) && es_rc=0 || es_rc=$?
    if [ "$es_rc" -ne 0 ] || [ -z "$es_out" ]; then
        if [ -n "${ENV_DEBUG-}" ]; then
            echo "15-env-secret.sh: Skipping: decrypt failed (exit $es_rc, or empty output); sops said:" >> "$HOME/ENV_DEBUG"
            # Re-run keeping only stderr; stdout (plaintext) goes to /dev/null.
            "$es_sops" decrypt --input-type json --output-type binary "$es_file" 2>&1 >/dev/null | sed 's/^/    /' >> "$HOME/ENV_DEBUG"
        fi
        break
    fi

    # --- Validate before eval: a syntax error must not half-populate env ----
    if ! printf '%s\n' "$es_out" | sh -n 2>/dev/null; then
        [ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: Skipping: decrypted payload failed sh -n syntax check (nothing was eval'd)" >> "$HOME/ENV_DEBUG"
        break
    fi

    # --- Apply ---------------------------------------------------------------
    eval "$es_out" || { [ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: eval of payload returned non-zero" >> "$HOME/ENV_DEBUG"; }
    [ -n "${ENV_DEBUG-}" ] && echo "15-env-secret.sh: Applied encrypted environment ($(printf '%s\n' "$es_out" | grep -c '^[[:space:]]*export[[:space:]]') export lines)" >> "$HOME/ENV_DEBUG"
    break
done

# Final debug output
if [ -n "${ENV_DEBUG-}" ]; then
    echo "15-env-secret.sh: Secret environment configuration completed" >> "$HOME/ENV_DEBUG"
    # Unset ENV_DEBUG if we set it in this script
    [ -z "$was_env_debug_set" ] && unset ENV_DEBUG
fi

# Do not leave plaintext or helpers lying around in the shell
unset es_out es_rc es_file es_sops es_sops_from es_age es_age_from es_key es_key_ok es_dir
unset was_env_debug_set
