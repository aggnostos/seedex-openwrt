# shellcheck shell=ash
SVC_NAME="proxy"
# shellcheck source=files/usr/lib/seedex/service.sh
. /usr/lib/seedex/service.sh
SVC_SECTION="config"
SVC_CONFIG_KEYS="log_level urltest_interval"
SVC_STORE_DIR="$SEEDEX_PROXY_DIR"

SVC_ENTRIES="configs"
SVC_ACTIONS="status start stop restart show enable disable remove config changes apply revert export reset"

_show_one() {
	local path="$1" name enabled config
	name=$(uci -q get "${path}.name")
	enabled=$(uci -q get "${path}.enabled")
	config=$(uci -q get "${path}.config")

	field "Name:" "${name:-unnamed}"
	field "State:" "$([ "$enabled" = "1" ] && echo "[*]" || echo "[ ]")"
	field "Config:" "$config"

	if [ -f "$config" ]; then
		section "Outbounds:"
		jq -r '.outbounds[] | "  \(.tag)  (\(.type))"' "$config" 2>/dev/null ||
			warn "config '${name:-unnamed}': its file cannot be parsed"
	else
		warn "config '${name:-unnamed}': its file is missing"
	fi
}

_show_list() {
	local idx=0 name enabled config state
	uci -q get "seedex-proxy.@config[0]" >/dev/null 2>&1 || {
		echo "no proxy configs"
		return 0
	}
	printf "    %-22s %s\n" "NAME" "CONFIG"
	while uci -q get "seedex-proxy.@config[$idx]" >/dev/null 2>&1; do
		name=$(uci -q get "seedex-proxy.@config[$idx].name")
		enabled=$(uci -q get "seedex-proxy.@config[$idx].enabled")
		config=$(uci -q get "seedex-proxy.@config[$idx].config")

		state="[ ]"
		[ "$enabled" = "1" ] && state="[*]"
		[ -f "$config" ] || config="${config:-none} (missing)"

		printf "%s %-22s %s\n" "$state" "${name:-unnamed}" "$config"
		idx=$((idx + 1))
	done
}

_import_singbox() {
	local src="$1" name dest sid existing staged=""
	name=$(basename "$src" .json)

	local replacing=0
	if _find_section_by_name seedex-proxy config "$name" >/dev/null; then
		replacing=1
	fi
	sid=$(_uci_sanitize_id "$name")
	[ "$replacing" = 0 ] || _import_may_replace seedex-proxy "$sid" "$name" proxy
	existing=$(uci -q get "seedex-proxy.${sid}.name" 2>/dev/null)
	if [ -n "$existing" ] && [ "$existing" != "$name" ]; then
		die "'$name' collides with the existing config '$existing' (both are UCI id '$sid')
rename one of the two config files"
	fi

	if [ "$replacing" = 1 ]; then
		staged=$(_stage_config "$src" "$SEEDEX_PROXY_DIR") || exit $?
		dest=$(uci -q get "seedex-proxy.${sid}.config")
		[ -n "$dest" ] || dest="$SEEDEX_PROXY_DIR/$(basename "$src")"
	else
		dest=$(_store_config "$src" "$SEEDEX_PROXY_DIR") || exit $?
	fi

	uci set "seedex-proxy.${sid}=config" || die "cannot create UCI section '$sid'"
	uci set "seedex-proxy.${sid}.name=${name}"
	[ "$replacing" = 1 ] || uci set "seedex-proxy.${sid}.enabled=1"
	[ -n "$(uci -q get "seedex-proxy.${sid}.priority")" ] || uci set "seedex-proxy.${sid}.priority=0"
	uci set "seedex-proxy.${sid}.config=${dest}"

	[ -z "$staged" ] || uci set "seedex-proxy.${sid}.staged=${staged}"

	if [ "$replacing" = 1 ]; then
		echo "replaced proxy config '$name' (pending until 'sdx apply')"
	else
		echo "added proxy config '$name'"
	fi
}

svc_import_file() { _import_singbox "$1"; }

svc_status() {
	seedex_status_header proxy "Proxy"
	seedex_status_configs seedex-proxy config proxy
}

svc_help() {
	help_control
	cat <<EOF
enable [<name> …]	Enable the service, or the named configs
disable [<name> …]	Disable the service, at boot too, or the named configs
show [<name> …]	List configs, or show the named ones
remove <name> …	Remove configs; 'sdx import' adds them
EOF
	help_settings
	cat <<EOF
export	Print every config
reset	Stop the service and drop every config
EOF
}

svc_dispatch() {
	local action="$1"
	shift

	case "$action" in
	enable | disable)
		if [ $# -eq 0 ]; then
			"svc_$action"
		else
			_section_set_enabled "$SVC_ID" "$SVC_SECTION" "$action" "$@"
		fi
		;;
	show) svc_show "$@" ;;
	remove) _section_remove "$SVC_ID" "$SVC_SECTION" "$@" ;;
	*) svc_common "$action" "$@" ;;
	esac
}
