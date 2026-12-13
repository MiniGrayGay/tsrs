'use strict';
'require view';
'require fs';
'require ui';
'require poll';

return view.extend({
	handleSave: null,
	handleSaveApply: null,
	handleReset: null,

	fetch: function() {
		var args = [ this.lines.value ];
		if (this.current.checked)
			args.push('current');
		return fs.exec('/usr/libexec/tsrsd-log', args).then(function(res) {
			return (res.stdout || '').replace(/^.*?tsrsd(-\w+)?\[[0-9]+\]: /gm, '');
		}).catch(function(e) { return _('读取日志失败：') + e.message; });
	},

	refresh: function() {
		var box = this.box;
		var atBottom = box.scrollTop + box.clientHeight >= box.scrollHeight - 20;
		return this.fetch().then(function(text) {
			box.value = text || _('（没有日志）');
			if (atBottom)
				box.scrollTop = box.scrollHeight;
		});
	},

	copy: function() {
		this.box.select();
		var ok = false;
		try { ok = document.execCommand('copy'); } catch (e) {}
		ui.addTimeLimitedNotification(null, E('p', {}, [ ok ? _('已复制') : _('复制失败，请手动选中复制') ]), 4000, ok ? 'info' : 'warning');
	},

	render: function() {
		var self = this;

		this.lines = E('select', { 'class': 'cbi-input-select', 'change': function() { self.refresh(); } },
			[ '100', '300', '1000', '3000' ].map(function(n) {
				return E('option', { 'value': n, 'selected': n === '300' ? 'selected' : null }, [ _('最近 %s 行').format(n) ]);
			}));
		this.current = E('input', { 'type': 'checkbox', 'change': function() { self.refresh(); } });
		this.auto = E('input', { 'type': 'checkbox', 'checked': 'checked' });
		this.box = E('textarea', {
			'readonly': 'readonly', 'wrap': 'off', 'rows': 30,
			'style': 'width:100%;font-family:monospace;font-size:90%'
		});

		poll.add(function() {
			if (self.auto.checked)
				return self.refresh();
		}, 5);

		return this.refresh().then(function() {
			self.box.scrollTop = self.box.scrollHeight;
			return E([], [
				E('h2', {}, [ _('Tailscale (tsrsd) 日志') ]),
				E('div', { 'class': 'cbi-map-descr' }, [
					_('tsrsd 写进系统日志的内容。要看更细的信息，在“设置 → 高级”把日志级别改成 debug。')
				]),
				E('div', { 'style': 'margin:.5em 0;display:flex;gap:1em;align-items:center;flex-wrap:wrap' }, [
					self.lines,
					E('label', {}, [ self.current, ' ', _('只看当前进程') ]),
					E('label', {}, [ self.auto, ' ', _('每 5 秒刷新') ]),
					E('button', { 'class': 'btn cbi-button', 'click': ui.createHandlerFn(self, 'refresh') }, [ _('刷新') ]),
					E('button', { 'class': 'btn cbi-button', 'click': ui.createHandlerFn(self, 'copy') }, [ _('复制') ])
				]),
				self.box
			]);
		});
	}
});
