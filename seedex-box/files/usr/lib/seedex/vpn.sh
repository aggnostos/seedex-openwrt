# shellcheck shell=ash
SVC_NAME="vpn"
# shellcheck source=files/usr/lib/seedex/service.sh
. /usr/lib/seedex/service.sh
SVC_SECTION="config"
SVC_STORE_DIR="$SEEDEX_VPN_DIR"
SVC_CONFIG_KEYS="mtu"

SVC_ENTRIES="configs"
SVC_ACTIONS="status start stop restart show enable disable remove config changes apply revert export reset"

_show_one() {
	local path="$1" name enabled config iface
	name=$(uci -q get "${path}.name")
	enabled=$(uci -q get "${path}.enabled")
	config=$(uci -q get "${path}.config")

	field "Name:" "${name:-unnamed}"
	field "Protocol:" "$(uci -q get "${path}.proto" || seedex_vpn_detect "$config" 2>/dev/null)"
	field "State:" "$([ "$enabled" = "1" ] && echo "[*]" || echo "[ ]")"
	iface=$(seedex_iface_for_config vpn "$name")
	[ -z "$iface" ] || field "Interface:" "$iface"
	[ -z "$iface" ] || field "MTU:" "$(cat "/sys/class/net/$iface/mtu" 2>/dev/null || echo -)"
	field "Config:" "$config"

	if [ -f "$config" ]; then
		section "Contents:"
		indent <"$config"
	else
		warn "config '${name:-unnamed}': its file is missing"
	fi
}

_show_list() {
	local idx=0 name enabled config state iface proto
	uci -q get "seedex-vpn.@config[0]" >/dev/null 2>&1 || {
		echo "no vpn configs"
		return 0
	}
	printf "    %-18s %-5s %-8s %s\n" "NAME" "PROTO" "IFACE" "CONFIG"
	while uci -q get "seedex-vpn.@config[$idx]" >/dev/null 2>&1; do
		name=$(uci -q get "seedex-vpn.@config[$idx].name")
		enabled=$(uci -q get "seedex-vpn.@config[$idx].enabled")
		config=$(uci -q get "seedex-vpn.@config[$idx].config")
		proto=$(uci -q get "seedex-vpn.@config[$idx].proto")
		[ -n "$proto" ] || proto=$(seedex_vpn_detect "$config" 2>/dev/null)
		iface=$(seedex_iface_for_config vpn "$name")

		state="[ ]"
		[ "$enabled" = "1" ] && state="[*]"
		[ -f "$config" ] || config="${config:-none} (missing)"

		printf "%s %-18s %-5s %-8s %s\n" \
			"$state" "${name:-unnamed}" "${proto:--}" "${iface:--}" "$config"
		idx=$((idx + 1))
	done
}

_import_vpn() {
	local src="$1" name dest sid existing proto staged=""
	name=$(basename "$src" .conf)
	proto=$(seedex_vpn_detect "$src") || die "'$src' is not a WireGuard or AmneziaWG config"

	local replacing=0
	if _find_section_by_name seedex-vpn config "$name" >/dev/null; then
		replacing=1
	fi
	sid=$(_uci_sanitize_id "$name")
	[ "$replacing" = 0 ] || _import_may_replace seedex-vpn "$sid" "$name" vpn
	existing=$(uci -q get "seedex-vpn.${sid}.name" 2>/dev/null)
	if [ -n "$existing" ] && [ "$existing" != "$name" ]; then
		die "'$name' collides with the existing config '$existing' (both are UCI id '$sid')
rename one of the two config files"
	fi

	if [ "$replacing" = 1 ]; then
		staged=$(_stage_config "$src" "$SEEDEX_VPN_DIR") || exit $?
		dest=$(uci -q get "seedex-vpn.${sid}.config")
		[ -n "$dest" ] || dest="$SEEDEX_VPN_DIR/$(basename "$src")"
	else
		dest=$(_store_config "$src" "$SEEDEX_VPN_DIR") || exit $?
	fi

	uci set "seedex-vpn.${sid}=config" || die "cannot create UCI section '$sid'"
	uci set "seedex-vpn.${sid}.name=${name}"
	uci set "seedex-vpn.${sid}.proto=${proto}"
	[ "$replacing" = 1 ] || uci set "seedex-vpn.${sid}.enabled=1"
	[ -n "$(uci -q get "seedex-vpn.${sid}.priority")" ] || uci set "seedex-vpn.${sid}.priority=0"
	uci set "seedex-vpn.${sid}.config=${dest}"

	[ -z "$staged" ] || uci set "seedex-vpn.${sid}.staged=${staged}"

	if [ "$replacing" = 1 ]; then
		echo "replaced $proto config '$name' (pending until 'sdx apply')"
	else
		echo "added $proto config '$name'"
	fi
}

svc_import_file() { _import_vpn "$1"; }

svc_status() {
	seedex_status_header vpn "VPN"
	seedex_status_configs seedex-vpn config vpn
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
