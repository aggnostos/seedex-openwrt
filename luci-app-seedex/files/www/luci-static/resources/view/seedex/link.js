'use strict';
'require ui';
'require seedex.api as api';
'require seedex.page as page';

// A command of link, then the page as it left it; its errors reach the caller.
function run(view, args) {
	return api.run('', 'link', args).then(function(out) {
		api.notify(out);
		return view.refresh();
	}, function(err) {
		return view.refresh().then(function() { throw err; });
	});
}

function openAdd(view) {
	var name = api.input('', 'agent');
	var url = api.input('', 'https://203.0.113.5:8282');
	var token = api.input('');
	var fp = api.input('', 'sha256//...');

	api.modal(_('Add link'), [
		E('p', {}, [ _('Run "sdx link add <router>" on the server; it prints the values below.') ]),
		api.field(_('Name'), name),
		api.field(_('URL'), url),
		api.field(_('Token'), token),
		api.field(_('Fingerprint'), fp)
	], _('Add'), function() {
		var values = [ name, url, token, fp ].map(api.value);
		if (values.some(function(v) { return !v; }))
			throw new Error(_('Fill in every field.'));
		return run(view, [ 'add' ].concat(values)).then(function() {
			openConfigs(view, values[0]);
			return false;
		});
	});
}

function openConfigs(view, name) {
	var title = _('Configs from %s').format(name);
	ui.showModal([ title ], [ E('p', { 'class': 'spinning' }, [ _('Asking the server...') ]) ]);
	return api.linkConfigs(name).then(function(res) {
		var boxes = [];
		var all = api.checkbox(res.selected.indexOf('*') >= 0, _('Everything the server offers'));
		var allBox = all.querySelector('input');

		var group = function(svc, list) {
			return E('div', {}, [ E('h4', {}, [ api.labels[svc] ]) ].concat(list.length ? list.map(function(c) {
				var node = api.checkbox(allBox.checked || res.selected.indexOf(c.name) >= 0, c.name,
					c.imported ? '' : _('not imported'));
				var box = node.querySelector('input');
				box.value = c.name;
				boxes.push(box);
				return node;
			}) : [ api.hint(_('None')) ]));
		};
		var lists = [ group('vpn', res.vpn), group('proxy', res.proxy) ];
		var lock = function() {
			boxes.forEach(function(b) { b.disabled = allBox.checked; });
		};
		allBox.addEventListener('change', lock);
		lock();

		api.modal(title, [ all ].concat(lists), _('Save'), function() {
			var picked = boxes.filter(function(b) { return b.checked; }).map(function(b) { return b.value; });
			return run(view, [ 'select', name ].concat(
				allBox.checked ? [ '--all' ] : picked.length ? picked : [ '--none' ]));
		});
	}, function(err) {
		ui.hideModal();
		api.fail(err);
	});
}

function toggle(view, link, on) {
	if (on)
		return run(view, [ 'enable', link.name ]).catch(api.fail);
	api.confirm(_('Pause "%s"?').format(link.name),
		_('Its configs leave this router until you resume the sync. The pairing stays.'), _('Pause'), function() {
			return run(view, [ 'disable', link.name ]);
		});
	// The switch moves once the link is paused.
	view.draw(true);
}

function stateOf(link) {
	if (link.disabled)
		return api.state(_('Paused'), 'off');
	if (link.ok)
		return api.state(link.when, 'ok');
	return link.when === 'never synced' ? api.state(_('Never synced'), 'off')
	     : api.state(link.when, / selected missing$/.test(link.when) ? 'mid' : 'bad');
}

return page.create({
	title: 'Seedex Link',
	extra: function() { return api.links(); },
	content: function() {
		var view = this;
		var rows = this.extra.map(function(l) {
			var selection = l.selected.indexOf('*') >= 0 ? _('everything')
			              : l.selected.length ? l.selected.join(', ') : _('nothing');
			return [
				api.toggle(!l.disabled, _('Sync %s').format(l.name), function(on) {
					return toggle(view, l, on);
				}),
				E('strong', {}, [ l.name ]),
				l.url,
				selection,
				l.disabled ? '—' : _('%d VPN, %d proxy').format(l.vpn, l.proxy),
				stateOf(l),
				api.rowActions(
					l.disabled ? null : api.button(_('Select'), 'cbi-button-edit', function() {
						return openConfigs(view, l.name);
					}),
					l.disabled ? null : api.button(_('Sync'), 'cbi-button-neutral', function() {
						return run(view, [ 'sync', l.name ]).catch(api.fail);
					}),
					api.removeButton(_('Remove link "%s"').format(l.name), function() {
						api.confirm(_('Remove link "%s"?').format(l.name),
							_('This unpairs the server and removes the configs it delivered.'), _('Remove'), function() {
								return run(view, [ 'remove', l.name ]);
							});
					})
				)
			];
		});

		return E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, [ _('Servers') ]),
			api.table([ _('Sync'), _('Name'), _('URL'), _('Selected'), _('Imported'), _('Last sync'),
				{ title: '', num: true } ], rows, _('No links yet')),
			api.row([ api.button(_('Add link'), 'cbi-button-add', function() { openAdd(view); }) ])
		]);
	}
});
