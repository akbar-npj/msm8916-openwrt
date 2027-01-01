'use strict';
'require view';
'require fs';
'require ui';

function cupsUrl(path) {
	var proto = (window.location.protocol === 'https:') ? 'http:' : window.location.protocol;
	var host = window.location.hostname;

	if (host.indexOf(':') >= 0 && host.charAt(0) !== '[')
		host = '[' + host + ']';

	return proto + '//' + host + ':631' + path;
}

function parsePackageList(text) {
	try {
		var data = JSON.parse(text || '[]');
		return Array.isArray(data) ? data : [];
	}
	catch (e) {
		return [];
	}
}

function depName(dep) {
	return String(dep || '').split(/[<>=~ ]/)[0];
}

function expandComponents(bundle, byName) {
	var out = [];
	var seen = {};

	function add(name) {
		name = depName(name);
		if (!name || seen[name])
			return;
		seen[name] = true;
		out.push(name);
	}

	function addMetaOrComponent(name, depth) {
		name = depName(name);
		if (!name || depth > 4)
			return;
		if (name === 'cups-print-server' || /^cups-printer-/.test(name)) {
			var meta = byName[name];
			if (meta && Array.isArray(meta.depends)) {
				meta.depends.forEach(function(d) { addMetaOrComponent(d, depth + 1); });
				return;
			}
		}
		add(name);
	}

	(bundle.depends || []).forEach(function(d) { addMetaOrComponent(d, 0); });
	return out;
}

function runPkg(args) {
	return fs.exec_direct('/usr/libexec/package-manager-call', args, 'json');
}

return view.extend({
	load: function() {
		return Promise.all([
			fs.exec('/etc/init.d/cupsd', [ 'running' ]).then(function(res) {
				return !!(res && res.code === 0);
			}).catch(function() {
				return false;
			}),
			fs.exec_direct('/usr/libexec/package-manager-call', [ 'list-available' ], 'text').catch(function() {
				return '[]';
			}),
			fs.exec_direct('/usr/libexec/package-manager-call', [ 'list-installed' ], 'text').catch(function() {
				return '[]';
			})
		]);
	},

	render: function(data) {
		var running = data[0];
		var available = parsePackageList(data[1]);
		var installed = parsePackageList(data[2]);
		var byName = {};
		var installedSet = {};
		var bundles = [];
		var readonly = !L.hasViewPermission();

		available.forEach(function(pkg) {
			if (pkg && pkg.name)
				byName[pkg.name] = pkg;
		});
		installed.forEach(function(pkg) {
			if (pkg && pkg.name)
				installedSet[pkg.name] = true;
		});
		available.forEach(function(pkg) {
			if (pkg && pkg.name && /^cups-printer-/.test(pkg.name) && !pkg.name.startsWith('cups-printer-km1590mf-'))
				bundles.push(pkg);
		});
		bundles.sort(function(a, b) { return a.name.localeCompare(b.name); });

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

		function installSelected(bundle, selected) {
			if (!selected.length) {
				ui.addNotification(null, E('p', {}, _('Select at least one component to install.')), 'error');
				return;
			}

			var components = expandComponents(bundle, byName);
			var allSelected = components.length > 0 && components.every(function(name) {
				return selected.indexOf(name) >= 0;
			});
			var argv = [ 'install' ].concat(allSelected ? [ bundle.name ] : selected);

			ui.showModal(_('Installing printer support'), [
				E('p', { 'class': 'spinning' }, _('Installing selected packages…'))
			]);

			runPkg(argv).then(function(res) {
				var ok = res && res.code === 0;
				ui.hideModal();
				ui.addNotification(null, E('div', [
					E('p', {}, ok ? _('Installation completed. Reloading…') : _('Installation failed.')),
					(res && (res.stderr || res.stdout)) ? E('pre', {}, res.stderr || res.stdout) : ''
				]), ok ? 'info' : 'error');
				if (ok)
					window.setTimeout(function() { window.location.reload(); }, 1500);
			}).catch(function(err) {
				ui.hideModal();
				ui.addNotification(null, E('p', {}, _('Unable to run package manager: ') + (err.message || err)), 'error');
			});
		}

		var bundleNodes = [];
		if (!bundles.length) {
			bundleNodes.push(E('p', { 'class': 'cbi-value-description' },
				_('No printer bundles are available in the package lists. Update the package lists from System → Software and reload this page.')));
		}
		bundles.forEach(function(bundle) {
			var components = expandComponents(bundle, byName);
			var boxes = [];
			var selected = [];
			var list = E('div', {});

			components.forEach(function(name) {
				var pkg = byName[name] || { name: name };
				var id = 'cups-bundle-' + bundle.name + '-' + name;
				var cb = E('input', {
					'type': 'checkbox',
					'id': id,
					'name': id,
					'checked': true,
					'change': function(ev) {
						if (ev.target.checked) {
							if (selected.indexOf(name) < 0) selected.push(name);
						}
						else {
							selected = selected.filter(function(n) { return n !== name; });
						}
					}
				});
				selected.push(name);
				boxes.push(cb);
				list.appendChild(E('label', {
					'for': id,
					'style': 'display:block;margin:4px 0 4px 6px'
				}, [
					cb, ' ',
					E('strong', {}, name),
					installedSet[name] ? E('span', { 'style': 'color:#2e7d32' }, ' ✓') : '',
					' ',
					E('span', { 'class': 'cbi-value-description' },
						(pkg.description || '').split('\n')[0])
				]));
			});

			bundleNodes.push(E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, bundle.name),
				E('p', {}, (bundle.description || '').split('\n')[0]),
				E('p', { 'class': 'cbi-value-description' },
					_('All components are selected by default. Uncheck optional packages you do not need, then install.')),
				list,
				E('div', { 'class': 'button-row', 'style': 'margin-top:8px' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-action',
						'disabled': readonly,
						'click': function() { installSelected(bundle, selected); }
					}, _('Install selected packages'))
				])
			]));
		});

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
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Printer support bundles')),
				E('p', { 'class': 'cbi-value-description' },
					_('Bundles are discovered from packages named cups-printer-*. Install all selected components in one step, or uncheck optional packages first.'))
			]),
			E('div', {}, bundleNodes)
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
