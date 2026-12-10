<p align="center">English | <a href="https://docs.seedex.net/ru/developer-guide/seedex-box#участие">Русский</a></p>

# Contributing to Seedex OpenWrt

Bug reports, suggestions, and pull requests are welcome. This page describes how to report a problem and how to get a change merged.

## Report a bug

Open an issue with:

* The OpenWrt version and the router model.
* The output of `sdx version`, `sdx`, and `sdx logs`.
* What you did, what you expected, and what happened instead.

Strip keys, tokens, certificate fingerprints, and public IP addresses from the output before posting it.

## Suggest a change

A small fix goes straight to a pull request. A new feature or a change in behavior starts with an issue, so that the approach is agreed on before you spend time on it.

## Set up

The build needs Docker. The lint needs shfmt 3.13 and shellcheck 0.12. Trying a build needs a router on OpenWrt 24.10.2 or later. The [developer guide](https://docs.seedex.net/developer-guide/seedex-box) describes the project structure, the build, and how to install a build on a router.

## Code style

* The router package runs on BusyBox `ash`. Write POSIX `sh`: no arrays, no `[[ ]]`, no `local` outside functions, nothing that `ash` lacks. `build.sh` is the one script that runs on the developer's machine, and it uses `bash`.
* Formatting is what shfmt produces and what `.editorconfig` sets: tabs in shell, two spaces elsewhere, lines up to 100 characters.
* Every shell file passes shellcheck with the rules in `.shellcheckrc`. Fix the warning rather than adding `# shellcheck disable`.
* The LuCI views are plain JavaScript that the browser runs as it is: no build step, no dependencies. The rpcd backend is a shell script like the rest.
* Match the surrounding code: naming, comment density, and the way errors are reported.

## CLI contract

This `sdx` contract applies to Seedex Agent on the server and Seedex Box on OpenWrt. The services and their startup order may differ. The command grammar, output streams, and exit codes are the same.

### Grammar

```text
sdx
sdx <service>
sdx <service> <action> [<args> …]
sdx <global> [<args> …]
```

`sdx` and `sdx status` show the status of the entire installation. `sdx <service>` and `sdx <service> status` show the status of one service. The short and explicit forms produce the same result and exit code.

| | Agent | Box |
|---|---|---|
| Services | `vpn`, `proxy`, `link` | `router`, `vpn`, `proxy`, `dns`, `link` |
| Shared global commands | `status`, `start`, `stop`, `restart`, `logs`, `help`, `version` | Same as Agent |
| Additional global commands | `firewall [setup\|status]`, `ip-sync` | `import`, `changes`, `apply`, `revert`, `priority`, `reserve`, `unreserve` |

Only the listed commands are available without a service name. An action supported by multiple services does not become a global command. In particular, `config`, `show`, `add`, `update`, `enable`, `disable`, `remove`, `export`, `reset`, and `rotate` do not dispatch across services. On Box, global `changes`, `apply`, and `revert` cover pending changes for `router`, `vpn`, `proxy`, and `dns`. These services also offer their own forms of those commands.

### Link on Box

- `sdx link status` shows the status of Box's own links.
- `sdx link show [<name> …]` shows local link records without tokens: all records if no names are given, or just the named records. It does not fetch configurations from the server.
- `sdx link offers <name>` shows the configurations offered by the server for the named link.
- `sdx link run <name> [<command> …]` runs an allowed Agent command. Without `<command>`, it shows Agent status. The old `sdx link <name> …` form is not supported: an unknown action is not treated as a link name.

### Records and changes

Use the verbs `show`, `add`, `update`, `remove`, `enable`, and `disable` where the service supports the action. The record key comes before the parameters. Not every service implements every verb: for example, Box takes VPN and Proxy configurations through `sdx import`.

| Service | Record type | Key |
|---|---|---|
| Agent `vpn` | Client | Protocol and client name. The name is unique within the protocol and optional in `add <protocol> [<name>]` |
| Agent `proxy` | Protocol | Protocol name. For example, in `add <protocol> <port>`, the port is a parameter |
| Agent `link` | Router | Router name |
| Box `router` | Rule | Rule name |
| Box `vpn`, `proxy` | Configuration | Configuration name |
| Box `link` | Link | Link name |

There are no numeric selectors such as `#0` or `#1`. Output and examples use public names, not list positions or internal UCI IDs.

On Box, edits to `router`, `vpn`, `proxy`, and `dns` records or settings, including ordinary imports, stay pending until `apply`. `changes` shows the type and name of each affected record plus the changed keys, without values or raw UCI lines. `revert` discards pending changes. `reset` takes effect immediately. With a record name, `enable` and `disable` change the record; without one, they change the service state immediately. `priority`, `reserve`, and `unreserve` remain global and update the saved configuration immediately, without `apply`. Box Link help explains what is saved immediately and which received configurations wait for `apply`.

### Import on Box

For a directory or subscription import, the command prints one summary line to `stdout`:

```text
imported N, failed M, skipped K
```

- `imported`: successful imports. The records stay pending until `apply`.
- `skipped`: non-errors while processing a directory or subscription, such as an unsupported file in a directory or a link with an unsupported scheme or transport.
- `failed`: errors such as a malformed link, a configuration that fails validation, a name conflict without `--force`, or an unavailable subscription.

`skipped` applies **only** when processing a directory or subscription. When a single file or link is specified explicitly, an unknown file type, unsupported scheme, or unsupported transport counts as a failure (`failed`, exit code `1`).

Within one import, distinct links with the same original name get suffixes `-2`, `-3`, and so on in input order, regardless of which names are already taken. Reimporting the same input produces the same names. Both files and links are reported as `imported proxy config 'srv'`; a renamed link as `imported proxy config 'srv' as 'srv-2'`. Conflicts with existing records are checked against the final name and count as failures without `--force`.

`uri.sh` distinguishes unsupported links from malformed ones so the importer can count them separately without parsing diagnostics. Skips alone do not affect the exit code. If any item fails, the command exits with `1`; successful imports stay pending. Individual errors go to `stderr`.

### Help

`help`, `-h`, and `--help` work at the top level and after a service name, including `sdx link help`. An explicit help request writes only to `stdout`, returns `0`, and takes no action.

In both help and invocation errors, the command signature line starts with lowercase `usage:`. That line goes to `stderr` on error.

In signatures, `<arg>` marks a required operand, `[ … ]` an optional part, `{a|b}` a choice, and `…` repetition. Use `key=value` for parameters and `<dir>` for directories. The signature column is 30 characters wide; for a long signature, the description starts on the next line.

Global help lists commands available without a service name. Service help names the record type, gives exact signatures, and indicates which changes take effect immediately. Global and service help each describe their form of `logs` and point to `logread` on Box or `journalctl` on Agent for more detailed filtering. An unknown command does not print the full help text.

### Output and diagnostics

- **`stdout`** carries results, help, and success messages. An ordinary success line starts with a lowercase letter and has no final period: `<verb> <type> '<name>'[ (<detail>)]`, where `<verb>` is in the past tense. For example: `added wg client 'phone'`. Empty lists are explicit, for example `no vpn configs`. Table headings are uppercase.
- **`stderr`** carries errors, warnings, and confirmation prompts. The main line starts with `sdx:`. If a hint is needed, it goes on its own line: `hint: <next-step>` (a command or the next step to take). Service diagnostics do not go to `stdout` during a global invocation.
- **Exports** are not mixed with messages. When `export` writes a configuration or link to `stdout`, that stream contains only the exported data. On Agent, `vpn config` and `proxy config` show only non-secret settings; `export` provides client configurations and links. The token printed by `link add` remains an explicit result of that action.

An invalid invocation looks like this:

```text
sdx: unknown action 'foo'
usage: sdx <service> <action> [<args> …]
see 'sdx help'
```

For a service-specific error, `usage:` gives the applicable signature and the last line points to `sdx <service> help`. An explicitly named but missing record produces an error such as:

```text
sdx: config 'home' not found
```

### Global service control

`sdx start`, `sdx stop`, and `sdx restart` preserve each platform's service order and dependencies. **Output order is independent of execution order.** After the operation, the CLI prints one outcome line per participating service: `vpn`, `proxy`, `link` on Agent; `router`, `vpn`, `proxy`, `dns` on Box. Box Link does not participate in process control.

Success, skips, and unchanged states go to `stdout`, for example `vpn: started`. The possible outcomes are `started`, `stopped`, `restarted`, `already running`, `already stopped`, `disabled, skipped`, and `not configured`. Failures go to `stderr` as `sdx: <service>: <reason>`. The overall exit code is `1` if any required step fails. Skipping a disabled or unconfigured service is not, by itself, an error.

### Exit codes and no-ops

| Code | Meaning |
|---|---|
| `0` | Success, including valid invocations that require no change |
| `1` | Runtime error: a record was not found or an operation failed or completed only partly. Also used for cancellation after a confirmation prompt |
| `2` | Invalid invocation: unknown command, action, option, or key; missing, extra, or malformed argument; missing required service; or missing confirmation in a non-interactive invocation |

Validate arguments before changing state. If a command accepts multiple names, check that **all** named records exist before making the first change. If any named record is missing, return `1` without changing anything. A validation failure must not be lost in command substitution or turned into success with an empty list.

If an existing object is already in the requested state, the CLI returns `0` and reports that in one line. Empty `apply` and `revert` also return `0`, with `nothing to apply` or `nothing to revert`. With no pending changes, both `sdx changes` and `sdx <service> changes` print `no pending changes` to `stdout` and return `0`. The internal `SVC_NOOP` code is not exposed.

### Confirmation for destructive actions

`reset`, `rotate`, and `remove --all` require an explicit service and confirmation wherever the corresponding form is supported. A named `remove`, `revert`, and `import --force` do not require extra confirmation.

- With a terminal, the CLI validates arguments first, then explains what will be affected and prompts on `stderr`. The default answer is no. A negative answer, empty answer, or end of input produces `sdx: cancelled` on `stderr` and exits with `1`, without changes.
- For a local invocation, `--yes` and `-y` skip the prompt. They belong to the action, not the CLI as a whole. If there is no terminal and neither `--yes` nor `-y` is supplied, the command returns `2` without changing anything.
- For an allowed destructive action via `sdx link run`, **Box prompts on its own terminal**. On confirmation, it sends Agent `--yes` immediately after the action. In a non-interactive invocation, the user supplies the flag in the same position: `sdx link run <name> vpn rotate --yes [<protocol>]`. Without the flag, Box returns `2` without sending the command. Link accepts `--yes` only once, immediately after an allowed action that requires confirmation. A repeat or any other position is rejected. `-y` and other arguments starting with a hyphen are still rejected over Link.

Remote `rotate` is supported only when both Box and Agent are upgraded. There is no fallback for an older peer.

### Writing logs

Log an immediate change at `info` after it happens. Use the affected service's tag (`seedex-<service>`), even for a global invocation. Use `seedex` for events that do not belong to one service: on Agent, `firewall setup` uses `seedex`, while `ip-sync` uses `seedex-vpn`. A service event has the form `<service>: <message>`, where `<message>` describes the change. Do not log secret field values, keys, passwords, tokens, access links, or exports. Do not log a no-op as a change.

On Box, staging an edit does not count as a completed change. Before `apply`, the CLI parses each service's `uci changes`. **After a successful `commit`**, it logs one `info` line per affected record, with changed key names but no values:

```text
vpn: added config 'home'
router: updated rule 'direct' (type, iface)
proxy: removed config 'backup'
```

If `commit` fails, those lines are not written. If the data is saved but the subsequent restart fails, report that failure separately. `revert` does not write change entries to the log.

### Reading logs

```text
sdx logs [-f]
sdx <service> logs [-f]
```

The first form shows Seedex logs for all services, the second for one service. Without `-f`, the command prints available entries and exits. With `-f`, it keeps reading new entries. No other options or operands are accepted. An extra argument or unknown option returns `2` before the log reader is started. Arguments are not forwarded to `logread` or `journalctl`. Entries go to `stdout`; diagnostics go to `stderr`.

- **Box:** the command reads `logread` and filters by **exact tag**, not by a substring of the log line. `sdx logs` includes entries tagged `seedex` or `seedex-<service>` for any Box service. `sdx <service> logs` includes only the named service's `seedex-<service>` tag. LuCI (`rpcd do_logs`) calls `sdx logs` or `sdx <service> logs` without passing `-e`.
- **Agent:** the service form reads `journalctl -t seedex-<service>`. The global form uses one query across `seedex` and all Agent service tags.
- For detailed filtering, help points to `logread` on Box or `journalctl` on Agent. The README and user guide describe both forms and the `-f` flag. Native arguments are not forwarded.

When installing or upgrading Agent, the installer checks for `/var/log/journal/<machine-id>/system.journal`, using the machine ID from `/etc/machine-id`. If the file is missing, it warns on `stderr` and suggests setting `Storage=persistent` and restarting `systemd-journald`. The warning does not stop installation. The installer does not change journald settings. Existing log files and logrotate configurations are left in place.

### Version

`sdx version`, `sdx --version`, and `sdx -V`, without extra arguments, print exactly one line, `sdx <version>`, to `stdout` and return `0`. Agent reads the installed CLI version; Box reads the version of the installed `seedex-box` package. If the version cannot be determined, the line is `sdx unknown`. Lowercase `-v` is reserved and does not show the version: `sdx -v` returns `2`.

### Contract changes

When changing public behavior, update the affected command's help, the README, and both language versions of the user guide. Call out breaking changes explicitly:

- Commands without a service are limited to the global list: `sdx config`, `sdx export`, `sdx rotate`, and `sdx add` on Agent, plus `sdx reset` and `sdx export` on Box now return `2`.
- Public names replace numeric selectors such as `#N`.
- Remote execution moves from `sdx link <name> …` to `sdx link run <name> …`.
- On Box, `sdx link show` now shows **local links**. The list of configurations offered by the server moves to `sdx link offers <name>`.
- `reset`, `rotate`, and `remove --all` require confirmation.
- Remote `rotate` over Link is supported only when both Box and Agent are upgraded. There is no fallback for an older peer.
- On Agent, `sdx vpn config` and `sdx proxy config` no longer show secrets. `export` provides client configurations and links.
- Global `start`, `stop`, and `restart` report one outcome per service, in a fixed order. Individual `start`, `stop`, and `restart` also print their outcome.
- On Agent, global `start` and `restart` skip units disabled in systemd.
- Agent logs move from files to journald.
- On Box, `changes` shows records and changed key names without values, instead of raw UCI lines. If there are no changes, it prints `no pending changes`.
- `sdx logs` on Box no longer forwards native options.

## Check

Run the lint before you push:

```sh
make lint
```

It runs shfmt and shellcheck over every shell file. It also checks the JavaScript syntax and validates the JSON. CI runs the same target on every push and pull request.

There is no automated test suite. Build the packages with `make build`, install them on a router, and exercise the change: the affected `sdx` commands, plus the LuCI page if the change touches it. Say in the pull request what you tested and on which OpenWrt version.

## Commits

* One topic per commit. A follow-up fix goes into the commit it fixes, not into a second one.
* The subject is lowercase, present tense, and prefixed with the area: `router: list matchers replace, add-, del-`, `link: menu keeps only offered configs`, `install: reinstall local ipk of the same version`. Areas: the services (`vpn`, `proxy`, `router`, `dns`, `link`), `cli` (the `sdx` dispatcher, help, behavior shared by several services), `import`, `install`, `package`, `luci`, and `docs`.
* Leave `version` alone. Maintainers bump it with `make bump` at release time; a `v*` tag builds the feed.

## Pull requests

* Target `main` and keep the change small enough to review in one sitting.
* Describe what the change does and why. Link the issue if there is one.
* A change in user-facing behavior also updates the documentation: the README here and the pages in [seedex-docs](https://github.com/aggnostos/seedex-docs), where the English page mirrors the Russian one.
* CI must pass.

## License

Contributions are accepted under the project's [GPL-2.0](LICENSE) license. The Seedex name and logo are covered by the [trademark policy](https://docs.seedex.net/trademark), not by the license.
