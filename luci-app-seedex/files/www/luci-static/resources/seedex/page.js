'use strict';
'require baseclass';
'require view';
'require poll';
'require dom';
'require seedex.api as api';

// The tunnels come up before the router that steers into them.
var APPLY_ORDER = [ 'dns', 'vpn', 'proxy', 'router' ];

function unapplied(status) {
	return APPLY_ORDER.filter(function(svc) {
		return ((status.pending || {})[svc] || []).length || (status.stale || {})[svc];
	});
}

return baseclass.extend({
	// The frame that every Seedex page shares: the bar of unapplied changes,
	// the content that follows the router, and the settings, which keep what
	// the user types into them.
	//   title     the heading
	//   svc       the service whose config and settings the page shows
	//   extra     what else to load, a function that returns a promise
	//   content   the nodes that show the loaded data; this is the view
	//   settings  the fields of the settings block
	//   folded    the title of the fields marked fold
	//   footer    the nodes drawn once
	//   interval  seconds between updates, 10 by default
	create: function(opts) {
		return view.extend({
			handleSave: null,
			handleSaveApply: null,
			handleReset: null,

			load: function() {
				return Promise.all([
					api.status(),
					opts.svc ? api.config(opts.svc) : {},
					opts.extra ? opts.extra() : null
				]);
			},

			render: function(data) {
				var self = this;
				this.asked = this.shown = 0;
				this.drawn = {};
				this.bar = E('div');
				this.content = E('div');
				this.settings = E('div');
				this.settings.addEventListener('input', function() { self.dirty = true; });
				this.take(data);
				this.draw();
				poll.add(function() {
					return self.update().then(function() {
						self.failing = false;
					}, function(err) {
						if (!self.failing)
							api.fail(err);
						self.failing = true;
					});
				}, opts.interval || 10);
				return E('div', { 'class': 'sx-page' }, [
					E('link', { 'rel': 'stylesheet', 'href': L.resource('seedex/seedex.css') }),
					E('h2', {}, [ opts.title ]),
					this.bar,
					this.content,
					this.settings
				].concat(opts.footer ? opts.footer.call(this) : []));
			},

			take: function(data) {
				this.status = data[0];
				this.values = data[1];
				this.extra = data[2];
			},

			update: function(redraw) {
				var self = this, asked = ++this.asked;
				return this.load().then(function(data) {
					// A slow answer must not cover a newer one.
					if (asked < self.shown)
						return;
					self.shown = asked;
					self.take(data);
					self.draw(redraw);
				});
			},

			// After an action: shows what it changed.
			refresh: function() {
				return this.update(true).catch(api.fail);
			},

			// Runs an action and shows what came of it, its errors included.
			act: function(svc, action, args) {
				var self = this;
				return api.run(svc, action, args).catch(api.fail).then(function() {
					return self.refresh();
				});
			},

			// Redraws the parts whose data changed, so that an update leaves
			// the focus and the fields in the others alone.
			part: function(name, node, data, redraw, fn) {
				var key = JSON.stringify(data);
				if (!redraw && this.drawn[name] === key)
					return;
				this.drawn[name] = key;
				dom.content(node, fn.call(this));
			},

			draw: function(redraw) {
				var main = this.values.main || {};
				this.part('bar', this.bar, [ this.status.pending, this.status.stale ], redraw, this.renderBar);
				if (opts.content)
					this.part('content', this.content, [ this.status, this.values, this.extra ], redraw, opts.content);
				if (opts.settings && !(this.dirty && this.drawn.settings && !redraw))
					this.part('settings', this.settings, main, false, this.renderSettings);
			},

			renderBar: function() {
				var self = this, status = this.status;
				var waiting = unapplied(status);
				var lines = [], stale = [];
				waiting.forEach(function(svc) {
					var own = (status.pending || {})[svc] || [];
					own.forEach(function(line) {
						lines.push(api.labels[svc] + ': ' + line);
					});
					if (!own.length)
						stale.push(_('%s: restart needed').format(api.labels[svc]));
				});
				if (!waiting.length)
					return [];

				var title = !lines.length ? _('Saved changes are not applied yet')
				          : lines.length === 1 ? _('1 change is not applied')
				          : _('%d changes are not applied').format(lines.length);
				var details = api.fold(_('Show changes'), [
					E('ul', {}, lines.concat(stale).map(function(line) { return E('li', {}, [ line ]); }))
				], this.barOpen);
				details.addEventListener('toggle', function() { self.barOpen = details.open; });

				return E('div', { 'class': 'alert-message warning sx-bar' }, [
					api.row([
						E('strong', {}, [ title ]),
						E('span', { 'class': 'sx-space' }, []),
						api.button(_('Apply'), 'cbi-button-positive important', function() {
							return self.apply(waiting);
						}),
						lines.length ? api.button(_('Revert'), 'cbi-button-neutral', function() {
							self.dirty = false;
							return self.act('', 'revert');
						}) : ''
					]),
					details
				]);
			},

			// Service by service: all at once can outlast the request.
			apply: function(services) {
				return services.reduce(function(task, svc) {
					return task.then(function() {
						return api.run(svc, 'apply').catch(api.fail);
					});
				}, Promise.resolve()).then(L.bind(this.refresh, this));
			},

			renderSettings: function() {
				var self = this;
				var main = this.values.main || {};
				var items = opts.settings.map(function(f) {
					var value = main[f.key], known = value != null && value !== '', widget;
					if (f.radio)
						widget = api.radio(f.key, known ? value : f.def, f.radio);
					else if (f.select)
						widget = api.select(known ? value : f.def, f.select);
					else
						widget = api.input(value, f.def);
					return { key: f.key, fold: f.fold, widget: widget, initial: api.value(widget),
						node: api.field(f.label, widget, f.hint) };
				});
				var nodes = function(fold) {
					return items.filter(function(i) { return !!i.fold === fold; }).map(function(i) { return i.node; });
				};
				var folded = nodes(true);
				self.dirty = false;

				var save = function() {
					var changed = items.filter(function(i) { return api.value(i.widget) !== i.initial; });
					if (!changed.length)
						return Promise.resolve();
					return api.run(opts.svc, 'config', [ 'set' ].concat(changed.map(function(i) {
						return i.key + '=' + api.value(i.widget);
					}))).then(function() {
						self.dirty = false;
						return self.refresh();
					}, api.fail);
				};

				return E('div', { 'class': 'cbi-section' }, [
					E('h3', {}, [ _('%s settings').format(api.labels[opts.svc]) ])
				].concat(nodes(false), [
					folded.length ? api.fold(opts.folded, folded) : '',
					api.row([ api.button(_('Save'), 'cbi-button-save important', save) ], 'sx-end')
				]));
			}
		});
	}
});
