'use strict';
'require seedex.api as api';
'require seedex.page as page';

var SERVICES = [ 'router', 'vpn', 'proxy', 'dns' ];

var REASONS = {
	router_stopped: _('the router is stopped'),
	stale: _('the watchdog has not reported lately'),
	no_interfaces: _('no tunnel is up'),
	all_unreachable: _('no tunnel answers')
};

function renderUplink(status) {
	var u = status.uplink || {}, inet = u.internet || {}, ov = u.overlay || {};
	var rtt = function(v) { return v != null ? _('%d ms').format(v) : ''; };
	return E('div', { 'class': 'cbi-section' }, [
		E('h3', {}, [ _('Uplink') ]),
		api.table([ '', _('State'), _('Tunnel'), { title: _('RTT'), num: true } ], [
			[ _('Internet'), inet.up ? api.state(_('Reachable'), 'ok') : api.state(_('Unreachable'), 'bad'),
			  '', inet.up ? rtt(inet.rtt) : '' ],
			[ _('Overlay'), ov.up ? api.state(_('Up'), 'ok') : api.state(_('Down'), 'bad'),
			  ov.up ? ov.tunnel + (ov.via ? ' (' + ov.via + ')' : '') : (REASONS[ov.reason] || ov.reason || ''),
			  ov.up ? rtt(ov.rtt) : '' ]
		])
	]);
}

return page.create({
	title: 'Seedex',
	interval: 5,
	content: function() {
		var view = this, status = this.status;
		var control = function(svc, action, label, cls) {
			return api.button(label, cls || 'cbi-button-action', function() {
				return view.act(svc, action);
			});
		};
		var risky = function(svc, title, label, cls) {
			return api.button(label, cls || 'cbi-button-action', function() {
				api.confirm(title, _('Traffic leaves through the provider until you start it again.'), label, function() {
					return api.run(svc, 'stop').then(L.bind(view.refresh, view));
				});
			});
		};

		var rows = SERVICES.map(function(svc) {
			var running = api.running(status, svc);
			return [
				api.labels[svc],
				running ? api.state(_('Running'), 'ok') : api.state(_('Stopped'), 'bad'),
				[
					!running ? control(svc, 'start', _('Start'))
						: svc === 'router' ? risky(svc, _('Stop Router?'), _('Stop'))
						: control(svc, 'stop', _('Stop')),
					' ',
					running ? control(svc, 'restart', _('Restart')) : ''
				]
			];
		});

		return [
			renderUplink(status),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [ _('Services') ]),
				api.table([ _('Service'), _('State'), { title: '', num: true } ], rows),
				api.row([
					control('', 'start', _('Start all')),
					control('', 'restart', _('Restart all')),
					risky('', _('Stop every Seedex service?'), _('Stop all'), 'cbi-button-negative')
				])
			])
		];
	}
});
