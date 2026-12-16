'use strict';
'require seedex.page as page';

return page.create({
	title: 'Seedex DNS',
	svc: 'dns',
	settings: [
		{ key: 'upstream', label: _('Upstream'), def: 'encrypted', radio: [
			[ 'encrypted', _('Encrypted'), _('DNS-over-HTTPS, through the tunnel when one is up.') ],
			[ 'plain', _('Plain'), _('Ordinary DNS of the resolver below, by the same path.') ],
			[ 'provider', _('Provider'), _('The servers your provider gives, unchanged.') ]
		] },
		{ key: 'resolver', label: _('Resolver'), def: 'cloudflare', hint: _('Not used with Provider'),
		  select: [ [ 'cloudflare', 'Cloudflare' ], [ 'quad9', 'Quad9' ], [ 'google', 'Google' ] ] },
		{ key: 'intercept', label: _('Intercept'), def: '1', radio: [
			[ '1', _('Send their queries through the router'),
			  _('Rules by domain work for every device. DNS-over-TLS is refused.') ],
			[ '0', _('Leave them alone'), _('Such devices bypass rules by domain.') ]
		] },
		{ key: 'max_ttl', label: _('Max TTL'), def: '300',
		  hint: _('Seconds a device may keep an answer, so new rules reach it soon. 0 keeps the true TTL.') }
	]
});
