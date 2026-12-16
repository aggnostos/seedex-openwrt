'use strict';
'require seedex.api as api';
'require seedex.page as page';

var LOG_SCOPES = [ [ '', _('All') ], [ 'router', 'Router' ], [ 'vpn', 'VPN' ], [ 'proxy', 'Proxy' ],
	[ 'dns', 'DNS' ], [ 'link', 'Link' ] ];
var RESET_SCOPES = [ [ '', _('All') ], [ 'vpn', _('VPN configs') ], [ 'proxy', _('Proxy configs') ], [ 'router', _('Router rules') ] ];

function renderLogs() {
	var scope = api.select('', LOG_SCOPES);
	var out = E('pre', { 'class': 'sx-log' }, []);
	var load = function() {
		return api.logs(scope.value).then(function(text) {
			out.textContent = text || _('(empty)');
			out.scrollTop = out.scrollHeight;
		}, api.fail);
	};
	scope.addEventListener('change', load);
	load();

	return E('div', { 'class': 'cbi-section' }, [
		E('h3', {}, [ _('Logs') ]),
		api.row([ scope, api.button(_('Refresh'), 'cbi-button-action', load) ]),
		out
	]);
}

function renderReset(view) {
	var scope = api.select('', RESET_SCOPES);
	return E('div', { 'class': 'cbi-section' }, [
		E('h3', {}, [ _('Reset') ]),
		E('p', {}, [ _('Stops the service, then deletes its entries and stored files. This cannot be undone.') ]),
		api.row([ scope, api.button(_('Reset'), 'cbi-button-negative', function() {
			var svc = scope.value, label = scope.options[scope.selectedIndex].text;
			// Rules go first: they may point at the configs.
			var all = [ 'router', 'proxy', 'vpn' ];
			var title = svc ? _('Reset %s?').format(api.labels[svc]) : _('Reset everything?');
			var text = svc ? _('This stops %s and deletes for good: %s.').format(api.labels[svc], label)
				: _('This stops Router, Proxy and VPN, then deletes for good every rule and config.');
			api.confirm(title, text, _('Reset'), function() {
				var done = [];
				return (svc ? [ svc ] : all).reduce(function(p, s) {
					return p.then(function() {
						return api.run(s, 'reset', [ '--yes' ]).then(function(out) { done.push(out); });
					});
				}, Promise.resolve()).finally(function() {
					api.notify(done.join('\n'));
					return view.refresh();
				});
			});
		}) ])
	]);
}

return page.create({
	title: 'Seedex ' + _('Maintenance'),
	footer: function() {
		return [ renderLogs(), renderReset(this) ];
	}
});
