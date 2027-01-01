'use strict';
'require view';
'require fs';
'require ui';
'require poll';
'require dom';

/*
 * Test builds may pre-fill the auth key box (see pack-luci-apk.sh). Release builds leave this empty.
 */
var DEFAULT_AUTH_KEY = '@DEFAULT_AUTH_KEY@';

function getStatus() {
	return fs.exec('/usr/libexec/tsrsd-status').then(function(res) {
		var st;
		try { st = JSON.parse(res.stdout || '{}'); }
		catch (e) { st = {}; }
		var d = null;
		try { d = st.daemon ? JSON.parse(st.daemon) : null; }
		catch (e) { d = null; }
		// The status file belongs to one tsrsd process: from a running one it is current, from a
		// dead one it only tells why the last run ended.
		st.d = (d && st.running && String(d.pid) === String(st.pid)) ? d : null;
		st.last = (d && !st.d) ? d : null;
		st.now = +st.now || Math.floor(Date.now() / 1000);
		// Name of the logged-in identity from tsrsd's marker file (also known while stopped).
		try { st.nodeInfo = st.node ? JSON.parse(st.node) : null; }
		catch (e) { st.nodeInfo = null; }
		try { st.backupInfo = st.backup_node ? JSON.parse(st.backup_node) : null; }
		catch (e) { st.backupInfo = null; }
		return st;
	}).catch(function() { return {}; });
}

function run(cmd, args) {
	return fs.exec(cmd, args).then(function(res) {
		if (res.code !== 0)
			throw new Error(((res.stderr || '') + (res.stdout || '')).trim() || ('exit ' + res.code));
		return res;
	});
}

function notify(msg, kind) {
	ui.addTimeLimitedNotification(null, E('p', {}, [ msg ]), 6000, kind || 'info');
}

function copyText(text) {
	if (navigator.clipboard && window.isSecureContext)
		return navigator.clipboard.writeText(text).then(function() { notify(_('已复制')); });
	var ta = E('textarea', { 'style': 'position:fixed;top:-1000px' }, [ text ]);
	document.body.appendChild(ta);
	ta.select();
	var ok = false;
	try { ok = document.execCommand('copy'); } catch (e) {}
	document.body.removeChild(ta);
	notify(ok ? _('已复制') : _('复制失败，请手动选中复制'), ok ? 'info' : 'warning');
	return Promise.resolve();
}

function fmtDate(sec) {
	return new Date(sec * 1000).toLocaleString();
}

/* "20261213153012" (backup name) -> "2026-12-13 15:30:12" */
function fmtStamp(s) {
	var m = /^(\d{4})(\d\d)(\d\d)(\d\d)(\d\d)(\d\d)$/.exec(s || '');
	return m ? '%s-%s-%s %s:%s:%s'.format(m[1], m[2], m[3], m[4], m[5], m[6]) : (s || '');
}

function fmtDur(sec) {
	if (sec < 90) return _('%d 秒').format(sec);
	if (sec < 5400) return _('%d 分钟').format(Math.round(sec / 60));
	if (sec < 172800) return _('%d 小时').format(Math.round(sec / 3600));
	return _('%d 天').format(Math.round(sec / 86400));
}

function fmtAgo(sec) {
	return _('%s前').format(fmtDur(sec));
}

function nodeName(n) {
	return n && n.hostname ? n.hostname + (n.tailnet ? '  (' + n.tailnet + ')' : '') : '';
}

/* tsrsd rewrites its status file at least every 30 s; this much older means it is stuck. */
var STALE_SECS = 90;
/* Still connecting after this long: say what to check. */
var SLOW_CONNECT_SECS = 30;

function stale(st) {
	return st.d && st.d.updated && (st.now - st.d.updated) > STALE_SECS;
}

/* States in which the node is logged in. */
function loggedIn(d) {
	return d && (d.state === 'running' || d.state === 'expired' || d.state === 'disconnected');
}

function badge(text, color) {
	return E('span', { 'style': 'color:' + color + ';font-weight:bold' }, [ text ]);
}

function row(label, value) {
	return E('tr', { 'class': 'tr' }, [
		E('td', { 'class': 'td left', 'width': '25%' }, [ label ]),
		E('td', { 'class': 'td left' }, Array.isArray(value) ? value : [ value ])
	]);
}

var GREEN = 'green', AMBER = '#c80', RED = '#c00', GREY = '#888';

/* What to show as the state, from the system and tsrsd's own status. */
function phase(st) {
	var d = st.d;
	if (!st.running)
		return st.enabled ? [ _('未运行（启动失败或正在重启）'), RED ] : [ _('已停止'), GREY ];
	if (!d)
		return [ _('运行中，启动中……'), AMBER ];
	if (stale(st))
		return [ _('tsrsd 没有响应（状态已经 %s没更新）').format(fmtDur(st.now - d.updated)), RED ];
	switch (d.state) {
	case 'connecting':
		var wait = d.started ? st.now - d.started : 0;
		var what = st.key_pending ? _('正在用 auth key 登录') : _('正在连接控制服务器');
		return wait > SLOW_CONNECT_SECS ? [ what + _('（已等 %s）').format(fmtDur(wait)), AMBER ] : [ what + '……', AMBER ];
	case 'needs_login': return [ _('等待登录'), AMBER ];
	case 'key_rejected': return [ _('auth key 被拒绝'), RED ];
	case 'expired': return [ _('节点密钥已过期'), RED ];
	case 'disconnected': return [ _('控制服务器连不上'), AMBER ];
	case 'running': return [ _('已连接'), GREEN ];
	}
	return [ d.state, AMBER ];
}

/* Show the login card: not logged in yet, or a login is needed again. */
function needsLogin(st) {
	var d = st.d;
	if (d)
		return d.state === 'needs_login' || d.state === 'key_rejected' || (d.state === 'connecting' && !st.registered);
	return !st.registered;
}

return view.extend({
	handleSave: null,
	handleSaveApply: null,
	handleReset: null,

	load: function() {
		return getStatus();
	},

	/* Elements kept across refreshes, so typed text survives the 5 s poll. */
	keyInput: null,

	svc: function(action) {
		var self = this;
		return run('/usr/libexec/tsrsd-ctl', [ action ]).then(function() {
			notify({ start: _('tsrsd 已启动'), stop: _('tsrsd 已停止（已取消“启用”）'), restart: _('tsrsd 已重启') }[action]);
		}).catch(function(e) {
			notify(_('操作失败：') + e.message, 'error');
		}).then(function() { return self.refresh(); });
	},

	login: function(args) {
		var self = this;
		return run('/usr/libexec/tsrsd-login', args).then(function() {
			if (self.keyInput)
				self.keyInput.value = '';
			notify(args.indexOf('key') >= 0 ? _('正在用 auth key 登录……') : _('正在获取登录链接，几秒后显示在这里'));
		}).catch(function(e) {
			notify(_('登录失败：') + e.message, 'error');
		}).then(function() { return self.refresh(); });
	},

	restore: function() {
		var self = this;
		return run('/usr/libexec/tsrsd-login', [ 'restore' ]).then(function() {
			notify(_('已恢复旧节点，正在连接……'));
		}).catch(function(e) {
			notify(_('恢复失败：') + e.message, 'error');
		}).then(function() { return self.refresh(); });
	},

	loginWithKey: function(args, input) {
		var key = (input.value || '').trim();
		if (key.indexOf('tskey-') !== 0) {
			notify(_('请输入以 tskey- 开头的 auth key'), 'warning');
			input.focus();
			return Promise.resolve();
		}
		return this.login(args.concat([ 'key', key ]));
	},

	relogin: function() {
		var self = this;
		var keyBox = E('input', { 'class': 'cbi-input-password', 'type': 'password', 'placeholder': 'tskey-auth-...', 'style': 'width:100%' });
		var byKey = E('input', { 'type': 'radio', 'name': 'tsrsd-relogin', 'value': 'key' });
		var byBrowser = E('input', { 'type': 'radio', 'name': 'tsrsd-relogin', 'value': 'browser', 'checked': 'checked' });
		keyBox.addEventListener('focus', function() { byKey.checked = true; });

		ui.showModal(_('换账号 / 重新登录'), [
			E('p', {}, [ _('tsrsd 会把当前节点身份（状态文件）改名备份，然后注册成一个新节点：') ]),
			E('ul', {}, [
				E('li', {}, [ _('新节点会分到新的 tailnet 地址，发布的子网要在控制台重新批准。') ]),
				E('li', {}, [ _('旧节点会留在控制台，确认新节点正常后请手动删除。') ]),
				E('li', {}, [ _('如果你正经由本节点远程访问这台路由器，新节点登录前连接会中断。') ]),
				E('li', {}, [ _('如果 key 输错或没完成登录，可以在概览页点“恢复旧节点”回到原来的节点。') ])
			]),
			E('p', {}, [ E('label', {}, [ byBrowser, ' ', _('用浏览器登录（之后在概览页打开登录链接）') ]) ]),
			E('p', {}, [ E('label', {}, [ byKey, ' ', _('用 auth key 登录（只用这一次，不保存）') ]) ]),
			E('p', {}, [ keyBox ]),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', 'click': ui.hideModal }, [ _('取消') ]), ' ',
				E('button', { 'class': 'btn cbi-button-negative', 'click': ui.createHandlerFn(this, function() {
					if (byKey.checked && (keyBox.value || '').trim().indexOf('tskey-') !== 0) {
						notify(_('请输入以 tskey- 开头的 auth key'), 'warning');
						return;
					}
					ui.hideModal();
					return byKey.checked
						? self.login([ '--new', 'key', keyBox.value.trim() ])
						: self.login([ '--new', 'browser' ]);
				}) }, [ _('确认重新登录') ])
			])
		]);
	},

	renderState: function(st) {
		var d = st.d, ph = phase(st), rows = [ row(_('状态'), badge(ph[0], ph[1])) ];

		if (st.tailscaled_running)
			rows.push(row(_('冲突'), badge(_('Go 版 tailscaled 正在运行。两者共用路由表和策略规则，不能同时运行：请先在“系统 → 启动项”停止 tailscale。'), RED)));

		var err = (d && d.error) || (st.last && st.last.error);
		if (err)
			rows.push(row(st.d ? _('错误') : _('上次运行出错'), E('span', { 'style': 'color:' + RED }, [ err ])));

		if (stale(st))
			rows.push(row(_('提示'), _('tsrsd 进程还在，但已经一段时间没有更新状态，可能卡住了。可以点“重启”，并在“日志”页看看最后的输出。')));
		else if (d && d.state === 'expired')
			rows.push(row(_('提示'), _('对端会断开本节点。可以在 Tailscale 控制台给这台设备续期（或关闭密钥过期），续期后这里会自动恢复；也可以点“换账号 / 重新登录”注册成新节点。')));
		else if (d && d.state === 'disconnected')
			rows.push(row(_('提示'), _('已经建立的连接一般还能用，但新对端、路由变化和续期都收不到。请检查路由器能否上网、控制服务器能否访问；恢复后这里会自动变回“已连接”。')));
		else if (d && d.state === 'connecting' && d.started && st.now - d.started > SLOW_CONNECT_SECS)
			rows.push(row(_('提示'), _('请检查路由器能否上网，以及“设置 → 高级”里的控制服务器地址。连上之前 tsrsd 会一直重试。')));

		if (d && d.hostname)
			rows.push(row(_('节点名'), nodeName(d)));
		else if (!d && st.registered && st.nodeInfo && st.nodeInfo.hostname)
			rows.push(row(_('节点名'), nodeName(st.nodeInfo) + '  ' + _('（上次登录）')));

		if (d && (d.ipv4 || d.ipv6))
			rows.push(row(_('Tailnet 地址'), [ d.ipv4 || '', d.ipv4 && d.ipv6 ? E('br') : '', d.ipv6 || '' ]));

		if (loggedIn(d)) {
			var exp;
			if (d.key_expiry == null)
				exp = _('不过期');
			else {
				var days = Math.ceil((d.key_expiry - st.now) / 86400);
				var text = fmtDate(d.key_expiry) + '  ';
				if (d.key_expiry <= st.now)
					exp = badge(text + _('（已过期）'), RED);
				else if (days <= 7)
					exp = badge(text + _('（%d 天内过期）').format(days), AMBER);
				else
					exp = text + _('（还有 %d 天）').format(days);
			}
			rows.push(row(_('密钥过期时间'), exp));
		}

		if (d && d.control_url)
			rows.push(row(_('控制服务器'), d.control_url));

		if (d && d.state === 'disconnected')
			rows.push(row(_('上次联系控制服务器'), d.control_seen ? fmtDate(d.control_seen) + '  (' + fmtAgo(st.now - d.control_seen) + ')' : _('未知')));

		var buttons = [];
		if (st.running)
			buttons.push(
				E('button', { 'class': 'btn cbi-button cbi-button-action', 'click': ui.createHandlerFn(this, 'svc', 'restart') }, [ _('重启') ]), ' ',
				E('button', { 'class': 'btn cbi-button cbi-button-negative', 'click': ui.createHandlerFn(this, 'svc', 'stop') }, [ _('停止') ]));
		else if (st.registered)
			buttons.push(E('button', { 'class': 'btn cbi-button cbi-button-apply', 'click': ui.createHandlerFn(this, 'svc', 'start') }, [ _('启动') ]));
		if (st.registered && d && (d.state === 'running' || d.state === 'expired'))
			buttons.push(' ', E('button', { 'class': 'btn cbi-button cbi-button-remove', 'click': ui.createHandlerFn(this, 'relogin') }, [ _('换账号 / 重新登录…') ]));

		return E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, [ _('连接') ]),
			E('table', { 'class': 'table' }, rows),
			E('div', { 'class': 'right' }, buttons)
		]);
	},

	renderLogin: function(st) {
		if (!needsLogin(st))
			return E([]);

		var d = st.d, parts = [];

		if (st.backup) {
			var old = nodeName(st.backupInfo);
			parts.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, [ _('恢复旧节点') ]),
				E('div', { 'class': 'cbi-value-field' }, [
					E('button', { 'class': 'btn cbi-button cbi-button-action', 'click': ui.createHandlerFn(this, 'restore') }, [ _('恢复旧节点') ]),
					E('div', { 'class': 'cbi-value-description' }, [
						(old ? _('回到上次“换账号”前的节点 %s').format(old) : _('回到上次“换账号”前的节点')) +
						_('（%s 备份）。').format(fmtStamp(st.backup)) +
						_('只要它没在控制台被删除，就会用原来的名字和地址重新连上。')
					])
				])
			]));
		}

		if (d && d.state === 'needs_login' && d.login_url) {
			parts.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, [ _('登录链接') ]),
				E('div', { 'class': 'cbi-value-field' }, [
					E('a', { 'class': 'btn cbi-button cbi-button-action', 'href': d.login_url, 'target': '_blank', 'rel': 'noreferrer' }, [ _('打开登录链接') ]), ' ',
					E('button', { 'class': 'btn cbi-button', 'click': function() { copyText(d.login_url); } }, [ _('复制') ]),
					E('div', { 'style': 'margin-top:.5em;word-break:break-all;font-size:90%' }, [ d.login_url ]),
					E('div', { 'class': 'cbi-value-description' }, [ _('在浏览器里用 Tailscale 账号批准这台设备，批准后这里会自动变成“已连接”。') ])
				])
			]));
		}

		if (!this.keyInput) {
			this.keyInput = E('input', { 'class': 'cbi-input-password', 'type': 'password', 'placeholder': 'tskey-auth-...', 'style': 'width:24em;max-width:100%' });
			if (DEFAULT_AUTH_KEY && DEFAULT_AUTH_KEY.indexOf('@') !== 0)
				this.keyInput.value = DEFAULT_AUTH_KEY;
		}

		parts.push(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, [ _('用 auth key 登录') ]),
			E('div', { 'class': 'cbi-value-field' }, [
				this.keyInput, ' ',
				E('button', { 'class': 'btn cbi-button cbi-button-apply', 'click': ui.createHandlerFn(this, 'loginWithKey', [], this.keyInput) }, [ _('登录') ]),
				E('div', { 'class': 'cbi-value-description' }, [ _('key 只用这一次：登录成功或被拒绝后自动删除，不会保存在配置里。') ])
			])
		]));

		if (!(d && d.state === 'needs_login' && d.login_url))
			parts.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, [ _('用浏览器登录') ]),
				E('div', { 'class': 'cbi-value-field' }, [
					E('button', { 'class': 'btn cbi-button cbi-button-action', 'click': ui.createHandlerFn(this, 'login', [ 'browser' ]) }, [ _('获取登录链接') ]),
					E('div', { 'class': 'cbi-value-description' }, [ _('不用 key：tsrsd 启动后几秒内这里会出现登录链接。') ])
				])
			]));

		return E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, [ _('登录') ]),
			E('div', { 'class': 'cbi-section-node' }, parts)
		]);
	},

	renderSubnets: function(st) {
		var d = st.d;
		if (!loggedIn(d))
			return E([]);

		var adv = d.advertised || [], approved = d.approved || [], peers = d.peer_routes || [];
		var skipped = d.skipped_routes || [];
		var advRows = adv.length ? adv.map(function(r) {
			return E('div', {}, [ r, '  ', approved.indexOf(r) >= 0 ? badge(_('已批准'), GREEN) : badge(_('等待在控制台批准'), AMBER) ]);
		}) : [ E('em', {}, [ _('无（在“设置”页添加）') ]) ];

		return E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, [ _('子网') ]),
			E('table', { 'class': 'table' }, [
				row(_('发布的子网'), advRows),
				row(_('收到的对端子网'), peers.length
					? E('pre', { 'style': 'margin:0;white-space:pre-wrap' }, [ peers.join('\n') ])
					: E('em', {}, [ _('无') ]))
			].concat(skipped.length ? [
				// tsrsd 0.1.0-r12 and later: peer subnets it leaves out because they'd take over a local one.
				row(_('没装上的对端子网'), skipped.map(function(k) {
					var why = k.dev
						? _('和本机 %s 上的 %s 重叠').format(k.dev, k.overlaps)
						: _('和本节点发布的 %s 重叠').format(k.overlaps);
					return E('div', {}, [ k.route, '  ', badge(_('已跳过'), AMBER), '  ', E('span', { 'class': 'cbi-value-description' }, [ why ]) ]);
				}))
			] : []))
		]);
	},

	refresh: function() {
		var self = this;
		return getStatus().then(function(st) { self.update(st); });
	},

	update: function(st) {
		dom.content(this.stateNode, this.renderState(st));
		// Re-render the login card only when it changes: re-inserting the key box on every poll
		// would take the focus away while typing.
		var sig = JSON.stringify([ needsLogin(st), st.d && st.d.state, st.d && st.d.login_url, st.backup, st.backup_node ]);
		if (sig !== this.loginSig) {
			this.loginSig = sig;
			dom.content(this.loginNode, this.renderLogin(st));
		}
		dom.content(this.subnetNode, this.renderSubnets(st));
	},

	render: function(st) {
		this.stateNode = E('div');
		this.loginNode = E('div');
		this.subnetNode = E('div');
		this.update(st);

		poll.add(L.bind(this.refresh, this), 5);

		return E([], [
			E('h2', {}, [ _('Tailscale (tsrsd)') ]),
			E('div', { 'class': 'cbi-map-descr' }, [ _('基于 tailscale-rs 的轻量 Tailscale 子网路由器：发布本地子网、接收对端子网，转发由内核完成。不支持 MagicDNS、出口节点、Tailscale SSH。') ]),
			this.stateNode,
			this.loginNode,
			this.subnetNode
		]);
	}
});
