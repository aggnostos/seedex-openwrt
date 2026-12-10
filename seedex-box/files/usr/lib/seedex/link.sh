# shellcheck shell=ash
SVC_NAME="link"
# shellcheck source=files/usr/lib/seedex/service.sh
. /usr/lib/seedex/service.sh

SVC_ENTRIES="links"
SVC_EFFECT="Link changes take effect immediately; delivered configs wait for apply."
SVC_ACTIONS="status show offers add select sync enable disable run remove"

LINK_RUNDIR="$SEEDEX_RUNDIR/link"

_link_section() {
	[ "$(uci -q get "seedex-link.$1")" = link ] || die "link '$1' not found"
}

_link_disabled() {
	[ "$(uci -q get "seedex-link.$1.disabled")" = 1 ]
}

_link_enabled() {
	! _link_disabled "$1" || die_hint "link '$1' is disabled" "sdx link enable $1"
}

_link_names() {
	uci -q show seedex-link 2>/dev/null | sed -n 's/^seedex-link\.\([^.]*\)=link$/\1/p'
}

# A name is a UCI section too: <name> <signature>.
_link_check_name() {
	case "$1" in
	"") usage_error "missing name" "$2" ;;
	-*) usage_error "unknown option '$1'" "$2" ;;
	*[!A-Za-z0-9_]*) usage_error "invalid link name '$1': letters, digits and underscore only" "$2" ;;
	add | remove | show | select | sync | disable | enable | help)
		usage_error "link name '$1' is reserved" "$2"
		;;
	esac
}

_link_curl() {
	local name="$1" path="$2" url token fp
	shift 2
	url=$(uci -q get "seedex-link.$name.url")
	token=$(uci -q get "seedex-link.$name.token")
	fp=$(uci -q get "seedex-link.$name.fingerprint")
	curl -s -k --pinnedpubkey "$fp" -H "Authorization: Bearer $token" "$@" "$url$path"
}

_link_unreachable() {
	local url
	url=$(uci -q get "seedex-link.$1.url")
	if [ "$2" = 90 ]; then
		echo "$url presented a different certificate, pair again if the server was reinstalled"
	else
		echo "cannot reach $url"
	fi
}

_link_fetch() {
	local name="$1" out="$2" code
	if _link_disabled "$name"; then
		echo "sync is disabled"
		return 1
	fi
	code=$(_link_curl "$name" /v1/configs -o "$out" -w '%{http_code}' --max-time 30 2>/dev/null) || {
		_link_unreachable "$name" $?
		return 1
	}
	case "$code" in
	200) ;;
	401)
		echo "the server rejected the token, pair again"
		return 1
		;;
	*)
		echo "the server answered HTTP $code"
		return 1
		;;
	esac
	jq -e 'type == "object" and (.vpn | type) == "object" and (.proxy | type) == "object"' "$out" >/dev/null 2>&1 || {
		echo "the server answered with something other than configs"
		return 1
	}
}

_link_place() {
	local svc="$1" link="$2" file="$3" kind="$4"
	local name base sid dest reason staged
	base="${file##*/}"
	name="${base%.*}"
	reason=$(seedex_config_validate "$file" "$kind") || {
		warn "link '$link': $base: $reason"
		return 1
	}
	sid=$(_find_section_by_name "seedex-$svc" config "$name") || {
		_svc "$svc" --import "$file" >/dev/null || return 1
		sid=$(_find_section_by_name "seedex-$svc" config "$name") || return 1
		uci set "seedex-$svc.$sid.link=$link"
		echo "added $svc config '$name'"
		return 0
	}
	local owner
	owner=$(uci -q get "seedex-$svc.$sid.link")
	if [ -z "$owner" ]; then
		uci set "seedex-$svc.$sid.link=$link"
		echo "adopted $svc config '$name'"
	elif [ "$owner" != "$link" ]; then
		warn "$svc config '$name' belongs to link '$owner'"
		return 1
	fi
	dest=$(uci -q get "seedex-$svc.$sid.config")
	[ -n "$dest" ] || return 1
	[ "$svc" != vpn ] || [ -n "$(uci -q get "seedex-vpn.$sid.proto")" ] ||
		uci set "seedex-vpn.$sid.proto=$(seedex_vpn_detect "$file")"
	if [ -f "$dest" ] && cmp -s "$file" "$dest"; then
		[ -z "$owner" ] && return 0
		return 2
	fi
	# Like an import over an existing name: the file waits beside the
	# running one until apply swaps it in.
	staged=$(_stage_config "$file" "${dest%/*}") || return 1
	uci set "seedex-$svc.$sid.staged=$staged"
	echo "updated $svc config '$name'"
}

_link_sweep() {
	local svc="$1" link="$2" keep="$3" idx=0 sids sid name removed=0
	sids=""
	while sid=$(_section_id_at "seedex-$svc" config "$idx") && [ -n "$sid" ]; do
		sids="$sids $sid"
		idx=$((idx + 1))
	done
	for sid in $sids; do
		[ "$(uci -q get "seedex-$svc.$sid.link")" = "$link" ] || continue
		name=$(uci -q get "seedex-$svc.$sid.name")
		case " $keep " in
		*" $name "*) continue ;;
		esac
		uci delete "seedex-$svc.$sid"
		echo "removed $svc config '$name'"
		removed=$((removed + 1))
	done
	[ "$removed" -gt 0 ]
}

_link_record() {
	mkdir -p "$LINK_RUNDIR"
	printf '%s %s\n' "$(date +%s)" "$2" >"$LINK_RUNDIR/$1"
}

_link_selected() {
	uci -q get "seedex-link.$1.config" 2>/dev/null
}

_link_wanted() {
	local selected="$1" name="$2"
	case " $selected " in
	"  ") return 1 ;;
	*" * "*) return 0 ;;
	*" $name "*) return 0 ;;
	esac
	return 1
}

_link_offer() {
	local name="$1" tmp payload err svc ext f c
	tmp=$(mktemp -d)
	payload="$tmp/configs.json"
	if ! err=$(_link_fetch "$name" "$payload"); then
		rm -rf "$tmp"
		die "link '$name': $err"
	fi
	_link_unpack "$payload" "$tmp"
	for svc in vpn proxy; do
		case "$svc" in
		vpn) ext=conf ;;
		*) ext=json ;;
		esac
		for f in "$tmp/$svc"/*."$ext"; do
			[ -f "$f" ] || continue
			c="${f##*/}"
			printf '%s:%s\n' "$svc" "${c%.*}"
		done
	done
	rm -rf "$tmp"
}

_link_pick_draw() {
	local cursor="$1" selected="$2" i=0 item svc name last="" mark pointer
	shift 2
	for item in "$@"; do
		svc="${item%%:*}"
		name="${item#*:}"
		if [ "$svc" != "$last" ]; then
			printf '\033[2K%s:\r\n' "$svc"
			last="$svc"
		fi
		mark=' '
		case " $selected " in
		*" $name "*) mark=x ;;
		esac
		pointer=' '
		[ "$i" = "$cursor" ] && pointer='>'
		printf '\033[2K  %s [%s] %s\r\n' "$pointer" "$mark" "$name"
		i=$((i + 1))
	done
}

_link_pick() {
	local title="$1" selected="$2" cursor=0 count=$# lines key item name svc last=""
	shift 2
	count=$#
	lines=0
	for item in "$@"; do
		svc="${item%%:*}"
		[ "$svc" = "$last" ] || lines=$((lines + 1))
		last="$svc"
		lines=$((lines + 1))
	done
	exec 3<>/dev/tty
	LINK_PICK_STTY=$(stty -g <&3)
	trap '_link_pick_restore; exit 130' INT TERM
	trap _link_pick_restore EXIT
	stty raw -echo <&3
	printf '\033[?25l%s\r\n\r\n' "$title" >&3
	_link_pick_draw "$cursor" "$selected" "$@" >&3
	while :; do
		key=$(dd bs=1 count=1 2>/dev/null <&3)
		case "$key" in
		"$(printf '\033')")
			key=$(dd bs=1 count=2 2>/dev/null <&3)
			case "$key" in
			"[A") key=k ;;
			"[B") key=j ;;
			*) continue ;;
			esac
			;;
		esac
		case "$key" in
		k) [ "$cursor" -gt 0 ] && cursor=$((cursor - 1)) ;;
		j) [ "$cursor" -lt $((count - 1)) ] && cursor=$((cursor + 1)) ;;
		" ")
			i=0
			for item in "$@"; do
				if [ "$i" = "$cursor" ]; then
					name="${item#*:}"
					case " $selected " in
					*" $name "*) selected=$(printf '%s' " $selected " | sed "s/ $name / /; s/^ *//; s/ *$//") ;;
					*) selected="${selected:+$selected }$name" ;;
					esac
				fi
				i=$((i + 1))
			done
			;;
		a)
			selected=""
			for item in "$@"; do selected="${selected:+$selected }${item#*:}"; done
			;;
		n) selected="" ;;
		"" | "$(printf '\r')" | "$(printf '\n')") break ;;
		q | "$(printf '\003')")
			printf '\r\n' >&3
			_link_pick_restore
			trap - EXIT INT TERM
			return 1
			;;
		esac
		printf '\033[%sA' "$lines" >&3
		_link_pick_draw "$cursor" "$selected" "$@" >&3
	done
	printf '\r\n' >&3
	_link_pick_restore
	trap - EXIT INT TERM
	local picked=""
	for item in "$@"; do
		name="${item#*:}"
		case " $selected " in
		*" $name "*) picked="${picked:+$picked }$name" ;;
		esac
	done
	printf '%s\n' "$picked"
}

_link_pick_restore() {
	[ -n "${LINK_PICK_STTY:-}" ] || return 0
	stty "$LINK_PICK_STTY" <&3 2>/dev/null
	printf '\033[?25h' >&3 2>/dev/null
	exec 3>&-
	LINK_PICK_STTY=""
}

_link_pick_or_die() {
	[ -t 0 ] && [ -t 1 ] || usage_error "the menu needs a terminal, name the configs" "$1"
	command -v stty >/dev/null 2>&1 || die_hint "stty not found" "install the coreutils-stty package"
}

_link_unpack() {
	local payload="$1" tmp="$2" svc ext f
	for svc in vpn proxy; do
		case "$svc" in
		vpn) ext=conf ;;
		*) ext=json ;;
		esac
		mkdir -p "$tmp/$svc"
		jq -r --arg ext ".$ext" ".$svc | keys[] | select(endswith(\$ext))" "$payload" | while IFS= read -r f; do
			case "$f" in
			*/* | .* | "") continue ;;
			esac
			if [ "$svc" = vpn ]; then
				jq -r --arg k "$f" ".vpn[\$k]" "$payload" >"$tmp/$svc/$f"
			else
				jq --arg k "$f" ".proxy[\$k]" "$payload" >"$tmp/$svc/$f"
			fi
		done
	done
}

# Servers offered a proxy config per protocol, <server>-<protocol>, and now
# offer them all as one, <server>-proxy. The first sync that sees it carries
# the selection, the pinned rules and the settings of the old ones over, and
# the sweep then drops the old ones. LINK_MERGED keeps "name priority
# reserved" for each, to set once the new config is placed.
LINK_MERGED=""

_link_merge_proxy() {
	local link="$1" dir="$2" f new prefix sid name old p prio res selected merged=0
	selected=$(_link_selected "$link")
	for f in "$dir"/*-proxy.json; do
		[ -f "$f" ] || continue
		new="${f##*/}"
		new="${new%.json}"
		prefix="${new%-proxy}-"
		! _find_section_by_name seedex-proxy config "$new" >/dev/null || continue
		old="" prio="" res=1
		for sid in $(uci -q show seedex-proxy | awk -F= -v l="'$link'" '
			$1 ~ /\.link$/ && $2 == l { sub(/^seedex-proxy\./, "", $1); sub(/\.link$/, "", $1); print $1 }'); do
			name=$(uci -q get "seedex-proxy.$sid.name")
			case "$name" in
			"$prefix"*) ;;
			*) continue ;;
			esac
			old="$old $name"
			p=$(uci -q get "seedex-proxy.$sid.priority")
			[ -n "$prio" ] && [ "${p:-0}" -le "$prio" ] 2>/dev/null || prio="${p:-0}"
			[ "$(uci -q get "seedex-proxy.$sid.reserved")" = 1 ] || res=0
		done
		[ -n "$old" ] || continue
		if ! _link_wanted "$selected" "*"; then
			for name in $old; do
				uci -q del_list "seedex-link.$link.config=$name"
			done
			uci add_list "seedex-link.$link.config=$new"
		fi
		# shellcheck disable=SC2086
		_link_repin "$new" $old
		LINK_MERGED="$LINK_MERGED $new $prio $res"
		_link_wanted "$selected" "*" || merged=1
		echo "merged proxy configs:$old into '$new'"
	done
	[ "$merged" = 0 ] || { uci commit seedex-link && log_change "updated link '$link' (config)"; }
}

# Rules pinned to any of the old configs follow the one replacing them.
_link_repin() {
	local new="$1" key val
	shift
	uci -q show seedex-router | sed -n "s/^\(seedex-router\.[^.]*\.iface\)='\(.*\)'$/\1 \2/p" |
		while read -r key val; do
			case " $* " in
			*" $val "*) ;;
			*) continue ;;
			esac
			uci set "$key=$new"
			key="${key%.iface}"
			echo "updated rule '$(uci -q get "$key.name" || echo unnamed)' (iface)"
		done
}

_link_merged_settle() {
	local sid
	# shellcheck disable=SC2086
	set -- $LINK_MERGED
	while [ $# -ge 3 ]; do
		if sid=$(_find_section_by_name seedex-proxy config "$1"); then
			uci set "seedex-proxy.$sid.priority=$2"
			[ "$3" != 1 ] || uci set "seedex-proxy.$sid.reserved=1"
		fi
		shift 3
	done
	LINK_MERGED=""
}

_link_sync_one() {
	local name="$1" tmp payload touched="" svc kind ext f keep rc err selected missing=0 seen c status=0
	_link_disabled "$name" && return 0
	tmp=$(mktemp -d)
	payload="$tmp/configs.json"
	if ! err=$(_link_fetch "$name" "$payload"); then
		rm -rf "$tmp"
		_link_record "$name" "error: $err"
		warn "link '$name': $err"
		return 1
	fi
	_link_unpack "$payload" "$tmp"
	_link_merge_proxy "$name" "$tmp/proxy"
	# A merge moves the rules pinned to the old configs over.
	[ -z "$LINK_MERGED" ] || touched="router"
	selected=$(_link_selected "$name")

	seen=""
	for svc in vpn proxy; do
		case "$svc" in
		vpn) kind=vpn ext=conf ;;
		proxy) kind=singbox ext=json ;;
		esac
		keep=""
		for f in "$tmp/$svc"/*."$ext"; do
			[ -f "$f" ] || continue
			c="${f##*/}"
			c="${c%.*}"
			seen="$seen $c"
			_link_wanted "$selected" "$c" || continue
			_link_place "$svc" "$name" "$f" "$kind"
			rc=$?
			# A version the box rejects leaves the one it runs in place.
			if [ "$rc" = 1 ]; then
				[ "$(_owner_of "$svc" "$c")" != "$name" ] || keep="$keep $c"
				continue
			fi
			[ "$rc" != 0 ] || touched="$touched $svc"
			keep="$keep $c"
		done
		! _link_sweep "$svc" "$name" "$keep" || touched="$touched $svc"
	done
	_link_merged_settle
	rm -rf "$tmp"
	# An unquoted * would turn into the files of the current directory.
	[ "$selected" = "*" ] || for c in $selected; do
		case " $seen " in
		*" $c "*) ;;
		*) missing=$((missing + 1)) ;;
		esac
	done

	if [ -n "$touched" ] && [ "${LINK_NO_APPLY:-0}" = 1 ]; then
		echo "synced link '$name' (pending until 'sdx apply')"
	elif [ -n "$touched" ]; then
		# Only the services the sync changed: pending edits of the others
		# wait for the user's own apply.
		for svc in vpn proxy router; do
			case " $touched " in
			*" $svc "*) ;;
			*) continue ;;
			esac
			# Repinned rules must not start a router nobody started.
			if [ "$svc" = router ] && ! seedex_service_registered router; then
				_svc router --commit
				continue
			fi
			_link_apply "$svc" || status=1
		done
		echo "synced link '$name'"
	else
		echo "link '$name' already up to date"
	fi
	if [ "$missing" -gt 0 ]; then
		_link_record "$name" "synced $missing"
		warn "link '$name': the server does not offer $missing of the selected configs"
	else
		_link_record "$name" "synced"
	fi
	return "$status"
}

_link_host() {
	local url="$1"
	url="${url#*://}"
	url="${url%%/*}"
	case "$url" in
	\[*\]*)
		url="${url#[}"
		url="${url%%]*}"
		;;
	*) url="${url%%:*}" ;;
	esac
	printf '%s\n' "$url"
}

_link_expose() {
	local host ip
	host=$(_link_host "$1")
	nft list table inet seedex_router >/dev/null 2>&1 || return 0
	for ip in $(seedex_resolve "$host" 4) $(seedex_resolve "$host" 6); do
		case "$ip" in
		*:*) nft add element inet seedex_router endpoint_ips6 "{ $ip }" 2>/dev/null ;;
		*) nft add element inet seedex_router endpoint_ips "{ $ip }" 2>/dev/null ;;
		esac
	done
	case "$host" in
	*:*) nft add element inet seedex_router endpoint_ips6 "{ $host }" 2>/dev/null ;;
	*[0-9].[0-9]*) nft add element inet seedex_router endpoint_ips "{ $host }" 2>/dev/null ;;
	esac
}

_link_apply() {
	_svc "$1" apply >/dev/null
	case $? in
	0 | "$SVC_NOOP") return 0 ;;
	esac
	return 1
}

link_add() {
	local name="${1:-}" url="${2:-}" token="${3:-}" fp="${4:-}" offered key
	local sig="sdx link add <name> <url> <token> <fingerprint>"
	[ $# -ge 4 ] && [ -n "$token" ] || usage_error "missing argument" "$sig"
	_link_check_name "$name" "$sig"
	case "$url" in
	https://?*) ;;
	*) usage_error "the url must start with https://" "$sig" ;;
	esac
	case "$fp" in
	sha256//?*) ;;
	*) usage_error "the fingerprint must start with sha256//" "$sig" ;;
	esac
	shift 4
	no_args "$sig" "$@"
	! uci -q get "seedex-link.$name" >/dev/null 2>&1 || die_hint "link '$name' already exists" "sdx link remove $name"

	for key in "$name=link" "$name.url=${url%/}" "$name.token=$token" "$name.fingerprint=$fp"; do
		uci set "seedex-link.$key" || {
			uci -q revert seedex-link
			die "link '$name' could not be saved"
		}
	done
	uci commit seedex-link || die "link '$name' could not be saved"
	log_change "added link '$name'"
	_link_expose "$url"
	echo "added link '$name'"
	offered=$(_link_offer "$name") || exit $?
	if [ -z "$offered" ]; then
		echo "link '$name' offers no configs"
	elif [ -t 0 ] && [ -t 1 ]; then
		link_select "$name"
	else
		hint "sdx link select $name"
	fi
}

_link_drop_configs() {
	local svc status=0
	for svc in vpn proxy; do
		! _link_sweep "$svc" "$1" "" || _link_apply "$svc" || status=1
	done
	return "$status"
}

link_remove() {
	local name="${1:-}" sig="sdx link remove <name>" status=0
	_link_check_name "$name" "$sig"
	shift
	no_args "$sig" "$@"
	_link_section "$name"
	_link_drop_configs "$name" || status=1
	uci delete "seedex-link.$name"
	uci commit seedex-link || die "link '$name' could not be removed"
	rm -f "${LINK_RUNDIR:?}/${name:?}"
	log_change "removed link '$name'"
	echo "removed link '$name'"
	return "$status"
}

link_toggle() {
	local action="$1" name="${2:-}" sig="sdx link $1 <name>" disabled=0 was=0
	_link_check_name "$name" "$sig"
	shift 2
	no_args "$sig" "$@"
	_link_section "$name"
	[ "$action" = enable ] || disabled=1
	! _link_disabled "$name" || was=1
	[ "$was" != "$disabled" ] || {
		echo "link '$name' already ${action}d"
		return 0
	}
	if ! uci set "seedex-link.$name.disabled=$disabled" || ! uci commit seedex-link; then
		die "link '$name' could not be saved"
	fi
	log_change "${action}d link '$name'"
	echo "${action}d link '$name'"
	if [ "$disabled" = 1 ]; then
		_link_drop_configs "$name"
	else
		_link_sync_one "$name"
	fi
}

# The links as the box holds them, without their tokens or a request to the
# server.
link_show() {
	local n selected
	for n in "$@"; do
		_link_check_name "$n" "sdx link show [<name> …]"
	done
	for n in "$@"; do
		_link_section "$n"
	done
	# shellcheck disable=SC2046
	[ $# -gt 0 ] || set -- $(_link_names)
	[ $# -gt 0 ] || echo "no links"
	for n in "$@"; do
		selected=$(_link_selected "$n")
		case "$selected" in
		"*") selected=all ;;
		"") selected=none ;;
		esac
		echo "$n:"
		echo "  sync: $(_link_disabled "$n" && echo disabled || echo enabled)"
		echo "  selection: $(printf '%s' "$selected" | sed 's/ /, /g')"
	done
}

link_offers() {
	local name="${1:-}" sig="sdx link offers <name>" offered svc c found mark
	_link_check_name "$name" "$sig"
	shift
	no_args "$sig" "$@"
	_link_section "$name"
	_link_enabled "$name"
	offered=$(_link_offer "$name") || exit $?
	echo "$name:"
	for svc in vpn proxy; do
		found=0
		for c in $offered; do
			[ "${c%%:*}" = "$svc" ] || continue
			[ "$found" = 1 ] || echo "  $svc"
			found=1
			c="${c#*:}"
			mark=0
			[ "$(_owner_of "$svc" "$c")" != "$name" ] || mark=1
			echo "    $(seedex_mark "$mark") $c"
		done
		[ "$found" = 1 ] || echo "  $svc: none"
	done
}

_owner_of() {
	local sid
	sid=$(_find_section_by_name "seedex-$1" config "$2") || return 0
	uci -q get "seedex-$1.$sid.link"
}

link_select() {
	local name="${1:-}" c offered picked sig="sdx link select <name> [<config> … | --all | --none]"
	_link_check_name "$name" "$sig"
	shift
	case "${1:-}" in
	--all | --none)
		c="$1"
		shift
		no_args "$sig" "$@"
		set -- "$c"
		;;
	*)
		for c in "$@"; do
			case "$c" in
			-*) usage_error "unknown option '$c'" "$sig" ;;
			"" | *[!A-Za-z0-9._-]*) usage_error "invalid config name '$c'" "$sig" ;;
			esac
		done
		;;
	esac
	_link_section "$name"
	_link_enabled "$name"
	if [ $# -eq 0 ]; then
		_link_pick_or_die "$sig"
		offered=$(_link_offer "$name") || exit $?
		[ -n "$offered" ] || {
			echo "link '$name' offers no configs"
			return 0
		}
		picked=$(_link_selected "$name")
		[ "$picked" = "*" ] && picked=$(printf '%s\n' "$offered" | sed 's/^[^:]*://' | tr '\n' ' ')
		# shellcheck disable=SC2086
		picked=$(_link_pick "$name — space: toggle, enter: confirm, a: all, n: none, q: cancel" "$picked" $offered) || {
			echo "link '$name' left as it was"
			return 0
		}
		# shellcheck disable=SC2086
		set -- $picked
	fi
	# Without a terminal, an empty selection needs a word of its own.
	[ "${1:-}" != "--none" ] || set --
	[ "${1:-}" != "--all" ] || set -- "*"
	picked=$(_link_selected "$name")
	uci -q delete "seedex-link.$name.config"
	for c in "$@"; do
		uci add_list "seedex-link.$name.config=$c"
	done
	uci commit seedex-link || die "link '$name' could not be saved"
	[ "$picked" = "$(_link_selected "$name")" ] || log_change "updated link '$name' (config)"
	case "$*" in
	"") picked=none ;;
	"*") picked=all ;;
	*) picked=$(printf '%s' "$*" | sed 's/ /, /g') ;;
	esac
	echo "updated link '$name' (selection: $picked)"
	LINK_NO_APPLY=1
	_link_sync_one "$name"
}

# A protocol as the server takes it over a link.
_link_check_protocol() {
	case "$1" in
	[!A-Za-z0-9]* | *[!A-Za-z0-9._:=+-]*) usage_error "invalid protocol '$1'" "$2" ;;
	esac
	[ "${#1}" -le 64 ] || usage_error "invalid protocol '$1'" "$2"
}

link_run() {
	local name="${1:-}" tmp code body rc svc proto yes=0
	local sig="sdx link run <name> {vpn|proxy} rotate [--yes] [<protocol>]"
	_link_check_name "$name" "sdx link run <name> [<command> …]"
	shift
	_link_section "$name"
	_link_enabled "$name"
	case "${1:-} ${2:-}" in
	"vpn rotate" | "proxy rotate")
		svc="$1"
		shift 2
		[ "${1:-}" != --yes ] || {
			yes=1
			shift
		}
		proto="${1:-}"
		[ $# -eq 0 ] || {
			case "$proto" in
			-*) usage_error "unknown option '$proto'" "$sig" ;;
			"") usage_error "missing protocol" "$sig" ;;
			esac
			_link_check_protocol "$proto" "$sig"
			shift
			no_args "$sig" "$@"
		}
		[ "$yes" = 1 ] || confirm "$sig" "rotate $svc credentials on link '$name' for ${proto:-all configured protocols}? Existing clients stop working."
		set -- "$svc" rotate --yes ${proto:+"$proto"}
		;;
	esac
	tmp=$(mktemp)
	code=$(jq -n --args '{args: $ARGS.positional}' -- "$@" |
		_link_curl "$name" /v1/run -o "$tmp" -w '%{http_code}' --max-time 130 \
			-H 'Content-Type: application/json' --data-binary @- 2>/dev/null) || {
		rc=$?
		rm -f "$tmp"
		die "link '$name': $(_link_unreachable "$name" "$rc")"
	}
	body=$(cat "$tmp")
	rm -f "$tmp"
	case "$code" in
	200) ;;
	401) die_hint "link '$name': the server rejected the token" "pair again" ;;
	403) die "link '$name': $body" ;;
	404) die_hint "link '$name': the server does not support commands" "update seedex-agent" ;;
	*) die "link '$name': the server answered HTTP $code" ;;
	esac
	printf '%s' "$body" | jq -r '.output // empty | select(length > 0)'
	printf '%s' "$body" | jq -r '.error // empty | select(length > 0)' >&2
	rc=$(printf '%s' "$body" | jq -r '.code // 1')
	if [ "$(printf '%s' "$body" | jq -r '.changed')" = true ]; then
		_link_sync_one "$name" || [ "$rc" != 0 ] || rc=1
	fi
	return "$rc"
}

link_sync() {
	local name="${1:-}" n status=0 sig="sdx link sync [<name>]"
	if [ $# -gt 0 ]; then
		_link_check_name "$name" "$sig"
		shift
		no_args "$sig" "$@"
		_link_section "$name"
		_link_enabled "$name"
		_link_sync_one "$name"
		return
	fi
	for n in $(_link_names); do
		_link_sync_one "$n" || status=1
	done
	return "$status"
}

link_status() {
	local n url state ts when mark n_vpn n_proxy any=0
	for n in $(_link_names); do
		[ "$any" = 1 ] || echo "Link:"
		any=1
		url=$(uci -q get "seedex-link.$n.url")
		mark=0
		when="never synced"
		if [ -f "$LINK_RUNDIR/$n" ]; then
			read -r ts state <"$LINK_RUNDIR/$n"
			when="$((($(date +%s) - ts) / 60)) min ago"
			case "$state" in
			synced) mark=1 ;;
			"synced "*) when="$when, ${state#synced } selected missing" ;;
			error:*) when="$when, ${state#error: }" ;;
			esac
		fi
		n_vpn=$(uci -q show seedex-vpn | grep -c "\.link='$n'")
		n_proxy=$(uci -q show seedex-proxy | grep -c "\.link='$n'")
		if _link_disabled "$n"; then
			printf '  %s %-10s %-32s disabled\n' "$(seedex_mark 0)" "$n" "$url"
			continue
		fi
		printf '  %s %-10s %-32s %s vpn, %s proxy, %s\n' "$(seedex_mark "$mark")" "$n" "$url" "$n_vpn" "$n_proxy" "$when"
	done
	[ "$any" = 1 ] || printf '%-10s none\n' "Link:"
}

svc_help() {
	cat <<EOF
show [<name> …]	Show the links of this box, without their tokens
offers <name>	Show the configs the server offers
add <name> <url> <token> <fingerprint>	Pair with a server: its 'sdx link add <router>' prints
	this command
select <name> [<config> … | --all | --none]	Choose the configs to import, in a menu without names
sync [<name>]	Pull the configs now and restart the services they
	change; cron does it every 30 minutes
enable <name>	Resume sync and pull the selected configs
disable <name>	Pause sync and drop the configs the link delivered
run <name> [<command> …]	Run sdx on the server: status, vpn add, proxy add …
remove <name>	Unpair and drop the configs the link delivered
EOF
}

svc_dispatch() {
	local action="$1"
	shift

	case "$action" in
	status)
		no_args "sdx link status" "$@"
		link_status
		;;
	enable | disable) link_toggle "$action" "$@" ;;
	*) "link_$action" "$@" ;;
	esac
}
