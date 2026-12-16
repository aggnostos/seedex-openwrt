'use strict';
'require baseclass';
'require rpc';
'require ui';

var callStatus = rpc.declare({
	object: 'luci.seedex',
	method: 'status',
	reject: true
});

var callRun = rpc.declare({
	object: 'luci.seedex',
	method: 'run',
	params: [ 'svc', 'action', 'args', 'stdin' ],
	reject: true
});

var callImport = rpc.declare({
	object: 'luci.seedex',
	method: 'import',
	params: [ 'name', 'content', 'force' ],
	reject: true
});

var callConfig = rpc.declare({
	object: 'luci.seedex',
	method: 'config',
	params: [ 'svc' ],
	reject: true
});

var callFile = rpc.declare({
	object: 'luci.seedex',
	method: 'file',
	params: [ 'svc', 'path' ],
	reject: true
});

var callLogs = rpc.declare({
	object: 'luci.seedex',
	method: 'logs',
	params: [ 'svc' ],
	reject: true
});

var callLink = rpc.declare({
	object: 'luci.seedex',
	method: 'link',
	reject: true
});

var callLinkConfigs = rpc.declare({
	object: 'luci.seedex',
	method: 'link_configs',
	params: [ 'name' ],
	reject: true
});

function unwrap(res) {
	if (!res || res.code !== 0)
		throw new Error((res && (res.error || res.output)) || _('Command failed'));
	return res.output;
}

return baseclass.extend({
	labels: { vpn: 'VPN', proxy: 'Proxy', router: 'Router', dns: 'DNS', link: 'Link' },

	status: callStatus,

	file: callFile,

	links: function() {
		return callLink().then(function(res) {
			return (res && res.links) || [];
		});
	},

	linkConfigs: function(name) {
		return callLinkConfigs(name).then(function(res) {
			if (res && res.error)
				throw new Error(res.error);
			return res;
		});
	},

	logs: function(svc) {
		return callLogs(svc || '').then(unwrap);
	},

	run: function(svc, action, args, stdin) {
		return callRun(svc || '', action, args || [], stdin || '').then(unwrap);
	},

	importConfig: function(name, content, force) {
		return callImport(name, content, !!force).then(unwrap);
	},

	config: function(svc) {
		return callConfig(svc).then(function(res) {
			return (res && res.values) || {};
		});
	},

	sections: function(values, type) {
		return Object.keys(values).map(function(sid) {
			return values[sid];
		}).filter(function(s) {
			return s['.type'] == type;
		}).sort(function(a, b) {
			return (a['.index'] || 0) - (b['.index'] || 0);
		});
	},

	// A string on its own becomes HTML in E(), one in a list becomes text.
	notify: function(msg, kind) {
		if (msg)
			ui.addNotification(null, E('p', { 'style': 'white-space:pre-wrap' }, [ msg ]), kind || 'info');
	},

	message: function(err) {
		return String((err && err.message) || err);
	},

	fail: function(err) {
		ui.addNotification(null, E('pre', {}, [ String((err && err.message) || err) ]), 'error');
	},

	running: function(status, svc) {
		return !!(status.running && status.running[svc]);
	},

	readFile: function(file) {
		return new Promise(function(resolve, reject) {
			var reader = new FileReader();
			reader.onload = function() { resolve(reader.result); };
			reader.onerror = function() { reject(new Error(_('Cannot read %s').format(file.name))); };
			reader.readAsText(file);
		});
	},

	button: function(label, cls, fn) {
		return E('button', {
			'class': 'btn cbi-button ' + (cls || ''),
			'click': ui.createHandlerFn(this, fn)
		}, [ label ]);
	},

	// The red Remove button at the end of a table row.
	removeButton: function(title, fn) {
		var btn = this.button(_('Remove'), 'cbi-button-negative', fn);
		btn.setAttribute('title', title);
		return btn;
	},

	// The buttons of the last cell, side by side. The gap is set here as
	// well, so that a stylesheet the browser keeps from an older version
	// does not glue them together.
	rowActions: function() {
		return E('span', {
			'class': 'sx-actions',
			'style': 'display:inline-flex; align-items:stretch; gap:8px; white-space:nowrap'
		}, Array.prototype.filter.call(arguments, function(b) { return b; }));
	},

	row: function(children, cls) {
		return E('div', { 'class': 'sx-row ' + (cls || '') }, children);
	},

	// kind: ok, mid, bad or off.
	state: function(label, kind) {
		return E('span', { 'class': 'sx-state sx-' + kind }, [ label ]);
	},

	hint: function(text) {
		return E('div', { 'class': 'sx-hint' }, [ text ]);
	},

	fold: function(label, children, open) {
		return E('details', open ? { 'open': '' } : {}, [ E('summary', {}, [ label ]) ].concat(children));
	},

	// A fold with a text area that, once open, grows the dialog to the
	// height of the window, less a margin above and below.
	growFold: function(label, area, open) {
		var details = this.fold(label, [ area ], open);
		var grow = function() {
			var modal = area.closest('.modal');
			area.style.height = '';
			if (!details.open || !modal)
				return;
			var room = window.innerHeight - 2 * 32 - modal.offsetHeight;
			if (room > 0)
				area.style.height = (area.offsetHeight + room) + 'px';
		};
		details.addEventListener('toggle', grow);
		window.addEventListener('resize', function() {
			if (document.contains(details))
				grow();
		});
		if (open)
			window.requestAnimationFrame(grow);
		return details;
	},

	field: function(label, widget, hint) {
		return E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, [ label ]),
			E('div', { 'class': 'cbi-value-field' }, [ widget, hint ? this.hint(hint) : '' ])
		]);
	},

	input: function(value, placeholder) {
		return E('input', {
			'type': 'text',
			'class': 'cbi-input-text',
			'value': value == null ? '' : value,
			'placeholder': placeholder || ''
		});
	},

	select: function(value, options) {
		var sel = E('select', { 'class': 'cbi-input-select' }, options.map(function(o) {
			return E('option', { 'value': o[0] }, [ o[1] || o[0] ]);
		}));
		sel.value = value;
		return sel;
	},

	// options: [ value, label, hint ].
	radio: function(name, value, options) {
		return E('div', { 'role': 'radiogroup' }, options.map(function(o) {
			var box = E('input', { 'type': 'radio', 'name': 'sx-' + name, 'value': o[0] });
			box.checked = o[0] === value;
			return E('label', { 'class': 'sx-option' }, [
				box, E('span', {}, [ o[1], o[2] ? E('span', { 'class': 'sx-hint' }, [ o[2] ]) : '' ])
			]);
		}));
	},

	checkbox: function(value, label, hint) {
		var box = E('input', { 'type': 'checkbox' });
		box.checked = !!value;
		return E('label', { 'class': 'sx-option' }, [
			box, E('span', {}, [ label, hint ? E('span', { 'class': 'sx-hint' }, [ hint ]) : '' ])
		]);
	},

	// The value of a widget above.
	value: function(node) {
		if (node.tagName === 'INPUT' || node.tagName === 'SELECT' || node.tagName === 'TEXTAREA')
			return node.value.trim();
		var box = node.querySelector('input');
		if (box && box.type === 'checkbox')
			return box.checked;
		box = node.querySelector('input:checked');
		return box ? box.value : '';
	},

	textarea: function(value, rows, placeholder) {
		return E('textarea', {
			'class': 'cbi-input-textarea',
			'style': 'width:100%; font-family:monospace',
			'rows': rows || 12,
			'placeholder': placeholder || ''
		}, [ value || '' ]);
	},

	// A switch in a table row. fn gets the new state and returns a promise.
	toggle: function(on, label, fn) {
		var box = E('input', { 'type': 'checkbox', 'class': 'sx-toggle', 'aria-label': label, 'title': label });
		box.checked = !!on;
		box.addEventListener('change', function() {
			box.disabled = true;
			fn(box.checked);
		});
		return box;
	},

	// titles: a string, or { title, num } for a column of numbers.
	table: function(titles, rows, empty) {
		if (!rows.length)
			return E('p', { 'class': 'sx-hint' }, [ empty || _('None') ]);
		var cols = titles.map(function(t) {
			return (typeof t === 'string') ? { title: t } : t;
		});
		return E('table', { 'class': 'table' }, [
			E('tr', { 'class': 'tr table-titles' }, cols.map(function(c) {
				return E('th', { 'class': 'th' + (c.num ? ' sx-num' : '') }, [ c.title ]);
			}))
		].concat(rows.map(function(cells) {
			return E('tr', { 'class': 'tr' }, cells.map(function(cell, i) {
				return E('td', { 'class': 'td' + (cols[i].num ? ' sx-num' : ''), 'data-title': cols[i].title },
					Array.isArray(cell) ? cell : [ cell ]);
			}));
		})));
	},

	// A dialog. fn does the work: an error keeps the dialog open and shows
	// there, and false keeps it open too, for another dialog in its place.
	modal: function(title, body, label, fn, opts) {
		var self = this;
		var err = E('p', { 'class': 'sx-error', 'role': 'alert' }, []);
		opts = opts || {};
		ui.showModal([ title ], [
			E('div', { 'class': 'sx-page sx-modal' }, body),
			err,
			this.row([
				opts.extra || '',
				E('span', { 'class': 'sx-space' }, []),
				E('button', { 'class': 'btn', 'click': function() { ui.hideModal(); } }, [ _('Cancel') ]),
				E('button', {
					'class': 'btn cbi-button important ' + (opts.danger ? 'cbi-button-negative' : 'cbi-button-positive'),
					'click': ui.createHandlerFn(this, function() {
						err.textContent = '';
						return Promise.resolve().then(fn).then(function(res) {
							if (res !== false)
								ui.hideModal();
						}, function(e) {
							err.textContent = self.message(e);
						});
					})
				}, [ label ])
			])
		]);
	},

	confirm: function(title, text, label, fn) {
		this.modal(title, E('p', {}, [ text ]), label, fn, { danger: true });
	},

	mark: function(on) {
		return on ? '[*]' : '[ ]';
	},

	modalActions: function(saveLabel, fn, ctx) {
		return E('div', { 'class': 'right' }, [
			E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')),
			' ',
			E('button', {
				'class': 'btn cbi-button cbi-button-positive important',
				'click': ui.createHandlerFn(ctx || this, fn)
			}, saveLabel)
		]);
	},

	serviceHeader: function(svc, status, refresh, ctx) {
		var self = this;
		var running = this.running(status, svc);
		var act = function(action) {
			return function() {
				return self.run(svc, action).catch(self.fail).then(refresh);
			};
		};
		return E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, self.mark(running) + ' ' + self.labels[svc] + ': ' +
				(running ? _('running') : _('stopped'))),
			E('div', {}, [
				self.button(running ? _('Stop') : _('Start'), 'cbi-button-action',
					act(running ? 'stop' : 'start'), ctx),
				' ',
				self.button(_('Restart'), 'cbi-button-action', act('restart'), ctx)
			])
		]);
	},

	pendingBanner: function(svc, status, refresh, ctx) {
		var self = this;
		var lines = (status.pending || {})[svc] || [];
		var stale = !!(status.stale && status.stale[svc]);
		if (!lines.length && !stale)
			return '';
		var act = function(action) {
			return function() {
				return self.run(svc, action).catch(self.fail).then(refresh);
			};
		};
		var parts = [];
		if (lines.length)
			parts.push(E('h4', {}, _('Unsaved changes')), E('pre', {}, lines.join('\n')),
				E('p', {}, _('Apply saves them and restarts the service; revert drops them.')),
				self.button(_('Apply'), 'cbi-button-positive', act('apply'), ctx), ' ',
				self.button(_('Revert'), 'cbi-button-negative', act('revert'), ctx));
		else
			parts.push(E('h4', {}, _('Changes not applied yet')),
				E('p', {}, _('The service runs with its previous settings; a restart applies the new ones.')),
				self.button(_('Apply'), 'cbi-button-action', act('apply'), ctx));
		return E('div', { 'class': 'alert-message warning', 'style': 'margin-top:1em' }, parts);
	},

	settingsCard: function(svc, keys, values, refresh, ctx) {
		var self = this;
		var main = values.main || {};
		var inputs = {};

		var rows = keys.map(function(k) {
			var current = main[k.key];
			inputs[k.key] = k.options ? self.select(current || '', k.options)
			                          : self.input(current, k.placeholder);
			inputs[k.key].setAttribute('data-current', current || '');
			return self.field(k.label || k.key, inputs[k.key], k.hint);
		});

		var save = function() {
			var args = [ 'set' ];
			keys.forEach(function(k) {
				var el = inputs[k.key], v = el.value.trim();
				if (v !== '' && v !== el.getAttribute('data-current'))
					args.push(k.key + '=' + v);
			});
			if (args.length < 2)
				return Promise.resolve();
			return self.run(svc, 'config', args).catch(self.fail).then(refresh);
		};

		return E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('%s settings').format(self.labels[svc])),
			E('div', {}, rows),
			E('div', { 'class': 'cbi-page-actions' }, [
				self.button(_('Save'), 'cbi-button-save', save, ctx)
			])
		]);
	}
});
