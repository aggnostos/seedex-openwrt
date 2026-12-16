'use strict';
'require baseclass';
'require seedex.api as api';
'require seedex.page as page';

return baseclass.extend({
	// The page of a service that runs tunnels from configs.
	//   svc          vpn or proxy
	//   accept       the files the add dialog offers
	//   fileHint     what they are
	//   placeholder  a config to paste
	//   source       turns a name and the contents into what to import: a
	//                file name with its contents, or an error
	//   settings     the fields of the settings block
	create: function(opts) {
		var svc = opts.svc;

		var stateOf = function(view, s) {
			var t = ((view.status.tunnels || {})[svc] || {})[s.name] || {};
			var waits = ((view.status.pending || {})[svc] || []).length || (view.status.stale || {})[svc];
			if (s.enabled != '1')
				return [ _('Disabled'), 'off' ];
			if (!api.running(view.status, svc))
				return [ _('Stopped'), 'off' ];
			if (t.state === 'unreachable')
				return [ _('Unreachable'), 'bad' ];
			if (t.state !== 'up')
				return waits ? [ _('Not applied'), 'mid' ] : [ _('Down'), 'bad' ];
			if (t.active)
				return [ _('Active'), 'ok' ];
			return s.reserved == '1' ? [ _('Reserved'), 'mid' ] : [ _('Ready'), 'ready' ];
		};

		var openCreator = function(view) {
			var file = E('input', { 'type': 'file', 'accept': opts.accept });
			var content = api.textarea('', 8, opts.placeholder);
			var name = api.input('', 'my-server');

			api.modal(_('Add %s config').format(api.labels[svc]), [
				api.field(_('File'), file, opts.fileHint),
				api.field(_('Or paste'), content),
				api.field(_('Name'), name, opts.nameHint)
			], _('Add'), function() {
				var picked = file.files && file.files[0];
				return Promise.resolve(content.value.trim() ? content.value : picked ? api.readFile(picked) : '')
					.then(function(text) {
						var n = name.value.trim();
						if (!text.trim())
							throw new Error(_('Choose a file or paste a config.'));
						if (!n && picked && !content.value.trim())
							n = picked.name;
						var src = opts.source(n, text.replace(/^﻿/, ''));
						return api.importConfig(src.name, src.content).then(function(out) {
							api.notify(out);
							return view.refresh();
						}, function(err) {
							// Some of the links may have got in.
							return view.refresh().then(function() { throw err; });
						});
					});
			});
		};

		var remove = function(view, name) {
			return api.config('router').then(function(values) {
				var rules = api.sections(values, 'rule').filter(function(r) { return r.iface === name; })
					.map(function(r) { return r.name; });
				api.confirm(_('Remove config "%s"?').format(name),
					rules.length ? _('These rules are pinned to it: %s.').format(rules.join(', '))
					             : _('It goes away when you apply the changes.'),
					_('Remove'), function() {
						return api.run(svc, 'remove', [ name ]).then(L.bind(view.refresh, view));
					});
			}).catch(api.fail);
		};

		var openEditor = function(view, s) {
			var name = s.name;
			var isNew = ((view.status.pending || {})[svc] || []).some(function(line) {
				return line.indexOf("added config '" + name + "'") === 0;
			});
			// A replaced file waits for apply beside the config.
			return api.file(svc, s.staged || s.config || '').then(function(file) {
				var content = api.textarea(file.content, 14);
				var priority = api.input(s.priority || '0', '0');
				var reserve = api.checkbox(s.reserved == '1', _('Only for rules pinned to this config'));
				var notes = [];

				content.readOnly = !!s.link;
				if (isNew) {
					priority.disabled = true;
					reserve.querySelector('input').disabled = true;
					notes.push(api.hint(_('Priority and reserve become available once the config is applied.')));
				}
				else
					notes.push(api.hint(_('Priority and reserve take effect at once.')));
				if (s.link)
					notes.push(api.hint(_('The file comes from link "%s": change it on the server.').format(s.link)));
				if (file.missing)
					notes.push(E('p', { 'class': 'sx-error' }, [ _('Config file is missing') ]));

				api.modal(name, [
					api.field(_('Priority'), priority,
						_('The higher, the more preferred. For the priority and failover modes of the watchdog.')),
					api.field(_('Reserve'), reserve)
				].concat(notes, [ api.growFold(_('Config file'), content, file.missing) ]), _('Save'), function() {
					var number = priority.value.trim() || '0';
					var reserved = api.value(reserve);
					var task = Promise.resolve();
					if (!/^-?[0-9]+$/.test(number))
						throw new Error(_('Priority must be a whole number.'));
					if (number !== (s.priority || '0'))
						task = task.then(function() {
							return api.run('', 'priority', [ name, number ]);
						});
					if (reserved !== (s.reserved == '1'))
						task = task.then(function() {
							return api.run('', reserved ? 'reserve' : 'unreserve', [ name ]);
						});
					// A replacing import keeps the entry with its settings and
					// stages the file until apply.
					if (!s.link && content.value !== file.content)
						task = task.then(function() {
							return api.importConfig((s.config || '').split('/').pop(), content.value, true);
						});
					return task.then(function() {
						return view.refresh();
					}, function(err) {
						return view.refresh().then(function() { throw err; });
					});
				}, {
					extra: api.button(_('Remove config'), 'cbi-button-negative', function() {
						return remove(view, name);
					})
				});
			}, api.fail);
		};

		var content = function() {
			var view = this;
			var rows = api.sections(view.values, 'config').map(function(s) {
				var name = s.name || _('unnamed');
				var enabled = s.enabled == '1';
				var t = ((view.status.tunnels || {})[svc] || {})[name] || {};
				var state = stateOf(view, s);
				return [
					api.toggle(enabled, _('Enable %s').format(name), function(on) {
						return view.act(svc, on ? 'enable' : 'disable', [ name ]);
					}),
					[ E('strong', {}, [ name ]), t.via ? ' (' + t.via + ')' : '' ],
					api.state(state[0], state[1]),
					(enabled && t.state === 'up' && t.rtt != null) ? _('%d ms').format(t.rtt) : '—',
					s.priority || '0',
					s.link ? _('Link: %s').format(s.link) : _('Added by hand'),
					api.rowActions(api.button(_('Edit'), 'cbi-button-edit', function() {
						return openEditor(view, s);
					}), api.removeButton(_('Remove config "%s"').format(name), function() {
						return remove(view, name);
					}))
				];
			});

			return E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [ _('Configs') ]),
				api.table([ '', _('Name'), _('State'), { title: _('RTT'), num: true },
					{ title: _('Priority'), num: true }, _('Source'), { title: '', num: true } ], rows, _('No configs yet')),
				api.row([
					api.button(_('Add config'), 'cbi-button-add', function() { openCreator(view); })
				])
			]);
		};

		return page.create({
			title: 'Seedex ' + api.labels[svc],
			svc: svc,
			content: content,
			settings: opts.settings
		});
	}
});
