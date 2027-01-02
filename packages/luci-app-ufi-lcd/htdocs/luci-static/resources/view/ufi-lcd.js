'use strict';
'require view';
'require form';

var pageNames = [
	[ 'clock', _('Clock and status') ],
	[ 'network', _('Mobile network') ],
	[ 'phone', _('Phone: VoLTE and SMS') ],
	[ 'address', _('Addresses and battery') ],
	[ 'system', _('System') ],
	[ 'wifi', _('Wi-Fi QR code') ],
	[ 'air', _('Air quality') ],
	[ 'cell', _('Cell tower') ],
	[ 'signal', _('LTE signal') ],
	[ 'gps', _('GPS') ]
];

return view.extend({
	render: function() {
		var m, s, o, hours = [];
		for (var h = 0; h < 24; h++)
			hours.push(('0' + h).slice(-2) + ':00');

		m = new form.Map('ufi-lcd', _('UFI LCD'),
			_('The program that drives the 128x128 screen. Power key: a short press shows the next page, ' +
			  'two quick presses go back, holding it for 3 seconds powers off (reboots on the charger). ' +
			  'Changes apply at once.'));

		s = m.section(form.NamedSection, 'main', 'lcd', _('Screen program'));
		s.anonymous = true;
		o = s.option(form.Flag, 'enabled', _('Enable ufi-lcd'),
			_('While on, lcd-dashboard, lcd-control, pwrkey-monitor, lcd-logo and lcd-reader are switched off. ' +
			  'Switching ufi-lcd off brings back the ones it switched off; on a board with the ufi_lcd feature ' +
			  'the screen then stays dark. It runs only on such a board with the 128x128 32 bpp framebuffer.'));
		o.default = '1';
		o.rmempty = false;

		s = m.section(form.NamedSection, 'main', 'lcd', _('Settings'));
		s.anonymous = true;
		s.tab('look', _('Look'));
		s.tab('pages', _('Pages'));
		s.tab('panel', _('Panel'));
		s.tab('air', _('Air quality'));

		o = s.taboption('look', form.ListValue, 'theme', _('Theme'));
		o.value('light', _('Light (cream)'));
		o.value('dark', _('Dark'));
		o.value('auto', _('Auto: dark at night'));
		o.default = 'light';

		o = s.taboption('look', form.ListValue, 'dark_from', _('Dark from'));
		hours.forEach(function(t, i) { o.value(String(i), t); });
		o.default = '20';
		o.depends('theme', 'auto');

		o = s.taboption('look', form.ListValue, 'dark_to', _('Dark until'));
		hours.forEach(function(t, i) { o.value(String(i), t); });
		o.default = '7';
		o.depends('theme', 'auto');

		o = s.taboption('look', form.Value, 'brightness', _('Brightness (1-8)'));
		o.datatype = 'range(1,8)';
		o.placeholder = '8';

		o = s.taboption('look', form.Value, 'sleep', _('Screen off after, seconds'), _('0: never.'));
		o.datatype = 'range(0,3600)';
		o.placeholder = '15';

		o = s.taboption('pages', form.MultiValue, 'pages', _('Pages to show'),
			_('The Wi-Fi QR code page shows the network password to anyone who can see the screen. ' +
			  'The GPS page switches the modem\'s receiver on only while it is showing.'));
		pageNames.forEach(function(p) { o.value(p[0], p[1]); });

		o = s.taboption('pages', form.ListValue, 'start_page', _('Page after wake-up'),
			_('The page shown when the screen comes on. It has to be in the list above.'));
		o.value('', _('Where it stopped'));
		pageNames.slice(0, 6).forEach(function(p) { o.value(p[0], p[1]); });
		o.default = '';

		o = s.taboption('panel', form.ListValue, 'colour_order', _('Colour order'),
			_('RGB on the HM-MIFIB-V18. To check: stop the screen and run <code>ufi-lcd --colortest</code> ' +
			  '(red, green, blue, white, black, two seconds each).'));
		o.value('rgb', 'RGB');
		o.value('bgr', 'BGR');
		o.default = 'rgb';

		o = s.taboption('panel', form.Flag, 'invert', _('Invert colours'),
			_('Tick it if white looks black. On for the HM-MIFIB-V18.'));
		o.default = '1';
		o.rmempty = false;

		o = s.taboption('air', form.Value, 'city', _('City (Latin letters)'), _('Label on the air quality page.'));
		o = s.taboption('air', form.Value, 'latitude', _('Latitude'),
			_('The air quality page (open-meteo.com) needs latitude and longitude; without them it fetches nothing.'));
		o.datatype = 'and(float,range(-90,90))';
		o = s.taboption('air', form.Value, 'longitude', _('Longitude'));
		o.datatype = 'and(float,range(-180,180))';

		return m.render();
	}
});
