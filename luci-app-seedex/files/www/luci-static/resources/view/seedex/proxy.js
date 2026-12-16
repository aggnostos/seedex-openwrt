'use strict';
'require seedex.configs as configs';

return configs.create({
	svc: 'proxy',
	accept: '.json,.txt,text/plain,application/json',
	fileHint: _('A sing-box .json file or a text file of proxy links'),
	placeholder: 'vless://...   or   {\n  "outbounds": [\n    { "type": "vless", "tag": "...", "server": "...", "server_port": 443 }\n  ]\n}',
	nameHint: _('A config from a file takes the name of the file, a link brings its own'),
	source: function(name, content) {
		// A VPN config or router rules would land on another page.
		if (/^\s*\[/m.test(content) && !/^\s*\{/.test(content))
			throw new Error(_('This is not a proxy config.'));
		if (!/^\s*\{/.test(content))
			return { name: 'links.txt', content: content };
		if (!name)
			throw new Error(_('Enter a name.'));
		return { name: /\.json$/.test(name) ? name : name + '.json', content: content };
	},
	settings: [
		{ key: 'log_level', label: _('Log level'), def: 'warn',
		  select: [ [ 'error' ], [ 'warn' ], [ 'info' ], [ 'debug' ], [ 'trace' ] ] },
		{ key: 'urltest_interval', label: _('URL test interval'), def: '1m',
		  hint: _('How often a config with several protocols looks for the fastest one') }
	]
});
