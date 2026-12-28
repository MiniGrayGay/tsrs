'use strict';
'require view';
'require form';

return view.extend({
	render: function() {
		var m, s, o;

		m = new form.Map('tsrsd', _('Tailscale (tsrsd) 设置'),
			_('登录、换账号和运行状态在“概览”页。保存并应用后 tsrsd 会按新设置自动重启。'));

		s = m.section(form.NamedSection, 'main', 'tsrsd');
		s.tab('general', _('基本'));
		s.tab('network', _('网络和直连'));
		s.tab('proxy', _('与 PassWall2 共存'));
		s.tab('advanced', _('高级'));

		/* Basic */
		o = s.taboption('general', form.Flag, 'enabled', _('启用'),
			_('开机自动运行。在“概览”页登录或启动时会自动打开，停止时会自动关闭。'));
		o.rmempty = false;

		o = s.taboption('general', form.Value, 'hostname', _('主机名'), _('留空用系统主机名。'));
		o.datatype = 'hostname';

		o = s.taboption('general', form.DynamicList, 'advertise_routes', _('发布的子网'),
			_('例如 192.168.31.0/24。还需在 Tailscale 控制台批准，批准状态显示在“概览”页。'));
		o.datatype = 'cidr';

		o = s.taboption('general', form.Flag, 'accept_routes', _('接收对端子网'),
			_('把其他节点发布的子网写进 tailnet 路由表（自动跳过与本地网段重叠的）。'));
		o.default = '1';
		o.rmempty = false;

		o = s.taboption('general', form.Flag, 'snat_subnet_routes', _('对子网流量做 SNAT'),
			_('把从 tailnet 访问本地子网的流量源地址改成本路由器的地址（Go 版 tailscale 的默认行为）。关闭时本地设备看到的是真实来源（100.x 或对端网段），需要本路由器是它们的网关。'));
		o.rmempty = false;
		o.default = '0';

		/* Network / direct connections */
		o = s.taboption('network', form.Value, 'port', _('直连 UDP 端口'),
			_('IPv4 和 IPv6 共用，默认 41641（与官方 tailscaled 相同），0 表示随机。端口被占用时自动改用随机端口。'));
		o.datatype = 'port';
		o.placeholder = '41641';

		o = s.taboption('network', form.Flag, 'open_port', _('在 wan 放行直连端口'),
			_('在 wan 区域放行上面的 UDP 端口（IPv4 和 IPv6），让对端能直接连进来。端口为 0 时不生效。'));
		o.default = '1';

		o = s.taboption('network', form.Value, 'tun', _('TUN 接口名'),
			_('需与防火墙区域 tailscale 的设备一致。'));
		o.placeholder = 'tsrs0';

		o = s.taboption('network', form.Value, 'mtu', _('MTU'));
		o.datatype = 'range(1280,1500)';
		o.placeholder = '1280';

		o = s.taboption('network', form.Value, 'table', _('路由表'),
			_('数字（默认 52，带策略规则）或 main（不加策略规则）。'));
		o.placeholder = '52';

		/* Transparent proxy on the same router */
		o = s.taboption('proxy', form.ListValue, 'control_via', _('控制服务器和 DERP'),
			_('只影响登录、节点信息和中继用的 TCP 连接。STUN、打洞和直连流量无论选哪个都不走代理。') + '<br />' +
			_('直连：不进 PassWall2。如果开了 FakeDNS 且 tailscale.com 走代理，按域名建立的连接只能拿到假地址，仍会经 PassWall2；想完全直连，把 tailscale.com（自建服务器则是它的域名）加进 PassWall2 的直连规则。') + '<br />' +
			_('跟随 PassWall2：按它的分流规则走，直连访问控制服务器不稳定时用。需要 PassWall2 打开“路由器本机代理”，否则等于直连。'));
		o.value('direct', _('直连'));
		o.value('proxy', _('跟随 PassWall2'));
		o.default = 'direct';
		o.rmempty = false;

		o = s.taboption('proxy', form.Flag, 'tailnet_dns', _('跨 tailnet 的 DNS 查询不劫持'),
			_('局域网设备直接查对端的 DNS 服务器，或对端查你内网里的 DNS 服务器时，不被 PassWall2 的“DNS 重定向”截走。发给本路由器的查询不受影响。'));
		o.default = '1';
		o.rmempty = false;

		/* Advanced */
		o = s.taboption('advanced', form.Value, 'control_url', _('控制服务器'),
			_('留空使用官方 controlplane.tailscale.com；自建 Headscale 时填写其 URL。改了以后需要在“概览”页重新登录。'));
		o.placeholder = 'https://controlplane.tailscale.com';

		o = s.taboption('advanced', form.Value, 'extra_ca_file', _('额外 CA 证书'),
			_('PEM 文件路径，用于私有 CA 签发的控制服务器证书。'));

		o = s.taboption('advanced', form.ListValue, 'log_level', _('日志级别'));
		[ 'error', 'warn', 'info', 'debug', 'trace' ].forEach(function(l) { o.value(l); });
		o.default = 'info';

		o = s.taboption('advanced', form.Value, 'state_file', _('状态文件'),
			_('节点身份（密钥）保存位置。删除它相当于注册成一个新节点。'));
		o.placeholder = '/etc/tsrsd/state.json';

		return m.render();
	}
});
