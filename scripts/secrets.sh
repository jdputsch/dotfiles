#!/usr/bin/env bash
#
# secrets.sh - Manage the SOPS + age encrypted secret environment file
#
# Helper for config/secrets/env-secret.sops.sh, which config/profile.d/
# 15-env-secret.sh decrypts and evals at shell startup. Run it through make:
#
#   make secrets-keygen   generate this machine's age key, print PUBLIC key
#   make secrets-edit     edit the encrypted file in $EDITOR (creates it from
#                         env-secret.sops.sh.example on first run)
#   make secrets-rekey    re-encrypt to the recipients now in .sops.yaml
#   make secrets-check    doctor: report what works and what does not
#
# Tool resolution:
# make runs this in whatever shell/PATH it provides, so sops/age are resolved
# the same way the shell loader does it: PATH first, then the fallback
# directories $HOME/bin $HOME/.local/bin /opt/homebrew/bin /usr/local/bin.
# `check` prints which one was used, which explains why shell startup can
# disagree with an interactive shell.
#
# This script never prints decrypted values or private keys.
#
# Environment overrides (mainly for testing):
#   ENV_SECRET_FILE         path of the encrypted payload
#   SECRETS_SOPS_CONFIG     path of the .sops.yaml to use
#
# Author: Jeff Putsch
# Part of: dotfiles configuration system
# Location: scripts/secrets.sh
#

set -e

# shellcheck source=../scripts/util.sh
source "$(pwd)/scripts/util.sh"

SECRET_FILE="${ENV_SECRET_FILE:-$(pwd)/config/secrets/env-secret.sops.sh}"
EXAMPLE_FILE="$(pwd)/config/secrets/env-secret.sops.sh.example"
SOPS_CONFIG="${SECRETS_SOPS_CONFIG:-$(pwd)/.sops.yaml}"
FALLBACK_DIRS=("${HOME}/bin" "${HOME}/.local/bin" /opt/homebrew/bin /usr/local/bin)

# Age key file candidates, same order as the shell loader.
key_candidates() {
	printf '%s\n' \
		"${XDG_CONFIG_HOME:-${HOME}/.config}/sops/age/keys.txt" \
		"${HOME}/.config/sops/age/keys.txt" \
		"${HOME}/Library/Application Support/sops/age/keys.txt"
}

# Resolve a tool. Sets RESOLVED_PATH and RESOLVED_FROM (PATH|fallback), or
# leaves both empty when the tool cannot be found.
resolve_tool() {
	local name=$1 p dir
	RESOLVED_PATH=""
	RESOLVED_FROM=""
	p="$(type -P "${name}" 2>/dev/null || true)"
	if [ -n "${p}" ]; then
		RESOLVED_PATH="${p}"
		RESOLVED_FROM="PATH"
		return 0
	fi
	for dir in "${FALLBACK_DIRS[@]}"; do
		if [ -x "${dir}/${name}" ]; then
			RESOLVED_PATH="${dir}/${name}"
			RESOLVED_FROM="fallback"
			return 0
		fi
	done
	return 1
}

# Sets KEY_FILE to the key file in use (path only) or empty.
discover_key() {
	local k
	KEY_FILE=""
	if [ -n "${SOPS_AGE_KEY_FILE:-}" ]; then
		[ -r "${SOPS_AGE_KEY_FILE}" ] && KEY_FILE="${SOPS_AGE_KEY_FILE}"
		return 0
	fi
	while IFS= read -r k; do
		if [ -r "${k}" ]; then
			KEY_FILE="${k}"
			return 0
		fi
	done < <(key_candidates)
	return 0
}

# Common preamble for subcommands that run sops.
require_sops() {
	resolve_tool sops || error "[secrets] sops not found on PATH or in: ${FALLBACK_DIRS[*]}"
	SOPS="${RESOLVED_PATH}"
	discover_key
	[ -n "${KEY_FILE}" ] || [ -n "${SOPS_AGE_KEY:-}" ] || [ -n "${SOPS_AGE_KEY_CMD:-}" ] ||
		error "[secrets] no age key found; run 'make secrets-keygen' first"
	[ -z "${KEY_FILE}" ] || export SOPS_AGE_KEY_FILE="${KEY_FILE}"
	[ -f "${SOPS_CONFIG}" ] || error "[secrets] ${SOPS_CONFIG} not found"
	if grep -q 'REPLACE ME' "${SOPS_CONFIG}" 2>/dev/null; then
		error "[secrets] ${SOPS_CONFIG} still has the REPLACE ME placeholder recipient; add a real public key first"
	fi
}

do_edit() {
	info "[secrets] Edit"
	require_sops
	mkdir -p "$(dirname "${SECRET_FILE}")"
	if [ ! -f "${SECRET_FILE}" ]; then
		[ -f "${EXAMPLE_FILE}" ] || error "[secrets] template ${EXAMPLE_FILE} not found"
		info "[secrets][edit] Creating ${SECRET_FILE} from the example template"
		# --filename-override makes sops match creation_rules against the real
		# destination name rather than the template's. Encrypt to a temp file in
		# the same directory so a failure never leaves a truncated payload.
		tmp="$(mktemp "${SECRET_FILE}.XXXXXX")"
		if ! "${SOPS}" --config "${SOPS_CONFIG}" encrypt --filename-override "${SECRET_FILE}" \
			--input-type binary --output-type json "${EXAMPLE_FILE}" >"${tmp}"; then
			rm -f "${tmp}"
			error "[secrets][edit] could not encrypt the template"
		fi
		mv "${tmp}" "${SECRET_FILE}"
	fi
	"${SOPS}" --config "${SOPS_CONFIG}" edit --input-type binary --output-type binary "${SECRET_FILE}"
}

do_rekey() {
	info "[secrets] Rekey"
	require_sops
	[ -f "${SECRET_FILE}" ] || error "[secrets] ${SECRET_FILE} does not exist; run 'make secrets-edit' first"
	"${SOPS}" --config "${SOPS_CONFIG}" updatekeys --yes --input-type json "${SECRET_FILE}"
}

do_keygen() {
	info "[secrets] Keygen"
	resolve_tool age-keygen || error "[secrets] age-keygen not found on PATH or in: ${FALLBACK_DIRS[*]}"
	local agekeygen="${RESOLVED_PATH}"
	local key="${XDG_CONFIG_HOME}/sops/age/keys.txt"
	if [ -e "${key}" ] || [ -L "${key}" ]; then
		error "[secrets][keygen] ${key} already exists; refusing to overwrite it"
	fi
	(umask 077 && mkdir -p "$(dirname "${key}")" && "${agekeygen}" -o "${key}" 2>/dev/null)
	info "[secrets][keygen] Wrote private key to ${key} (mode 600; never commit or share it)"
	info "[secrets][keygen] Public key (safe to share):"
	"${agekeygen}" -y "${key}"
	info "[secrets][keygen] Next: add the public key above to .sops.yaml with a comment naming this machine,"
	info "[secrets][keygen]       then run 'make secrets-rekey' on a machine that can already decrypt."
}

# One report line: status, label, detail. Tracks overall health.
CHECK_FAILED=0
report() {
	local status=$1 label=$2 detail=$3
	case "${status}" in
	ok) printf '[ OK ] %-14s %s\n' "${label}" "${detail}" ;;
	warn) printf '[WARN] %-14s %s\n' "${label}" "${detail}" ;;
	*)
		printf '[FAIL] %-14s %s\n' "${label}" "${detail}"
		CHECK_FAILED=1
		;;
	esac
}

do_check() {
	local ver rc

	if resolve_tool sops; then
		SOPS="${RESOLVED_PATH}"
		ver="$("${SOPS}" --version --disable-version-check 2>&1 | head -n 1)" || ver="version unknown"
		report ok sops "${SOPS} (from ${RESOLVED_FROM}) ${ver}"
	else
		SOPS=""
		report fail sops "not found on PATH or in: ${FALLBACK_DIRS[*]}"
	fi

	# The loader does not need the age binary (sops embeds the age library).
	if resolve_tool age; then
		report ok age "${RESOLVED_PATH} (from ${RESOLVED_FROM})"
	else
		report warn age "not found (optional: sops decrypts without it)"
	fi
	if resolve_tool age-keygen; then
		report ok age-keygen "${RESOLVED_PATH} (from ${RESOLVED_FROM})"
	else
		report warn age-keygen "not found (needed only for 'make secrets-keygen')"
	fi

	discover_key
	if [ -n "${KEY_FILE}" ]; then
		report ok key-file "${KEY_FILE}"
	elif [ -n "${SOPS_AGE_KEY:-}" ] || [ -n "${SOPS_AGE_KEY_CMD:-}" ]; then
		report ok key-file "provided via SOPS_AGE_KEY / SOPS_AGE_KEY_CMD"
	else
		report fail key-file "none found (run 'make secrets-keygen'); looked in:"
		key_candidates | sed 's/^/                      /'
	fi

	if [ ! -f "${SOPS_CONFIG}" ]; then
		report fail sops-config "${SOPS_CONFIG} missing"
	elif grep -q 'REPLACE ME' "${SOPS_CONFIG}"; then
		report fail sops-config "${SOPS_CONFIG} still has the REPLACE ME placeholder recipient"
	else
		report ok sops-config "${SOPS_CONFIG}"
	fi

	if [ -f "${SECRET_FILE}" ]; then
		report ok payload "${SECRET_FILE}"
		if [ -n "${SOPS}" ] && { [ -n "${KEY_FILE}" ] || [ -n "${SOPS_AGE_KEY:-}" ] || [ -n "${SOPS_AGE_KEY_CMD:-}" ]; }; then
			[ -z "${KEY_FILE}" ] || export SOPS_AGE_KEY_FILE="${KEY_FILE}"
			# Plaintext goes to /dev/null; only the exit status is used.
			if "${SOPS}" decrypt --input-type json --output-type binary "${SECRET_FILE}" >/dev/null 2>&1; then
				report ok decrypts "payload decrypts with the discovered key"
			else
				rc=$?
				report fail decrypts "sops decrypt failed (exit ${rc}); is this machine's public key in .sops.yaml and rekeyed?"
			fi
		else
			report fail decrypts "cannot test: sops or key missing"
		fi
	else
		report fail payload "${SECRET_FILE} does not exist (run 'make secrets-edit' after keygen)"
		report fail decrypts "cannot test: no payload"
	fi

	printf '[INFO] %-14s %s\n' path-branch "manual (10-path.sh does not add \$HOME/.local/bin)"

	if [ "${CHECK_FAILED}" -ne 0 ]; then
		printf 'secrets: setup is NOT healthy\n'
		return 1
	fi
	printf 'secrets: setup is healthy\n'
}

main() {
	command=$1
	case $command in
	"edit")
		shift
		do_edit "$@"
		;;
	"rekey" | "updatekeys")
		shift
		do_rekey "$@"
		;;
	"check")
		shift
		do_check "$@"
		;;
	"keygen")
		shift
		do_keygen "$@"
		;;
	*)
		error "$(basename "$0"): '$command' is not a valid command"
		;;
	esac
}

main "$@"
