# 待办

2027-01-01 整理，对应 tsrsd 0.1.0-r11、luci-app-tsrsd r8。长期限制见 README 的“已知限制和后续”。

目标：组网里的子网路由器统一用 tsrsd。手机和电脑继续用官方客户端。

| 设备 | 系统 | 现在 | 目标 |
|---|---|---|---|
| x86-64 软路由 | OpenWrt 25.12.7 | tsrsd r11 | 不变 |
| Redmi AX6000（MT7986A） | ImmortalWrt 25.12.1 | tsrsd r11 | 不变 |
| NanoPi R2S（RK3328） | Debian 13 | Go tailscaled | tsrsd，Go 版停用但不卸载 |

## 1. 新加的节点握手被拒，重启 tsrsd 才恢复

切换 R2S 之前要先查清：它换过来会变成新节点，可能在另外两台上触发同样的问题。

现象（AX6000 当时是 r2，x86 软路由作为新节点加入）：

- AX6000 每次收到握手都报 `ts_tunnel::endpoint: no peer id stored for peer's key`，持续约 7 分钟，直到升级 r11 时重启。
- 同一时间两边的 disco ping/pong 正常，直连路径也选出来了。也就是说节点在 `Peers` 里，但不在 WireGuard 的 `IdMap.node_keys` 里。
- x86 软路由和两个 Go 节点之间正常。

已知：

- `ts_tunnel` 的 `endpoint.rs`、`ids.rs` 和 `retained_bus.rs` 相对上游基线 `ba4cd06` 没有改动，r11 没有针对它的修复。恢复可能只是因为重启。
- 当时还删过一个发布相同子网的旧节点，和出错的先后关系没确认。

要做：

- [ ] 在 `lab/` 里用 r11 复现：运行中加新节点、删旧节点、新旧节点发布同一子网、节点重新登录换 key。
- [ ] 查 `PeerState` 有没有送到 `DataplaneActor`，以及 `upsert_peer` / `remove_peer` 的顺序。
- [ ] 修复并加回归测试，出 r12。

临时办法：在报错的那台上执行 `/etc/init.d/tsrsd restart`。

## 2. Debian 安装包和 R2S 切换

- [ ] arm64 的 deb：程序、systemd 服务、配置文件。
- [ ] SNAT 规则（Go 版默认开，现在只有 OpenWrt 的 init 脚本会生成）。
- [ ] 一条命令退回 Go 版。
- [ ] 先在 arm64 Debian 开发板上测：安装、登录、重启、退回。
- [ ] 到现场再切换 R2S。新节点确认互通之前，不卸载 Go 版，也不在后台删旧节点。

换过去会少 Tailscale SSH，改用普通 SSH。Go 版的节点身份不能沿用，要重新登录和批准子网。

## 3. 本机的 /32 地址会挡掉整个对端子网

`tsrsd` 的 `local_subnets()` 把接口上的 /32 也当成本地子网。x86 软路由上有一个管理交换机用的 `192.168.1.254/32`，于是对端发布的 `192.168.1.0/24` 整条被跳过，只在 debug 日志里有一行。

- [ ] 用策略路由（默认的表 52）时，/32 和 /128 不算冲突：主表的规则排在前面，更具体的本地路由本来就优先。`--table main` 模式保持现在的检查。
- [ ] 跳过路由时写进状态文件，在 LuCI 概览页显示原因。

临时办法：对端额外发布需要访问的那个 /32。

## 4. 预编译程序是旧的

- [ ] `openwrt/tsrsd/prebuilt/tsrsd-aarch64` 还是第一次提交时的版本，`tsrsd-x86_64` 不在仓库里。更新它们，或者不再把二进制放进仓库。
- [ ] `openwrt/tsrsd/Makefile` 没有 `pack-common.sh` 里的“程序太旧”检查。直接编进固件会得到标着 r11、实际是旧程序的包，要补上。

## 5. 日志

- [ ] 连不上的 DERP 区域约每 30 秒重试一次，每次两行 ERROR。重复的失败降级或合并。
- [ ] 重启后偶尔出现 `decrypting disco message error=crypto operation failed`。推测是对端还在用重启前的 disco 公钥，确认后降级。

## 6. 收尾

- [x] `router-targets` 合并到 `main`（2027-01-01）。
- [ ] README 更新实测情况：r11 已在真实的 MT7986A 和官方 OpenWrt 25.12.7 x86-64 上运行，两边都开着 PassWall2，IPv6 直连，局域网互通。
