'use strict';
'require dom';
'require seedex.api as api';
'require seedex.page as page';

var SETTINGS = [
	{ key: 'default_route', label: _('Default route'), def: 'overlay', radio: [
		[ 'overlay', _('Tunnel'), _('Rules make exceptions.') ],
		[ 'direct', _('Direct'), _('Rules pick what goes through the tunnel.') ]
	] },
	{ key: 'kill_switch', label: _('Kill switch'), def: '1', radio: [
		[ '1', _('On'), _('Nothing meant for the tunnel leaves through the provider.') ],
		[ '0', _('Off'), _('Traffic continues without the tunnel.') ]
	] },
	{ key: 'watchdog_mode', label: _('Watchdog mode'), def: 'fastest', radio: [
		[ 'fastest', _('Fastest'), _('Moves to a clearly faster tunnel.') ],
		[ 'priority', _('Priority'), _('Moves to a tunnel of higher priority, never for speed.') ],
		[ 'failover', _('Failover'), _('Stays on a tunnel until it fails.') ]
	] },
	{ key: 'watchdog_interval', label: _('Watchdog interval'), def: '30', fold: true, hint: _('Seconds') },
	{ key: 'watchdog_timeout', label: _('Watchdog timeout'), def: '5', fold: true, hint: _('Seconds') },
	{ key: 'watchdog_url', label: _('Watchdog URL'), def: 'https://www.gstatic.com/generate_204', fold: true },
	{ key: 'watchdog_tolerance', label: _('Switch margin'), def: '100', fold: true,
	  hint: _('Milliseconds. In Fastest mode, another tunnel must be faster by more than this.') },
	{ key: 'watchdog_checks', label: _('Switch checks'), def: '3', fold: true,
	  hint: _('How many in a row the better tunnel must win') }
];

function splitList(text) {
	return text.split(/[\s,]+/).filter(function(v) { return v !== ''; });
}

function isMac(v) {
	return /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/i.test(v);
}

function isAddress(v) {
	return /^[0-9.]+(\/[0-9]+)?$/.test(v) || (v.indexOf(':') >= 0 && /^[0-9a-f:.]+(\/[0-9]+)?$/i.test(v));
}

function devices(s) {
	return L.toArray(s.client_mac).concat(L.toArray(s.client_ip));
}

function sites(s) {
	return L.toArray(s.domain).concat(L.toArray(s.ip));
}

function matches(s) {
	var own = devices(s), kind = _('Clients') + ': ';
	if (!own.length) {
		own = sites(s);
		kind = '';
	}
	var shown = own.slice(0, 2);
	if (own.length > 2)
		shown.push(_('%d more').format(own.length - 2));
	if (s.list_url)
		shown.push(_('list by URL'));
	if (s.list_path)
		shown.push(_('list from a file'));
	return shown.length ? kind + shown.join(', ') : _('(empty)');
}

function path(s) {
	if (s.type === 'block')
		return _('Block');
	if (s.type === 'direct')
		return _('Direct');
	return s.iface ? _('Tunnel: %s').format(s.iface) : _('Tunnel');
}

// What turns rule s (null for a new one) into what the form holds, as the
// arguments of 'sdx router add' or 'update'. Only what changed: 'domain=a,b'
// replaces the list, so an unchanged one would still show up as pending.
function ruleArgs(s, form) {
	var old = s || {};
	var clears = [], sets = [], args = [ s ? old.name : form.name ];

	// A list that keeps entries changes by them alone: add-domain=,
	// del-domain=, so that the pending changes show just those.
	[ 'client_mac', 'client_ip', 'domain', 'ip' ].forEach(function(key) {
		var now = form[key], was = L.toArray(old[key]);
		if (key === 'client_mac') {
			now = now.map(function(v) { return v.toLowerCase(); });
			was = was.map(function(v) { return v.toLowerCase(); });
		}
		if (now.join(',') === was.join(','))
			return;
		if (!now.length) {
			clears.push(key + '=');
			return;
		}
		var gone = was.filter(function(v) { return now.indexOf(v) < 0; });
		var added = now.filter(function(v) { return was.indexOf(v) < 0; });
		if (!was.length || gone.length + added.length >= now.length) {
			sets.push(key + '=' + now.join(','));
			return;
		}
		if (gone.length)
			sets.push('del-' + key + '=' + gone.join(','));
		if (added.length)
			sets.push('add-' + key + '=' + added.join(','));
	});

	[ [ 'list_url', 'del-url' ], [ 'list_path', 'del-path' ], [ 'list_refresh', 'del-refresh' ] ].forEach(function(f) {
		if (form[f[0]] === (old[f[0]] || ''))
			return;
		if (form[f[0]])
			sets.push(f[0] + '=' + form[f[0]]);
		else
			clears.push(f[1]);
	});

	var wasDns = L.toArray(old.dns).join(',');
	if (form.dns !== wasDns)
		sets.push('dns=' + (form.dns || 'default'));

	if (!s)
		return args.concat([ 'type=' + form.type ], form.iface ? [ 'iface=' + form.iface ] : [], sets);

	if (form.name !== old.name)
		args.push('name=' + form.name);
	if (form.iface !== (old.iface || ''))
		args.push('iface=' + form.iface);
	// What a save clears goes before the type, and what it adds after: a
	// rule of clients must lose them before it blocks, and a blocking one
	// must turn before it takes them.
	return args.concat(clears, form.type !== (old.type || 'overlay') ? [ 'type=' + form.type ] : [], sets);
}

function removeRule(view, name) {
	api.confirm(_('Remove rule "%s"?').format(name), _('It goes away when you apply the changes.'),
		_('Remove'), function() {
			return api.run('router', 'remove', [ name ]).then(L.bind(view.refresh, view));
		});
}

function openEditor(view, s) {
	var isNew = !s;
	return Promise.all([ api.config('vpn'), api.config('proxy') ]).then(function(r) {
		var old = s || {};
		var name = api.input(old.name || '', 'youtube');
		var kind = api.radio('kind', devices(old).length ? 'devices' : 'sites', [
			[ 'sites', _('Destinations') ],
			[ 'devices', _('Clients'), _('All traffic of these devices.') ]
		]);
		var type = api.radio('type', old.type || 'overlay', [
			[ 'overlay', _('Tunnel') ],
			[ 'direct', _('Direct') ],
			[ 'block', _('Block') ]
		]);
		var what = api.textarea(sites(old).join('\n'), 5, 'youtube.com\n10.0.0.0/8');
		var who = api.textarea(devices(old).join('\n'), 5, 'aa:bb:cc:dd:ee:ff\n192.168.1.20');
		var listUrl = api.input(old.list_url, 'https://example.org/domains.txt');
		var listPath = api.input(old.list_path, '/etc/seedex/lists/custom.txt');
		var listRefresh = api.input(old.list_refresh, '12h');
		var dns = api.input(L.toArray(old.dns).join(', '), '10.0.0.53');

		var pins = [];
		[ r[0], r[1] ].forEach(function(values) {
			api.sections(values, 'config').forEach(function(c) {
				pins.push([ c.name, c.reserved == '1' ? _('%s (reserved)').format(c.name) : c.name ]);
			});
		});
		if (old.iface && !pins.some(function(p) { return p[0] === old.iface; }))
			pins.push([ old.iface, _('%s (missing)').format(old.iface) ]);
		var iface = api.select(old.iface || '', [ [ '', '' ] ].concat(pins));

		var whatField = E('div', {}, [
			api.field(_('Destinations'), what, _('Domains with their subdomains, IP addresses or ranges, one per line')),
			api.field(_('List URL'), listUrl, _('Downloaded when the router starts')),
			api.field(_('List path'), listPath, _('A local file on the router')),
			api.field(_('List refresh'), listRefresh, _('e.g. 12h or 1d'))
		]);
		var whoField = api.field(_('Clients'), who, _('MAC addresses, IP addresses or subnets, one per line'));
		var ifaceField = api.field(_('Tunnel'), iface, _('Empty: the tunnel the watchdog picks'));
		var dnsField = api.field(_('DNS'), dns, _('For the domains of this rule only. Queries take the path of the rule.'));

		// Shows the fields that mean something for what is chosen.
		var arrange = function() {
			var dev = api.value(kind) === 'devices';
			var block = type.querySelector('[value="block"]');
			if (dev && block.checked)
				type.querySelector('[value="overlay"]').checked = true;
			dom.parent(block, 'label').hidden = dev;
			dom.parent(block, 'label').style.display = dev ? 'none' : '';
			whoField.style.display = dev ? '' : 'none';
			whatField.style.display = dev ? 'none' : '';
			ifaceField.style.display = api.value(type) === 'overlay' ? '' : 'none';
			dnsField.style.display = (dev || api.value(type) === 'block') ? 'none' : '';
		};
		kind.addEventListener('change', arrange);
		type.addEventListener('change', arrange);
		arrange();

		api.modal(isNew ? _('Add rule') : old.name, [
			api.field(_('Name'), name),
			api.field(_('Target'), kind),
			whatField,
			whoField,
			api.field(_('Type'), type),
			ifaceField,
			dnsField
		], isNew ? _('Add') : _('Save'), function() {
			var dev = api.value(kind) === 'devices', to = api.value(type);
			var own = splitList(dev ? who.value : what.value);
			var form = {
				name: name.value.trim(),
				type: to,
				iface: to === 'overlay' ? iface.value : '',
				client_mac: dev ? own.filter(isMac) : [],
				client_ip: dev ? own.filter(function(v) { return !isMac(v); }) : [],
				domain: dev ? [] : own.filter(function(v) { return !isAddress(v); }),
				ip: dev ? [] : own.filter(isAddress),
				list_url: dev ? '' : listUrl.value.trim(),
				list_path: dev ? '' : listPath.value.trim(),
				list_refresh: dev ? '' : listRefresh.value.trim(),
				dns: (dev || to === 'block') ? '' : splitList(dns.value).filter(function(v) {
					return v !== 'default';
				}).join(',')
			};
			if (!form.name)
				throw new Error(_('Enter a name.'));
			if (!own.length && !form.list_url && !form.list_path)
				throw new Error(_('Enter at least one item to match.'));
			var args = ruleArgs(s, form);
			if (!isNew && args.length === 1)
				return;
			return api.run('router', isNew ? 'add' : 'update', args).then(L.bind(view.refresh, view));
		}, {
			extra: isNew ? '' : api.button(_('Remove rule'), 'cbi-button-negative', function() {
				removeRule(view, old.name);
			})
		});
	}, api.fail);
}

function openImport(view) {
	var file = E('input', { 'type': 'file', 'accept': '.json,application/json' });
	api.modal(_('Import rules'), [
		api.field(_('File'), file, _('A .json file of rules that "sdx router export" wrote'))
	], _('Import'), function() {
		var picked = file.files && file.files[0];
		if (!picked)
			throw new Error(_('Choose a file.'));
		return api.readFile(picked).then(function(content) {
			if (!/^﻿?\s*\[(?!Interface\])/i.test(content))
				throw new Error(_('This is not a file of rules.'));
			return api.importConfig(picked.name, content);
		}).then(function(out) {
			api.notify(out);
			return view.refresh();
		});
	});
}

return page.create({
	title: 'Seedex Router',
	svc: 'router',
	folded: _('Watchdog settings'),
	settings: SETTINGS,
	content: function() {
		var view = this;
		var rows = api.sections(this.values, 'rule').map(function(s) {
			var name = s.name || _('unnamed');
			return [
				api.toggle(s.enabled == '1', _('Enable %s').format(name), function(on) {
					return view.act('router', on ? 'enable' : 'disable', [ name ]);
				}),
				E('strong', {}, [ name ]),
				path(s),
				matches(s),
				api.rowActions(api.button(_('Edit'), 'cbi-button-edit', function() {
					return openEditor(view, s);
				}), api.removeButton(_('Remove rule "%s"').format(name), function() {
					removeRule(view, name);
				}))
			];
		});

		return E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, [ _('Rules') ]),
			api.table([ '', _('Name'), _('Route'), _('Targets'), { title: '', num: true } ],
				rows, _('No rules yet')),
			rows.length ? api.hint(_('Rules for devices win over rules for sites.')) : '',
			api.row([
				api.button(_('Add rule'), 'cbi-button-add', function() { return openEditor(view, null); }),
				api.button(_('Import rules'), 'cbi-button-neutral', function() { openImport(view); })
			])
		]);
	}
});
