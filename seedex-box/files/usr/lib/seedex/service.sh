# shellcheck shell=ash
SVC_NOOP=3
SVC_ID="seedex-$SVC_NAME"
TAG="$SVC_ID"
SVC_EFFECT="Entry and settings changes wait for apply; service control and reset take effect immediately."

_uci_sanitize_id() {
	local id
	id=$(echo "$1" | sed 's/[^A-Za-z0-9_]/_/g')
	[ -n "$id" ] || id="unnamed"
	printf '%s\n' "$id"
}

_section_id_at() {
	uci -X -q show "${1}.@${2}[$3]" 2>/dev/null | head -1 | cut -d. -f2 | cut -d= -f1
}

_find_section_by_name() {
	local config="$1" type="$2" want="$3" idx=0
	while uci -q get "${config}.@${type}[$idx]" >/dev/null 2>&1; do
		if [ "$(uci -q get "${config}.@${type}[$idx].name")" = "$want" ]; then
			_section_id_at "$config" "$type" "$idx"
			return 0
		fi
		idx=$((idx + 1))
	done
	return 1
}

_uci_set_if() {
	local section="$1" key="$2" val="$3"
	[ -n "$val" ] && uci set "${section}.${key}=${val}"
}

# The UCI paths of the named entries, one per line. All of them must exist
# before the first one changes.
_sections_at() {
	local config="$1" type="$2" sig="$3" ref sid
	shift 3
	[ $# -gt 0 ] || usage_error "missing name" "$sig"
	for ref in "$@"; do
		case "$ref" in
		"") usage_error "missing name" "$sig" ;;
		-*) usage_error "unknown option '$ref'" "$sig" ;;
		esac
	done
	for ref in "$@"; do
		sid=$(_find_section_by_name "$config" "$type" "$ref") ||
			die "$type '$ref' not found"
		printf '%s\n' "${config}.${sid}"
	done
}

_section_set_enabled() {
	local config="$1" type="$2" action="$3" paths path ref value=1
	shift 3
	[ "$action" = enable ] || value=0
	paths=$(_sections_at "$config" "$type" "sdx $SVC_NAME $action [<name> …]" "$@") || exit $?
	for ref in "$@"; do
		path="${paths%%
*}"
		paths="${paths#*
}"
		if [ "$(uci -q get "${path}.enabled" || echo 0)" = "$value" ]; then
			echo "$type '$ref' already ${action}d"
			continue
		fi
		uci set "${path}.enabled=${value}" || die "cannot $action $type '$ref'"
		echo "${action}d $type '$ref'"
	done
}

_section_set() {
	local config="$1" type="$2" label="$3" ref="$4" cmd="$5" allowed="$6"
	shift 6

	local path
	path=$(_sections_at "$config" "$type" "sdx $cmd <name> key=value …" "$ref") || exit $?
	[ $# -gt 0 ] || usage_error "missing key=value" "sdx $cmd <name> key=value …"

	local arg key val k ok changes=0
	for arg in "$@"; do
		key="${arg%%=*}"
		val="${arg#*=}"
		[ "$arg" != "$key" ] && [ -n "$key" ] || die "expected key=value, got: $arg"

		ok=0
		for k in $allowed; do [ "$k" = "$key" ] && ok=1; done
		[ "$ok" = "1" ] || die "cannot set '$key' here — it lives in the config file
settable: $allowed"

		uci set "${path}.${key}=${val}"
		echo "  $key=$val"
		changes=$((changes + 1))
	done

	echo "updated $label '$ref'"
}

_section_remove() {
	local config="$1" type="$2" paths path ref
	shift 2
	paths=$(_sections_at "$config" "$type" "sdx $SVC_NAME remove <name> …" "$@") || exit $?
	for ref in "$@"; do
		path="${paths%%
*}"
		paths="${paths#*
}"
		uci delete "$path" 2>/dev/null
		echo "removed $type '$ref'"
	done
}

_module_key_check() {
	case " $SVC_CONFIG_KEYS " in
	*" $1 "*) [ -n "$1" ] && return 0 ;;
	esac
	usage_error "unknown key '$1', one of: $SVC_CONFIG_KEYS" "$2"
}

svc_config() {
	local subcmd="${1:-}" key arg val sig
	[ $# -eq 0 ] || shift

	case "$subcmd" in
	"")
		for key in $SVC_CONFIG_KEYS; do
			val=$(uci -q get "$SVC_ID.main.$key")
			printf "%-20s %s\n" "$key" "${val:-(not set)}"
		done
		;;
	get)
		sig="sdx $SVC_NAME config get <key>"
		[ $# -gt 0 ] || usage_error "missing key" "$sig"
		_module_key_check "$1" "$sig"
		key="$1"
		shift
		no_args "$sig" "$@"
		val=$(uci -q get "$SVC_ID.main.$key")
		echo "${val:-(not set)}"
		;;
	set)
		sig="sdx $SVC_NAME config set key=value …"
		[ $# -gt 0 ] || usage_error "missing key=value" "$sig"
		for arg in "$@"; do
			case "$arg" in
			?*=*) _module_key_check "${arg%%=*}" "$sig" ;;
			*) usage_error "expected key=value, got '$arg'" "$sig" ;;
			esac
		done
		uci -q get "$SVC_ID.main" >/dev/null || uci set "$SVC_ID.main=$SVC_NAME"
		local keys=""
		for arg in "$@"; do
			uci set "$SVC_ID.main.$arg" || die "cannot set '${arg%%=*}'"
			keys="${keys:+$keys, }${arg%%=*}"
		done
		echo "updated $SVC_NAME settings ($keys)"
		;;
	*)
		usage_error "unknown action '$subcmd'" "sdx $SVC_NAME config [get <key> | set key=value …]"
		;;
	esac
}

_export_configs() {
	local uci_config="$1" type="$2" label="$3"
	local idx=0 emitted=0 name path

	while uci -q get "${uci_config}.@${type}[$idx]" >/dev/null 2>&1; do
		name=$(uci -q get "${uci_config}.@${type}[$idx].name")
		path=$(uci -q get "${uci_config}.@${type}[$idx].config")
		idx=$((idx + 1))

		[ -n "$path" ] || continue

		[ "$emitted" -gt 0 ] && echo
		emitted=$((emitted + 1))
		echo "# ${label}: ${name:-unnamed} (${path})"
		if [ -f "$path" ]; then
			cat "$path"
		else
			warn "config '$path' is missing"
		fi
	done

	[ "$emitted" -gt 0 ] || warn "no $label configs to export"
}

# Answers whether an import may replace the config that already carries this
# name: only with --force, never behind a link's back.
_import_may_replace() {
	local config="$1" sid="$2" name="$3" owner
	if [ "${SEEDEX_IMPORT_FORCE:-0}" != 1 ]; then
		die_hint "config '$name' already exists" "sdx import --force replaces it"
	fi
	owner=$(uci -q get "${config}.${sid}.link" 2>/dev/null)
	[ -z "$owner" ] || die_hint "config '$name' is managed by link '$owner'" "change it on the server"
}

# What an import brought in: <type> <name>. A link whose name another link
# of the import carries too gets a name of its own.
_imported() {
	local given="${SEEDEX_IMPORT_NAME:-$2}"
	if [ "$given" = "$2" ]; then
		echo "imported $1 '$2'"
	else
		echo "imported $1 '$given' as '$2'"
	fi
}

# A replacement must not take effect before 'apply', so it is written beside
# the config as <name>.new and recorded in the pending section.
_stage_config() {
	local src="$1" dir="$2" base staged

	base=$(basename "$src")
	seedex_config_dir_init
	staged="$dir/$base.new"
	cp "$src" "$staged" || die "cannot write $staged"
	chmod 600 "$staged"
	printf '%s\n' "$staged"
}

_swap_staged() {
	local idx=0 path staged
	while uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx]" >/dev/null 2>&1; do
		staged=$(uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx].staged")
		path=$(uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx].config")
		idx=$((idx + 1))
		[ -n "$staged" ] || continue
		uci -q delete "${SVC_ID}.@${SVC_SECTION}[$((idx - 1))].staged"
		[ -f "$staged" ] || continue
		mv "$staged" "$path" || die "cannot replace $path"
		chmod 600 "$path"
	done
}

_drop_staged() {
	local idx=0 staged
	while uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx]" >/dev/null 2>&1; do
		staged=$(uci -q get "${SVC_ID}.@${SVC_SECTION}[$idx].staged")
		[ -z "$staged" ] || rm -f "$staged"
		idx=$((idx + 1))
	done
}

_store_config() {
	local src="$1" dir="$2" dest base

	base=$(basename "$src")

	case "$base" in
	*[!A-Za-z0-9._-]*)
		die "invalid config name '$base': letters, digits, dot, dash and underscore only"
		;;
	esac

	seedex_config_dir_init
	dest="$dir/$base"
	cp "$src" "$dest" || die "cannot write $dest"
	chmod 600 "$dest"
	printf '%s\n' "$dest"
}

_reset_sections() {
	local config="$1"
	shift

	local type
	for type in "$@"; do
		while uci -q get "${config}.@${type}[0]" >/dev/null 2>&1; do
			uci delete "${config}.@${type}[0]" || break
		done
	done

	uci commit "$config"
}

# Prints how a service took an action, or fails with the reason: <service>
# <action> <answer of its init script>.
control_outcome() {
	local past reason
	case "$2" in
	stop) past=stopped ;;
	*) past="$2ed" ;;
	esac
	case "$3" in
	started | stopped) echo "$1: $past" ;;
	already)
		[ "$2" = stop ] || past=running
		echo "$1: already $past"
		;;
	disabled) echo "$1: disabled, skipped" ;;
	unconfigured) echo "$1: not configured" ;;
	*)
		reason="${3#error:}"
		warn "$1: ${reason:-$2 failed}"
		return 1
		;;
	esac
}

# Runs the init script: <init action> [<action to report>].
_svc_control() {
	local file answer
	file=$(mktemp) || die "cannot create a temporary file"
	SEEDEX_CONTROL_FILE="$file" /etc/init.d/"$SVC_ID" "$1" >/dev/null 2>&1
	answer=$(cat "$file")
	rm -f "${file:?}"
	control_outcome "$SVC_NAME" "${2:-$1}" "$answer"
}

svc_start() {
	if seedex_service_running "$SVC_NAME"; then
		control_outcome "$SVC_NAME" start already
	else
		_svc_control start
	fi
}

svc_enable() {
	if seedex_service_enabled "$SVC_NAME"; then
		echo "$SVC_NAME: already enabled"
	else
		rm -f "${SEEDEX_DISABLED_DIR:?}/${SVC_NAME:?}"
		log_change "enabled"
		echo "$SVC_NAME: enabled"
	fi
	svc_start
}

svc_disable() {
	if seedex_service_enabled "$SVC_NAME"; then
		mkdir -p "$SEEDEX_DISABLED_DIR"
		: >"$SEEDEX_DISABLED_DIR/$SVC_NAME"
		log_change "disabled"
		echo "$SVC_NAME: disabled"
	else
		echo "$SVC_NAME: already disabled"
	fi
	svc_stop
}

svc_stop() {
	if seedex_service_stopped "$SVC_NAME"; then
		control_outcome "$SVC_NAME" stop already
	else
		_svc_control stop
	fi
}

svc_restart() {
	if seedex_service_registered "$SVC_NAME"; then
		_svc_control restart
	else
		_svc_control start restart
	fi
}

# The pending changes: a line per entry with the keys they touch, never the
# values. uci prints a value as shell would quote it, so one that holds a
# line break runs over several lines.
svc_changes_list() {
	local sep sec type name keys key saved now shown all
	sep=$(printf '\037')
	uci changes "$SVC_ID" 2>/dev/null | awk -v p="$SVC_ID." -v q="'" '
		function bare(v) {
			sub("^" q, "", v)
			sub(q "$", "", v)
			gsub(q "\\\\" q q, q, v)
			return v
		}
		function scan(v,    i, c) {
			for (i = 1; i <= length(v); i++) {
				c = substr(v, i, 1)
				if (c == q) open = !open
				else if (c == "\\" && !open) i++
			}
		}
		{
			value = $0
			if (!open) {
				head = $0
				gone = (head ~ /^-/)
				sub(/^[-+~^|@]/, "", head)
				eq = index(head, "=")
				value = eq ? substr(head, eq + 1) : ""
				if (eq) head = substr(head, 1, eq - 1)
				sub(/[-+]$/, "", head)
				if (index(head, p) == 1) {
					split(substr(head, length(p) + 1), k, ".")
					sec = k[1]
					key = k[2]
					if (!(sec in seen)) order[++n] = sec
					seen[sec] = 1
					if (key == "" && gone) dropped[sec] = 1
					else if (key == "") type[sec] = bare(value)
					else if (!((sec, key) in touched)) {
						touched[sec, key] = 1
						keys[sec] = keys[sec] " " key
					}
					if (key == "name" && !gone) name[sec] = bare(value)
				}
			}
			scan(value)
		}
		END {
			for (i = 1; i <= n; i++) {
				sec = order[i]
				printf "%s\037%s\037%s\037%s\037%s\n", sec, type[sec], name[sec], keys[sec], dropped[sec]
			}
		}' | while IFS="$sep" read -r sec type name keys all; do
		saved=$(command uci -q get "$SVC_ID.$sec")
		now=$(uci -q get "$SVC_ID.$sec")
		type="${now:-${saved:-$type}}"
		if [ -n "$now" ]; then
			name=$(uci -q get "$SVC_ID.$sec.name")
		elif [ -n "$saved" ]; then
			name=$(command uci -q get "$SVC_ID.$sec.name")
		fi
		name="${name:-unnamed}"
		if [ -z "$now" ]; then
			[ -n "$saved" ] && echo "removed $type '$name'" ||
				echo "discarded unsaved $type '$name'"
			continue
		fi
		# A section dropped and written anew may lack options it had.
		[ -z "$all" ] || [ -z "$saved" ] || keys="$keys $(command uci -q show "$SVC_ID.$sec" |
			sed -n "s/^$SVC_ID\.[^.=]*\.\([^=]*\)=.*/\1/p" | tr '\n' ' ')"
		shown=""
		for key in $keys; do
			case " $shown " in
			*" $key "*) continue ;;
			esac
			[ "$(command uci -q get "$SVC_ID.$sec.$key")" != "$(uci -q get "$SVC_ID.$sec.$key")" ] || continue
			shown="${shown:+$shown }$key"
		done
		# staged names the file apply swaps in for the config.
		keys=$(printf '%s' "$shown" | sed 's/\bstaged\b/config/; s/ /, /g')
		keys="${keys:+ ($keys)}"
		if [ "$type" != "${SVC_SECTION:-}" ]; then
			echo "updated $SVC_NAME settings$keys"
		elif [ -n "$saved" ]; then
			echo "updated $type '$name'$keys"
		else
			echo "added $type '$name'$keys"
		fi
	done
}

svc_changes() {
	local lines
	lines=$(svc_changes_list)
	[ -n "$lines" ] || return "$SVC_NOOP"
	printf '%s\n' "$lines"
}

log_change() {
	log_info "$SVC_NAME: $*"
}

# Saves the pending changes, and only then records them in the log.
svc_commit() {
	local lines line
	lines=$(svc_changes_list)
	_swap_staged
	uci commit "$SVC_ID" || die "cannot save $SVC_NAME changes"
	[ -z "$lines" ] || printf '%s\n' "$lines" | sed "s/^\(added .*'\) (.*)$/\1/" | while IFS= read -r line; do
		case "$line" in
		"discarded unsaved "*) ;;
		*) log_change "$line" ;;
		esac
	done
}

svc_apply() {
	local pending
	pending=$(uci changes "$SVC_ID" 2>/dev/null)
	[ -n "$pending" ] || seedex_config_stale "$SVC_NAME" || return "$SVC_NOOP"
	if [ -n "$pending" ]; then
		svc_commit
		echo "applied $SVC_NAME changes"
	fi
	if [ -n "${SVC_RELOAD:-}" ] && seedex_service_running "$SVC_NAME"; then
		_svc_control reload
	else
		svc_restart
	fi
}

svc_revert() {
	[ -n "$(uci changes "$SVC_ID" 2>/dev/null)" ] || return "$SVC_NOOP"
	_drop_staged
	uci revert "$SVC_ID" || die "cannot revert $SVC_NAME changes"
	echo "reverted $SVC_NAME changes"
}

svc_export() {
	_export_configs "$SVC_ID" "$SVC_SECTION" "$SVC_NAME"
}

svc_reset() {
	local sig="sdx $SVC_NAME reset [--yes]" yes=0
	case "${1:-}" in
	--yes | -y)
		yes=1
		shift
		;;
	esac
	no_args "$sig" "$@"
	[ "$yes" = 1 ] || confirm "$sig" "reset $SVC_NAME and drop every entry and stored file?"
	/etc/init.d/"$SVC_ID" stop >/dev/null 2>&1
	_reset_sections "$SVC_ID" "$SVC_SECTION"
	[ -z "${SVC_STORE_DIR:-}" ] || rm -f "${SVC_STORE_DIR:?}"/*
	log_change "reset"
	echo "reset $SVC_NAME"
}

svc_show() {
	local paths path first=1
	[ $# -gt 0 ] || {
		_show_list
		return
	}
	paths=$(_sections_at "$SVC_ID" "$SVC_SECTION" "sdx $SVC_NAME show [<name> …]" "$@") || exit $?
	for path in $paths; do
		[ "$first" = 1 ] || echo
		first=0
		_show_one "$path"
	done
}

# The actions that every service answers the same way.
svc_common() {
	local action="$1"
	shift

	case "$action" in
	start | stop | restart | status | enable | disable | changes | apply | revert | export)
		no_args "sdx $SVC_NAME $action" "$@"
		"svc_$action"
		;;
	reset) svc_reset "$@" ;;
	config) svc_config "$@" ;;
	*) return 127 ;;
	esac
}

help_control() {
	cat <<EOF
start	Start the service
stop	Stop the service
restart	Restart the service
EOF
}

help_settings() {
	cat <<EOF
config	Show the settings
config get <key>	Show one setting
config set key=value …	Change settings, the keys are:
EOF
	# shellcheck disable=SC2086
	printf '\t%s\n' $SVC_CONFIG_KEYS
	cat <<EOF
changes	Show pending changes
apply	Save pending changes and restart the service
revert	Drop pending changes
EOF
}
