'use strict';
'require seedex.configs as configs';

return configs.create({
	svc: 'vpn',
	accept: '.conf,text/plain',
	fileHint: _('A WireGuard or AmneziaWG .conf file'),
	placeholder: '[Interface]\nPrivateKey = ...\nAddress = 10.66.67.2/32\n\n[Peer]\nPublicKey = ...\nEndpoint = host:51821',
	nameHint: _('A config from a file takes the name of the file'),
	source: function(name, content) {
		if (!/^\s*\[Interface\]/im.test(content))
			throw new Error(_('This is not a VPN config.'));
		if (!name)
			throw new Error(_('Enter a name.'));
		return { name: /\.conf$/.test(name) ? name : name + '.conf', content: content };
	},
	settings: [
		{ key: 'mtu', label: _('MTU'), def: 'auto',
		  hint: _('auto: the uplink MTU toward the server less the tunnel overhead') }
	]
});
