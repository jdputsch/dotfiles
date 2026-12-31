#!/usr/bin/env bash

set -e

# shellcheck source=../scripts/util.sh
source "$(pwd)/scripts/util.sh"

ZED_CONFIG_DIR="${HOME}/.config/zed"
ZED_FILES=(settings.json keymap.json)

do_configure() {
	info "[zed] Configure"

	info "[zed][configure] Create config directory"
	mkdir -p "${ZED_CONFIG_DIR}"

	for file in "${ZED_FILES[@]}"; do
		info "[zed][configure] Symlink ${file}"
		if [[ -e "${ZED_CONFIG_DIR}/${file}" && ! -L "${ZED_CONFIG_DIR}/${file}" ]]; then
			mv "${ZED_CONFIG_DIR}/${file}" "${ZED_CONFIG_DIR}/${file}.bak"
			warn "[zed][configure] Existing ${file} saved as ${file}.bak"
		fi
		ln -fs "$(pwd)/zed/${file}" "${ZED_CONFIG_DIR}/${file}"
	done
}

main() {
	command=$1
	case $command in
	"configure")
		shift
		do_configure "$@"
		;;
	*)
		error "$(basename "$0"): '$command' is not a valid command"
		;;
	esac
}

main "$@"
