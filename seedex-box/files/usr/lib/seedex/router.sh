# shellcheck shell=ash
SVC_NAME="router"
# shellcheck source=files/usr/lib/seedex/service.sh
. /usr/lib/seedex/service.sh
SVC_SECTION="rule"
SVC_CONFIG_KEYS="default_route kill_switch watchdog_interval watchdog_url watchdog_timeout watchdog_mode watchdog_tolerance watchdog_checks"

SVC_ENTRIES="rules"
SVC_RELOAD=1
SVC_ACTIONS="status start stop restart show add update enable disable remove config changes apply revert export reset"

_has_ctrl() {
	local nl='
'
	case "$1" in
	*"$(printf '\t')"* | *"$(printf '\r')"* | *"$nl"*) return 0 ;;
	esac
	return 1
}

# Each _bad_* prints what is wrong with the value, or fails when it is fine.
_bad_mac() {
	case "$1" in
	[0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F]) return 1 ;;
	esac
	echo "not a MAC address: '$1'"
}

_bad_client_ip() {
	case "$1" in
	"" | *[!0-9a-fA-F:./]* | */ | /*) ;;
	*::* | *:*:*:*:*:*:*:*) return 1 ;;
	*:* | *[!0-9./]*) ;;
	*.*.*.*) return 1 ;;
	esac
	echo "not an IP address or CIDR: '$1'"
}

# A DNS server of a rule: an IPv4 or IPv6 address, with a port after #.
_bad_dns() {
	local addr="${1%%#*}" port=""
	[ "$addr" = "$1" ] || {
		port="${1#*#}"
		case "$port" in
		"" | *[!0-9]*)
			echo "not a port: '$1'"
			return 0
			;;
		esac
	}
	case "$addr" in
	*/*) ;;
	*) printf '%s\n' "$addr" | grep -qE "$SEEDEX_IPV4_RE|$SEEDEX_IPV6_RE" && return 1 ;;
	esac
	echo "not a DNS server address: '$1'"
}

_check_iface() {
	local name="$1" svc
	for svc in vpn proxy; do
		_find_section_by_name "seedex-$svc" config "$name" >/dev/null 2>&1 && return 0
	done
	die "config '$name' not found"
}

# dns= sends a rule's domains to its own servers: a rule that matches
# clients or blocks has none to send.
_rule_dns_allowed() {
	local path="$1"
	[ -n "$(uci -q get "${path}.dns")" ] || return 0
	[ "$(uci -q get "${path}.type")" != block ] || die "a block rule resolves nothing, dns= does not apply"
	[ -n "$(uci -q get "${path}.domain")$(uci -q get "${path}.list_url")$(uci -q get "${path}.list_path")" ] ||
		die "dns= serves the rule's domains: add domain= or a list first"
}

# dns=default drops the rule's servers: its domains go to the DNS service.
_rule_dns_set() {
	local path="$1" value="$2" v
	uci -q delete "${path}.dns"
	[ "$value" != default ] || return 0
	for v in $(printf '%s' "$value" | tr ',' ' '); do
		uci add_list "${path}.dns=${v}"
	done
}

# uci writes each change at once, so a check that fails halfway through an
# add or update would leave half of it pending. The pending changes are put
# back as they were unless the command finishes.
_delta_guard() {
	DELTA_FILE="$SEEDEX_UCI_PENDING/$SVC_ID"
	DELTA_SAVED=$(mktemp)
	cp "$DELTA_FILE" "$DELTA_SAVED" 2>/dev/null || : >"$DELTA_SAVED"
	trap _delta_restore EXIT
}

_delta_restore() {
	if [ -s "$DELTA_SAVED" ]; then
		cp "$DELTA_SAVED" "$DELTA_FILE"
	else
		rm -f "$DELTA_FILE"
	fi
	rm -f "$DELTA_SAVED"
}

_delta_keep() {
	trap - EXIT
	rm -f "$DELTA_SAVED"
}

_rule_kind() {
	local path="$1"
	if [ -n "$(uci -q get "${path}.client_mac")$(uci -q get "${path}.client_ip")" ]; then
		echo clients
	elif [ -n "$(uci -q get "${path}.domain")$(uci -q get "${path}.ip")$(uci -q get "${path}.list_url")$(uci -q get "${path}.list_path")" ]; then
		echo destinations
	fi
}

_rule_kind_allows() {
	local path="$1" want="$2" have
	have=$(_rule_kind "$path")
	[ -z "$have" ] || [ "$have" = "$want" ] ||
		die "a rule matches either clients (client_mac=, client_ip=) or destinations (domain=, ip=, list_*), not both"
}

_rule_list() {
	local path="$1" key="$2" op="$3" values="$4" v adds=0
	[ "$op" = del ] || [ -z "$values" ] || adds=1
	case "$key" in
	client_mac | client_ip)
		[ "$adds" = 0 ] || {
			_rule_kind_allows "$path" clients
			[ "$(uci -q get "${path}.type")" != block ] || die "block rules match destinations, not clients"
		}
		;;
	*) [ "$adds" = 0 ] || _rule_kind_allows "$path" destinations ;;
	esac
	[ "$op" != set ] || uci -q delete "${path}.${key}"
	for v in $(printf '%s' "$values" | tr ',' ' '); do
		[ "$key" != client_mac ] || v=$(echo "$v" | tr 'A-F' 'a-f')
		if [ "$op" = del ]; then
			uci -q del_list "${path}.${key}=${v}"
		else
			uci add_list "${path}.${key}=${v}"
		fi
	done
}

# Refuses malformed arguments of add and update before either writes:
# <add|update> <signature> "$@".
_rule_check_args() {
	local mode="$1" sig="$2" arg key op value v bad
	shift 2
	for arg in "$@"; do
		case "$mode:$arg" in
		update:del-url | update:del-path | update:del-refresh) continue ;;
		*:?*=*) ;;
		*) usage_error "expected key=value, got '$arg'" "$sig" ;;
		esac
		key="${arg%%=*}"
		value="${arg#*=}"
		op=""
		case "$mode:$key" in
		update:add-* | update:del-*)
			op="${key%%-*}"
			key="${key#*-}"
			;;
		esac
		bad=""
		case "$mode:$op:$key" in
		*::domain | *::ip | *::iface | *::list_url | *::list_path | *::list_refresh) ;;
		update:?*:domain | update:?*:ip) ;;
		*::type)
			case "$value" in
			direct | overlay | block) ;;
			*) bad="type must be direct, overlay or block, got '$value'" ;;
			esac
			;;
		*::client_mac | update:?*:client_mac)
			for v in $(printf '%s' "$value" | tr ',' ' '); do
				bad=$(_bad_mac "$v") && break
			done
			;;
		*::client_ip | update:?*:client_ip)
			for v in $(printf '%s' "$value" | tr ',' ' '); do
				bad=$(_bad_client_ip "$v") && break
			done
			;;
		*::dns)
			[ -n "$value" ] || bad="dns= takes server addresses or default"
			[ "$value" = default ] || for v in $(printf '%s' "$value" | tr ',' ' '); do
				[ -z "$bad" ] && bad=$(_bad_dns "$v") && break
			done
			;;
		update::name)
			[ -n "$value" ] || bad="name= takes the new name of the rule"
			! _has_ctrl "$value" || bad="a name must not contain tabs or line breaks"
			;;
		*) bad="unknown key '${arg%%=*}'" ;;
		esac
		[ -z "$bad" ] || usage_error "$bad" "$sig"
	done
}

_show_one() {
	local path="$1" name enabled key value
	name=$(uci -q get "${path}.name")
	enabled=$(uci -q get "${path}.enabled")
	field "Name:" "${name:-unnamed}"
	field "State:" "$([ "$enabled" = "1" ] && echo "[*]" || echo "[ ]")"
	section "Config:"

	uci -N -q show "$path" 2>/dev/null | while IFS='=' read -r key value; do
		key="${key#"$path"}"
		case "$key" in
		"" | .name | .enabled) continue ;;
		esac
		echo "  ${key#.}=${value}"
	done
}

_show_list() {
	local idx=0 name type enabled list_url list_path pin state source domains ips clients v
	local dcount icount ccount
	uci -q get "seedex-router.@rule[0]" >/dev/null 2>&1 || {
		echo "no router rules"
		return 0
	}
	printf "    %-20s %-7s %s\n" "NAME" "TYPE" "SOURCE"
	while uci -q get "seedex-router.@rule[$idx]" >/dev/null 2>&1; do
		name=$(uci -q get "seedex-router.@rule[$idx].name")
		type=$(uci -q get "seedex-router.@rule[$idx].type")
		pin=$(uci -q get "seedex-router.@rule[$idx].iface")
		enabled=$(uci -q get "seedex-router.@rule[$idx].enabled")
		list_url=$(uci -q get "seedex-router.@rule[$idx].list_url")
		list_path=$(uci -q get "seedex-router.@rule[$idx].list_path")
		domains=$(uci -q get "seedex-router.@rule[$idx].domain")
		ips=$(uci -q get "seedex-router.@rule[$idx].ip")
		clients="$(uci -q get "seedex-router.@rule[$idx].client_mac") $(uci -q get "seedex-router.@rule[$idx].client_ip")"
		idx=$((idx + 1))

		state="[ ]"
		[ "$enabled" = "1" ] && state="[*]"
		dcount=0 icount=0 ccount=0
		for v in $domains; do dcount=$((dcount + 1)); done
		for v in $ips; do icount=$((icount + 1)); done
		for v in $clients; do ccount=$((ccount + 1)); done

		source=""
		if [ "$ccount" -gt 0 ]; then
			source="${ccount} client(s)"
		elif [ "$dcount" -gt 0 ] || [ "$icount" -gt 0 ]; then
			source="${dcount}d/${icount}ip"
		fi
		if [ -n "$list_url" ]; then
			[ ${#list_url} -le 40 ] || list_url="$(echo "$list_url" | cut -c1-37)..."
			source="${source:+${source} + }url: $list_url"
		fi
		[ -z "$list_path" ] || source="${source:+${source} + }path: $list_path"

		[ -z "$pin" ] || type="$pin"
		printf "%s %-20s %-7s %s\n" "$state" "${name:-unnamed}" "$type" "${source:-(empty)}"
	done
}

_rule_add() {
	local name="${1:-}" sig="sdx router add <name> type=<type> [key=value …]" arg v sid existing
	local type="" iface_name="" list_url="" list_path="" list_refresh="" dns=""
	local add_domains="" add_ips="" add_macs="" add_clients=""
	case "$name" in
	"") usage_error "missing name" "$sig" ;;
	-*) usage_error "unknown option '$name'" "$sig" ;;
	esac
	! _has_ctrl "$name" || usage_error "a name must not contain tabs or line breaks" "$sig"
	shift
	_rule_check_args add "$sig" "$@"

	for arg in "$@"; do
		v="${arg#*=}"
		case "$arg" in
		type=*) type="$v" ;;
		iface=*) iface_name="$v" ;;
		domain=*) add_domains="${add_domains} $(printf '%s' "$v" | tr ',' ' ')" ;;
		ip=*) add_ips="${add_ips} $(printf '%s' "$v" | tr ',' ' ')" ;;
		client_mac=*) add_macs="${add_macs} $(printf '%s' "$v" | tr ',A-F' ' a-f')" ;;
		client_ip=*) add_clients="${add_clients} $(printf '%s' "$v" | tr ',' ' ')" ;;
		list_url=*) list_url="$v" ;;
		list_path=*) list_path="$v" ;;
		list_refresh=*) list_refresh="$v" ;;
		dns=*) dns="$v" ;;
		esac
	done
	[ -n "$type$iface_name" ] || usage_error "missing type" "$sig"

	_delta_guard
	[ -z "$add_macs$add_clients" ] || [ -z "$add_domains$add_ips$list_url$list_path" ] ||
		die "a rule matches either clients (client_mac=, client_ip=) or destinations (domain=, ip=, list_*), not both"

	[ -z "$iface_name" ] || {
		_check_iface "$iface_name"
		[ -z "$type" ] || [ "$type" = overlay ] || die "iface= pins the rule to a tunnel, so its type is overlay"
		type=overlay
	}
	[ "$type" != block ] || [ -z "$add_macs$add_clients" ] || die "block rules match destinations, not clients"

	! _find_section_by_name seedex-router rule "$name" >/dev/null || die "rule '$name' already exists"
	sid=$(_uci_sanitize_id "$name")
	existing=$(uci -q get "seedex-router.${sid}.name" 2>/dev/null)
	[ -z "$existing" ] || die "rule name '$name' is too close to the existing rule '$existing'"

	uci set "seedex-router.${sid}=rule" || die "cannot add rule '$name'"
	uci set "seedex-router.${sid}.name=${name}"
	uci set "seedex-router.${sid}.type=${type}"
	uci set "seedex-router.${sid}.enabled=1"
	_uci_set_if "seedex-router.${sid}" iface "$iface_name"
	_uci_set_if "seedex-router.${sid}" list_url "$list_url"
	_uci_set_if "seedex-router.${sid}" list_path "$list_path"
	_uci_set_if "seedex-router.${sid}" list_refresh "$list_refresh"

	for v in $add_domains; do
		uci add_list "seedex-router.${sid}.domain=${v}"
	done
	for v in $add_ips; do
		uci add_list "seedex-router.${sid}.ip=${v}"
	done
	for v in $add_macs; do
		uci add_list "seedex-router.${sid}.client_mac=${v}"
	done
	for v in $add_clients; do
		uci add_list "seedex-router.${sid}.client_ip=${v}"
	done
	[ -z "$dns" ] || {
		_rule_dns_set "seedex-router.${sid}" "$dns"
		_rule_dns_allowed "seedex-router.${sid}"
	}

	_delta_keep
	echo "added rule '$name' ($type)"
}

_rule_update() {
	local ref="${1:-}" sig="sdx router update <name> key=value …" path arg key value op keys=""
	[ $# -eq 0 ] || shift
	case "$ref" in
	"") usage_error "missing name" "$sig" ;;
	esac
	[ $# -gt 0 ] || usage_error "missing key=value" "$sig"
	_rule_check_args update "$sig" "$@"
	path=$(_sections_at seedex-router rule "$sig" "$ref") || exit $?

	_delta_guard
	for arg in "$@"; do
		key="${arg%%=*}"
		value="${arg#*=}"
		case "$key" in
		domain | ip | client_mac | client_ip) _rule_list "$path" "$key" set "$value" ;;
		add-* | del-domain | del-ip | del-client_mac | del-client_ip)
			op="${key%%-*}"
			key="${key#*-}"
			_rule_list "$path" "$key" "$op" "$value"
			;;
		name)
			[ "$value" = "$ref" ] ||
				! _find_section_by_name seedex-router rule "$value" >/dev/null ||
				die "rule '$value' already exists"
			uci set "${path}.name=${value}"
			;;
		iface)
			if [ -z "$value" ]; then
				uci -q delete "${path}.iface"
			else
				_check_iface "$value"
				uci set "${path}.iface=${value}"
				[ "$(uci -q get "${path}.type")" = overlay ] || uci set "${path}.type=overlay"
			fi
			;;
		type)
			[ "$value" != block ] || [ -z "$(uci -q get "${path}.client_mac")$(uci -q get "${path}.client_ip")" ] ||
				die "block rules match destinations, not clients"
			[ "$value" = overlay ] || [ -z "$(uci -q get "${path}.iface")" ] ||
				die "rule '$ref' is pinned to '$(uci -q get "${path}.iface")', clear it with iface= first"
			uci set "${path}.type=${value}"
			;;
		list_url | list_path)
			_rule_kind_allows "$path" destinations
			uci set "${path}.${key}=${value}"
			;;
		list_refresh) uci set "${path}.list_refresh=${value}" ;;
		dns) _rule_dns_set "$path" "$value" ;;
		del-url | del-path | del-refresh)
			key="list_${key#del-}"
			uci -q delete "${path}.${key}"
			;;
		esac
		case ", $keys, " in
		*", $key, "*) ;;
		*) keys="${keys:+$keys, }$key" ;;
		esac
	done

	_rule_dns_allowed "$path"
	_delta_keep
	echo "updated rule '$(uci -q get "${path}.name")' ($keys)"
}

svc_export() {
	local idx=0 name type enabled url lpath refresh domains ips macs clients iface dns
	{
		while uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx]" >/dev/null 2>&1; do
			name=$(uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx].name")
			type=$(uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx].type")
			enabled=$(uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx].enabled")
			url=$(uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx].list_url")
			lpath=$(uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx].list_path")
			refresh=$(uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx].list_refresh")
			domains=$(uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx].domain")
			ips=$(uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx].ip")
			macs=$(uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx].client_mac")
			clients=$(uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx].client_ip")
			iface=$(uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx].iface")
			dns=$(uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx].dns")
			idx=$((idx + 1))

			printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
				"$name" "$type" "$enabled" "$url" "$lpath" "$refresh" \
				"$domains" "$ips" "$macs" "$clients" "$iface" "$dns"
		done
	} | jq -R -s '
		def words: split(" ") | map(select(length > 0));
		[ split("\n")[] | select(length > 0) | split("\t") as $f |
		    { name: $f[0], type: $f[1], enabled: ($f[2] != "0") }
		  + (if $f[10] != "" then { iface: $f[10] } else {} end)
		  + (if ($f[11] // "") != "" then { dns: ($f[11] | words) } else {} end)
		  + (if $f[3] != "" then { list_url: $f[3] } else {} end)
		  + (if $f[4] != "" then { list_path: $f[4] } else {} end)
		  + (if $f[5] != "" then { list_refresh: $f[5] } else {} end)
		  + (if $f[8] != "" or $f[9] != ""
		     then { client_mac: ($f[8] | words), client_ip: ($f[9] | words) }
		     else { domain: ($f[6] | words), ip: ($f[7] | words) } end) ]'
}

_import_check() {
	local file="$1" bad v name sid existing
	bad=$(jq -r '.[]?
		| select(((.client_mac // []) + (.client_ip // []) | length) > 0)
		| select(((.domain // []) + (.ip // []) | length) > 0 or (.list_url // "") != "" or (.list_path // "") != "")
		| .name' "$file" | tr '\n' ' ')
	[ -z "$bad" ] || die "a rule matches either clients or destinations, not both: ${bad% }"
	bad=$(jq -r '.[]? | select(.type == "block" and ((.client_mac // []) + (.client_ip // []) | length) > 0) | .name' "$file" | tr '\n' ' ')
	[ -z "$bad" ] || die "block rules match destinations, not clients: ${bad% }"
	bad=$(jq -r '.[]? | select((.dns // []) | length > 0)
		| select(.type == "block" or (((.domain // []) | length) == 0 and (.list_url // "") == "" and (.list_path // "") == ""))
		| .name' "$file" | tr '\n' ' ')
	[ -z "$bad" ] || die "dns= serves a rule's domains, these rules have none to serve: ${bad% }"
	bad=$(jq -r '.[]? | .name' "$file" | while IFS= read -r name; do
		printf '%s %s\n' "$(_uci_sanitize_id "$name")" "$name"
	done | awk -v q="'" '{
		id = $1; sub(/^[^ ]* /, "")
		names[id] = names[id] (cnt[id]++ ? ", " : "") q $0 q
	} END { for (id in cnt) if (cnt[id] > 1) print names[id] }')
	[ -z "$bad" ] || die "these rule names are too close to each other, rename all but one: $bad"
	for v in $(jq -r '.[]? | .client_mac[]?' "$file"); do
		! bad=$(_bad_mac "$v") || die "$bad"
	done
	for v in $(jq -r '.[]? | .client_ip[]?' "$file"); do
		! bad=$(_bad_client_ip "$v") || die "$bad"
	done
	for v in $(jq -r '.[]? | .dns[]?' "$file"); do
		! bad=$(_bad_dns "$v") || die "$bad"
	done
	while IFS= read -r name; do
		[ -n "$name" ] || continue
		sid=$(_uci_sanitize_id "$name")
		existing=$(uci -q get "${SVC_ID}.${sid}.name")
		[ -z "$existing" ] || [ "$existing" = "$name" ] ||
			die "rule name '$name' is too close to the existing rule '$existing'"
	done <<EOF
$(jq -r '.[]? | .name' "$file")
EOF
}

svc_import_file() {
	local file="$1" tab sep records pinned
	local name type enabled url lpath refresh domains ips macs clients iface dns sid d verb
	tab=$(printf '\t')
	sep=$(printf '\037')

	records=$(jq -r '
		def f($v): (($v // "") | tostring);
		.[]? |
		[ f(.name), f(.type),
		  (if .enabled == false then "0" else "1" end),
		  f(.list_url), f(.list_path), f(.list_refresh),
		  ((.domain // []) | map(tostring) | join(" ")),
		  ((.ip // []) | map(tostring) | join(" ")),
		  ((.client_mac // []) | map(tostring) | join(" ")),
		  ((.client_ip // []) | map(tostring) | join(" ")),
		  f(.iface),
		  ((.dns // []) | map(tostring) | join(" ")) ] | @tsv
	' "$file" 2>/dev/null) || die "cannot parse '$file' — not a valid rules export"
	pinned=$(jq -r '.[]? | select((.iface // "") != "" and .type != "overlay") | .name' "$file" | tr '\n' ' ')
	[ -z "$pinned" ] || die "iface= pins a rule to a tunnel, so its type is overlay: ${pinned% }"
	_import_check "$file"

	# Refuse the whole file before touching anything, so an import never
	# leaves half of its rules applied.
	local taken="" taken_file
	taken_file=$(mktemp)
	printf '%s\n' "$records" | tr "$tab" "$sep" |
		while IFS="$sep" read -r name type enabled url lpath refresh domains ips macs clients iface dns; do
			[ -n "$name" ] || continue
			_find_section_by_name "$SVC_ID" "$SVC_SECTION" "$name" >/dev/null || continue
			printf '%s\n' "$name"
		done >"$taken_file"
	taken=$(tr '\n' ' ' <"$taken_file")
	rm -f "$taken_file"
	if [ -n "$(printf '%s' "$taken" | tr -d ' ')" ] && [ "${SEEDEX_IMPORT_FORCE:-0}" != 1 ]; then
		die "these rule names are already used:$(printf '%s' " $taken" | sed 's/ *$//')
replace them with 'sdx import --force', or remove them with 'sdx router remove'"
	fi

	printf '%s\n' "$records" | tr "$tab" "$sep" |
		while IFS="$sep" read -r name type enabled url lpath refresh domains ips macs clients iface dns; do
			[ -n "$name" ] || continue
			sid=$(_uci_sanitize_id "$name")
			verb="added"
			case " $taken " in
			*" $name "*) verb="replaced" ;;
			esac

			uci set "${SVC_ID}.${sid}=${SVC_SECTION}"
			uci set "${SVC_ID}.${sid}.name=${name}"
			uci set "${SVC_ID}.${sid}.type=${type}"
			uci set "${SVC_ID}.${sid}.enabled=${enabled}"

			for d in list_url list_path list_refresh domain ip client_mac client_ip iface dns; do
				uci -q delete "${SVC_ID}.${sid}.${d}"
			done
			_uci_set_if "${SVC_ID}.${sid}" iface "$iface"
			_uci_set_if "${SVC_ID}.${sid}" list_url "$url"
			_uci_set_if "${SVC_ID}.${sid}" list_path "$lpath"
			_uci_set_if "${SVC_ID}.${sid}" list_refresh "$refresh"

			for d in $domains; do
				uci add_list "${SVC_ID}.${sid}.domain=${d}"
			done
			for d in $ips; do
				uci add_list "${SVC_ID}.${sid}.ip=${d}"
			done
			for d in $(printf '%s' "$macs" | tr 'A-F' 'a-f'); do
				uci add_list "${SVC_ID}.${sid}.client_mac=${d}"
			done
			for d in $clients; do
				uci add_list "${SVC_ID}.${sid}.client_ip=${d}"
			done
			for d in $dns; do
				uci add_list "${SVC_ID}.${sid}.dns=${d}"
			done

			echo "$verb rule '$name' (type=$type)"
		done
}

svc_status() {
	local mode kill wmode idx name type pin enabled url lpath domains ips clients n src named=0
	seedex_status_header router "Router"
	mode=$(uci -q get seedex-router.main.default_route)
	kill=$(uci -q get seedex-router.main.kill_switch)
	printf '  %-13s %s\n' "Routing:" "${mode:-overlay}"
	printf '  %-13s %s\n' "Kill switch:" "$([ "${kill:-1}" = 0 ] && echo off || echo on)"
	wmode=$(uci -q get seedex-router.main.watchdog_mode)
	case "$wmode" in
	failover | priority) ;;
	*) wmode=fastest ;;
	esac
	printf '  %-13s %s\n' "Watchdog:" "$wmode"
	if ! uci -q get "seedex-router.@rule[0]" >/dev/null 2>&1; then
		printf '  %-13s none\n' "Rules:"
		return 0
	fi
	echo "  Rules:"
	idx=0
	while uci -q get "seedex-router.@rule[$idx]" >/dev/null 2>&1; do
		name=$(uci -q get "seedex-router.@rule[$idx].name")
		type=$(uci -q get "seedex-router.@rule[$idx].type")
		pin=$(uci -q get "seedex-router.@rule[$idx].iface")
		[ -z "$pin" ] || type="$pin"
		enabled=$(uci -q get "seedex-router.@rule[$idx].enabled")
		url=$(uci -q get "seedex-router.@rule[$idx].list_url")
		lpath=$(uci -q get "seedex-router.@rule[$idx].list_path")
		domains=$(uci -q get "seedex-router.@rule[$idx].domain")
		ips=$(uci -q get "seedex-router.@rule[$idx].ip")
		clients="$(uci -q get "seedex-router.@rule[$idx].client_mac") $(uci -q get "seedex-router.@rule[$idx].client_ip")"
		n=0
		for _ in $domains; do n=$((n + 1)); done
		src=""
		[ "$n" -eq 0 ] || src="$n domains"
		n=0
		for _ in $ips; do n=$((n + 1)); done
		[ "$n" -eq 0 ] || src="${src:+$src + }$n IPs"
		[ -z "$url$lpath" ] || src="${src:+$src + }list"
		[ "$enabled" != 1 ] || [ -z "$domains$url$lpath" ] || named=1
		n=0
		for _ in $clients; do n=$((n + 1)); done
		[ "$n" -eq 0 ] || src="$n clients"
		printf '    %s %-18s %-16s %s\n' "$(seedex_mark "$([ "$enabled" = 1 ] && echo 1 || echo 0)")" \
			"${name:-unnamed}" "$type" "$src"
		idx=$((idx + 1))
	done
	[ "$named" = 0 ] || seedex_service_up dns || {
		seedex_service_enabled dns && n=start || n=enable
		echo "  Domains match only through seedex-dns, which is not running: sdx dns $n"
	}
}

svc_help() {
	help_control
	cat <<EOF
enable [<name> …]	Enable the service, or the named rules
disable [<name> …]	Disable the service, at boot too, or the named rules
show [<name> …]	List rules, or show the named ones
add <name> type=<type> [key=value …]	Add a rule: type is direct, overlay or block.
	What it matches: domain=a,b ip= list_url= list_path=
	list_refresh=, or client_mac= client_ip=.
	iface=<config> sends it through that tunnel,
	dns=a,b resolves its domains there
update <name> key=value …	Change a rule: name= type= iface= list_*=,
	dns=a,b|default, del-url del-path del-refresh.
	domain=a,b replaces a list, add-domain= adds to it,
	del-domain= removes; so do ip, client_mac, client_ip
remove <name> …	Remove rules
EOF
	help_settings
	cat <<EOF
export	Print the rules; 'sdx import' takes them back
reset	Stop the service and drop every rule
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
	add) _rule_add "$@" ;;
	update) _rule_update "$@" ;;
	remove) _section_remove "$SVC_ID" "$SVC_SECTION" "$@" ;;
	*) svc_common "$action" "$@" ;;
	esac
}
