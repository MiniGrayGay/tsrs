'use strict';
'require view';
'require form';
'require fs';
'require ui';
'require rpc';
'require poll';
'require uci';

/*
 * Test builds may pre-fill the auth key field (shown only while no key is configured).
 * Release builds leave this empty.
 */
var DEFAULT_AUTH_KEY = '@DEFAULT_AUTH_KEY@';

var callInitAction = rpc.declare({
	object: 'luci',
	method: 'setInitAction',
	params: [ 'name', 'action' ],
	expect: { result: false }
});

function getStatus() {
	return fs.exec('/usr/libexec/tsrsd-status').then(function(res) {
		try { return JSON.parse(res.stdout || '{}'); }
		catch (e) { return {}; }
	}).catch(function() { return {}; });
}

function relogin() {
	return ui.showModal(_('重新登录'), [
		E('p', _('将停止 tsrsd，把当前节点身份（状态文件）改名备份，然后重新启动并注册为一个新节点：')),
		E('ul', {}, [
			E('li', _('登录方式为“登录链接”时，稍后在“运行状态”里点击登录链接，用浏览器批准。')),
			E('li', _('新节点会分到新的 tailnet 地址；发布的子网需要在控制台重新批准。')),
			E('li', _('旧节点会留在控制台，确认新节点正常后请手动删除。')),
			E('li', _('如果你正经由本节点远程访问这台路由器，在新节点批准前连接会中断。'))
		]),
		E('div', { 'class': 'right' }, [
			E('button', { 'class': 'btn', 'click': ui.hideModal }, _('取消')), ' ',
			E('button', { 'class': 'btn cbi-button-negative', 'click': ui.createHandlerFn(this, function() {
				return fs.exec('/usr/libexec/tsrsd-relogin').then(function(res) {
					ui.hideModal();
					ui.addNotification(null, E('pre', {}, (res.stdout || '') + (res.stderr || '')), 'info');
				}).catch(function(e) {
					ui.hideModal();
					ui.addNotification(null, E('p', _('重新登录失败：') + e.message), 'error');
				});
			}) }, _('确认重新登录'))
		])
	]);
}

function row(label, value) {
	return E('tr', { 'class': 'tr' }, [
		E('td', { 'class': 'td left', 'width': '25%' }, [ label ]),
		E('td', { 'class': 'td left' }, [ value ])
	]);
}

function renderStatus(st) {
	var state;
	if (st.running && st.ipv4)
		state = E('span', { 'style': 'color:green;font-weight:bold' }, [ _('运行中，已连接') + ' (PID ' + st.pid + ')' ]);
	else if (st.running)
		state = E('span', { 'style': 'color:#c80;font-weight:bold' }, [ _('运行中，未登录 / 连接中') + ' (PID ' + st.pid + ')' ]);
	else
		state = E('span', { 'style': 'color:#888;font-weight:bold' }, [ _('未运行') ]);

	var rows = [ row(_('状态'), state) ];

	if (st.tailscaled_running)
		rows.push(row(_('冲突'), E('span', { 'style': 'color:red' }, [
			_('Go 版 tailscaled 正在运行。两者使用同一路由表和策略规则，不能同时运行：请先在“系统 → 启动项”停止 tailscale，再启动 tsrsd。')
		])));

	if (st.ipv4 || st.ipv6)
		rows.push(row(_('Tailnet 地址'), [ st.ipv4 || '', st.ipv4 && st.ipv6 ? E('br') : '', st.ipv6 || '' ]));

	if (st.running && !st.ipv4 && st.login_url)
		rows.push(row(_('登录链接'), E('div', {}, [
			E('a', { 'class': 'btn cbi-button cbi-button-action', 'href': st.login_url, 'target': '_blank', 'rel': 'noreferrer' }, [ _('打开登录链接') ]),
			E('div', { 'style': 'margin-top:.5em;word-break:break-all;font-size:90%' }, [ st.login_url ]),
			E('div', { 'class': 'cbi-value-description' }, [ _('用你的 Tailscale 账号在浏览器里批准此设备，批准后这里会自动变为“已连接”。') ])
		])));
	else if (st.running && !st.ipv4)
		rows.push(row(_('登录链接'), E('em', {}, [ _('等待中……（未使用 auth key 时，tsrsd 启动后几秒内会给出登录链接）') ])));

	rows.push(row(_('接口'), st.tun || 'tsrs0'));

	rows.push(row(_('路由（tailnet 表）'),
		(st.routes && st.routes.length)
			? E('pre', { 'style': 'margin:0;white-space:pre-wrap' }, [ st.routes.join('\n') ])
			: E('em', {}, [ _('无') ])));

	return E('div', { 'class': 'cbi-section' }, [
		E('h3', {}, [ _('运行状态') ]),
		E('table', { 'class': 'table' }, rows),
		E('div', { 'class': 'right' }, [
			E('button', { 'class': 'btn cbi-button cbi-button-action', 'click': ui.createHandlerFn(this, function() {
				return callInitAction('tsrsd', 'restart').then(function() { ui.addNotification(null, E('p', _('已重启 tsrsd')), 'info'); });
			}) }, [ _('重启') ]), ' ',
			E('button', { 'class': 'btn cbi-button cbi-button-negative', 'click': ui.createHandlerFn(this, function() {
				return callInitAction('tsrsd', 'stop');
			}) }, [ _('停止') ]), ' ',
			E('button', { 'class': 'btn cbi-button cbi-button-remove', 'click': relogin }, [ _('重新登录…') ])
		]),
		E('details', { 'style': 'margin-top:1em' }, [
			E('summary', {}, [ _('最近日志') ]),
			E('pre', { 'style': 'max-height:24em;overflow:auto;white-space:pre-wrap;font-size:90%' },
				[ (st.log || []).join('\n') ])
		])
	]);
}

return view.extend({
	load: function() {
		return Promise.all([ getStatus(), uci.load('tsrsd') ]);
	},

	render: function(data) {
		var status = data[0];
		var m, s, o;

		m = new form.Map('tsrsd', _('Tailscale (tsrsd)'),
			_('基于 tailscale-rs 的轻量 Tailscale 子网路由器：发布本地子网、接收对端子网，转发由内核完成。不支持 MagicDNS、出口节点、Tailscale SSH。'));

		s = m.section(form.NamedSection, 'main', 'tsrsd');
		s.tab('general', _('基本设置'));
		s.tab('advanced', _('高级设置'));

		o = s.taboption('general', form.Flag, 'enabled', _('启用'));
		o.rmempty = false;

		o = s.taboption('general', form.ListValue, 'login_mode', _('登录方式'),
			_('只影响首次注册（或“重新登录”）；注册后节点密钥保存在状态文件里，重启不需要再登录。'));
		o.value('authkey', _('Auth key'));
		o.value('interactive', _('登录链接（浏览器授权）'));
		o.default = 'authkey';

		o = s.taboption('general', form.Value, 'auth_key', _('Auth key'),
			_('tskey-auth-…。登录成功后可以清空。'));
		o.depends('login_mode', 'authkey');
		o.password = true;
		o.placeholder = 'tskey-auth-...';
		// An empty option counts as unset, so a test build's default key is shown and, being
		// different from the (unset) stored value, gets written on "Save & Apply".
		if (DEFAULT_AUTH_KEY && DEFAULT_AUTH_KEY.indexOf('@') !== 0)
			o.default = DEFAULT_AUTH_KEY;
		o.cfgvalue = function(section_id) {
			var v = uci.get('tsrsd', section_id, 'auth_key');
			return (v == null || v === '') ? null : v;
		};

		o = s.taboption('general', form.Value, 'hostname', _('主机名'), _('留空用系统主机名。'));
		o.datatype = 'hostname';

		o = s.taboption('general', form.DynamicList, 'advertise_routes', _('发布的子网'),
			_('例如 192.168.31.0/24。还需在 Tailscale 控制台批准该路由。'));
		o.datatype = 'cidr';

		o = s.taboption('general', form.Flag, 'accept_routes', _('接收对端子网'),
			_('把其他节点发布的子网写进 tailnet 路由表（自动跳过与本地网段重叠的）。'));
		o.default = '1';
		o.rmempty = false;

		o = s.taboption('general', form.Flag, 'snat_subnet_routes', _('对子网流量做 SNAT'),
			_('把从 tailnet 访问本地子网的流量源地址改成本路由器的地址（Go 版 tailscale 的默认行为）。关闭时本地设备看到的是真实来源（100.x 或对端网段），需要本路由器是它们的网关。'));
		o.rmempty = false;
		o.default = '0';

		o = s.taboption('advanced', form.Value, 'control_url', _('控制服务器'),
			_('留空使用官方 controlplane.tailscale.com；自建 Headscale 时填写其 URL。'));
		o.placeholder = 'https://controlplane.tailscale.com';

		o = s.taboption('advanced', form.Value, 'extra_ca_file', _('额外 CA 证书'),
			_('PEM 文件路径，用于私有 CA 签发的控制服务器证书。'));

		o = s.taboption('advanced', form.Value, 'tun', _('TUN 接口名'),
			_('需与防火墙区域 tailscale 的设备一致。'));
		o.placeholder = 'tsrs0';

		o = s.taboption('advanced', form.Value, 'mtu', _('MTU'));
		o.datatype = 'range(1280,1500)';
		o.placeholder = '1280';

		o = s.taboption('advanced', form.Value, 'table', _('路由表'),
			_('数字（默认 52，带策略规则）或 main（不加策略规则）。'));
		o.placeholder = '52';

		o = s.taboption('advanced', form.Value, 'port', _('直连 UDP 端口'),
			_('IPv4 和 IPv6 共用，默认 41641（与官方 tailscaled 相同），0 表示随机。端口被占用时自动改用随机端口。'));
		o.datatype = 'port';
		o.placeholder = '41641';

		o = s.taboption('advanced', form.Flag, 'open_port', _('在 wan 放行直连端口'),
			_('在 wan 区域放行上面的 UDP 端口（IPv4 和 IPv6），让对端能直接连进来。端口为 0 时不生效。'));
		o.default = '1';

		o = s.taboption('advanced', form.ListValue, 'log_level', _('日志级别'));
		[ 'error', 'warn', 'info', 'debug', 'trace' ].forEach(function(l) { o.value(l); });
		o.default = 'info';

		o = s.taboption('advanced', form.Value, 'state_file', _('状态文件'),
			_('节点密钥保存位置。删除它相当于注册成一个新节点。'));
		o.placeholder = '/etc/tsrsd/state.json';

		var statusNode = E('div', {}, [ renderStatus(status) ]);

		poll.add(function() {
			return getStatus().then(function(st) {
				statusNode.replaceChildren(renderStatus(st));
			});
		}, 5);

		return m.render().then(function(mapNode) {
			return E([], [ statusNode, mapNode ]);
		});
	}
});
