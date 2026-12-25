'use strict';
'require view';
'require fs';

function cupsUrl(path) {
	var proto = (window.location.protocol === 'https:') ? 'http:' : window.location.protocol;
	var host = window.location.hostname;

	if (host.indexOf(':') >= 0 && host.charAt(0) !== '[')
		host = '[' + host + ']';

	return proto + '//' + host + ':631' + path;
}

return view.extend({
	load: function() {
		return fs.exec('/etc/init.d/cupsd', [ 'running' ]).then(function(res) {
			return !!(res && res.code === 0);
		}).catch(function() {
			return false;
		});
	},

	render: function(running) {
		var status = running
			? E('span', { 'style': 'color:#2e7d32;font-weight:bold' }, _('Running'))
			: E('span', { 'style': 'color:#c62828;font-weight:bold' }, _('Stopped'));

		function link(path, label) {
			return E('a', {
				'href': cupsUrl(path),
				'target': '_blank',
				'rel': 'noopener',
				'class': 'cbi-button cbi-button-action',
				'style': 'margin-right:8px;margin-bottom:8px'
			}, label);
		}

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('Printing')),
			E('div', { 'class': 'cbi-map-descr' },
				_('CUPS print server on this router. Use the CUPS interface to manage printers, jobs and queue policies.')),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('CUPS service')),
				E('div', { 'class': 'cbi-value' }, [
					E('div', { 'class': 'cbi-value-title' }, _('Status')),
					E('div', { 'class': 'cbi-value-field' }, status)
				]),
				E('div', { 'class': 'cbi-value' }, [
					E('div', { 'class': 'cbi-value-title' }, _('Web interface')),
					E('div', { 'class': 'cbi-value-field' }, E('code', {}, cupsUrl('/printers/')))
				])
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Open CUPS')),
				E('p', {}, [
					link('/printers/', _('Printers')),
					link('/jobs/', _('Jobs')),
					link('/admin/', _('Administration'))
				]),
				E('p', { 'class': 'cbi-value-description' },
					_('Administration and printer changes ask for the router root password.')),
				E('p', { 'class': 'cbi-value-description' },
					_('To choose what happens when the printer is offline: open the printer, then Administration - Set Default Options - Policies - Error Policy. "Queued - retry later" retries every 30 seconds for up to 20 attempts.'))
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
