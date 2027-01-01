# tsrsd: tailscale-rs 子网路由器原型（ImmortalWrt 包）

把官方 [tailscale-rs](https://github.com/tailscale/tailscale-rs)（Rust 版的 tsnet，上游不支持子网路由和内核 TUN）改造成一个使用内核 TUN 的三层子网路由守护进程，用来在 31.1 这类内存小的路由器上替换 Go 版 tailscaled。

- 基线：tailscale-rs `ba4cd06`（2026-12-03）加 `patches/common/` 和 `patches/router/` 或 `patches/car/`（见“补丁分组”），kameo 0.21.1 打上 `patches/kameo-0.21.1-forward-fix.diff`。
- 状态：**原型**。实验环境和开发板上的三层测试全部通过（见下文）。还没上过真实的 31.1。

## 哪台设备用哪个包

| 设备 | CPU | OpenWrt target | 包架构 | 编译 |
|---|---|---|---|---|
| x86-64 软路由 / 虚拟机 | 任何 64 位 x86 | `x86/64` | `x86_64` | `./build.sh x86_64` |
| MT7986A | 4× Cortex-A53 | `mediatek/filogic` | `aarch64_cortex-a53` | `./build.sh aarch64` |
| MT7988DV | Cortex-A73 | `mediatek/filogic` | `aarch64_cortex-a53` | `./build.sh aarch64` |
| i.MX6 车机（不是 OpenWrt） | Cortex-A9 | 无 | 不打包 | `./build.sh arm`，见 `android/README-car.md` |

不确定时在路由器上看 `. /etc/openwrt_release; echo $DISTRIB_ARCH`，要和包名里的架构一致。

| 系统版本 | 格式 | tsrsd | LuCI 界面 |
|---|---|---|---|
| 25.12（官方 OpenWrt、ImmortalWrt） | apk | `dist/tsrsd-版本-架构.apk` | `dist/luci-app-tsrsd-版本-noarch.apk` |
| 24.10（例如 MT798X-6.6-24.10） | ipk | `dist/24.10/tsrsd_版本_架构.ipk` | `dist/24.10/luci-app-tsrsd_版本_all.ipk` |

`dist/` 是打包脚本的输出目录，不在 git 里（0.1.0-r12 起），包要自己编译打包，见“构建”。

- MT7988 是 Cortex-A73，但 OpenWrt 把整个 filogic 都按 `cortex-a53` 编译，两者都是 ARMv8.0 指令集。程序里更新的指令（LSE 原子操作、SHA3）运行时检测到才用；A53 的勘误修正在 A73 上没有副作用。
- x86-64 版不要求 AVX：加密部分运行时检测，在模拟的 Core 2（没有 AES-NI 和 AVX）上也能正常登录和传输。

## 目录

| 路径 | 内容 |
|---|---|
| `patches/` | 对 tailscale-rs 和 kameo 的补丁 |
| `build.sh` | 从零拉源码、打补丁、交叉编译出静态 musl 程序，放到 `openwrt/tsrsd/prebuilt/`（不在 git 里），程序里记下它属于哪个版本（`tsrsd --version`） |
| `pack-luci-apk.sh`、`pack-luci-ipk.sh` | 打 `luci-app-tsrsd`（所有架构通用），分别是 25.12 的 apk 和 24.10 的 ipk。可以传一个 key 文件作为参数，打出输入框预填 key 的测试版，文件名带 `TESTKEY`，不要外传 |
| `openwrt/luci-app-tsrsd/` | LuCI 界面，位置在"服务 → Tailscale (tsrsd)"，分三页：<br>• 概览：连接状态、节点名和 tailnet、地址、密钥过期时间、最近的错误；登录（auth key 或浏览器登录链接）；发布的子网是否已批准、收到的对端子网；启动、停止、重启；"换账号 / 重新登录…"<br>• 设置：基本 / 网络和直连 / 高级，没有登录相关的项<br>• 日志：最近 100–3000 行，可只看当前进程，自动刷新 |
| `pack-apk.sh`、`pack-ipk.sh` | 不经过 OpenWrt 编译系统，直接打出 25.12 的 apk（要用 docker；未签名，安装时加 `--allow-untrusted`）和 24.10 的 ipk（只要 tar、gzip）。包里放什么、安装脚本是什么，都在 `pack-common.sh`，两种格式共用 |
| `openwrt/tsrsd/` | OpenWrt/ImmortalWrt 包：Makefile、procd init 脚本、UCI 配置、用于建立 fw4 区域的 uci-defaults |
| `dist/` | 打包脚本的输出（不在 git 里）。r12 之前仓库里放过 r1–r4 的旧包，要的话在 git 历史里 |
| `lab/` | 实验环境（netns 加 Headscale）和测试脚本；`lab/passwall2/` 是和 PassWall2 共存的测试；`lab/owrt-pkg.sh` 在真的 ImmortalWrt x86-64 系统里装、升级、卸载这几个包；`lab/peer-churn.sh` 测运行中节点加入、删除、换 key、同一个 key 换节点 ID，以及本机 /32 和对端子网 |
| `android/` | 车机（GS5，Android 4.4.2，i.MX6）用的启停脚本 `tsrsd-car.sh` 和接入说明 `README-car.md` |

## 补丁分组

一共 9 个，按用途合并（括号里是合并前的编号）：

| 目录 | 补丁 | 内容 |
|---|---|---|
| `patches/common/`<br>两边共用 | 0001 | 数据面：对已关闭的通道丢包，不再 panic。来自上游贡献者，上游修了就删 |
| | 0002 | tsrsd 本体：内核 TUN、子网路由、策略路由和 fwmark、多线程，以及让它能长期跑的上游修复（0002–0004、0007、0008） |
| | 0003 | P2P 直连：空闲保活、路径探测修复、固定 UDP 端口、接收出错不停、换网后重新 STUN（0005、0010–0012，和 0006 里的探测修复） |
| | 0004 | 登录和状态：状态文件、一次性 key 文件、注册标记、`disconnected`、停止时清理（0013–0016） |
| | 0005 | 会话加密改用 aws-lc，armv7 和 aarch64 都有 NEON 实现（移植自上游 #560；基线升到 0.8.0 以后就删） |
| | 0006 | WireGuard 节点表兜底（r12）：每次节点更新都让 WireGuard 和完整的节点列表对齐；同一个节点 key 换了节点 ID 时不再 panic，也不再丢 key。上游修了就删 |
| `patches/router/`<br>只给 6.x 内核、内存小的路由器 | 0001 | 收发队列上限：`--queue-limit KB`，每个队列默认 1024，0 = 不限 |
| | 0002 | 与 PassWall2 共存：`--tcp-fwmark`、`--passwall2`、FakeDNS 假地址、共用 UDP 端口（0017–0019） |
| `patches/car/`<br>只给 i.MX6 车机（Android 4.4、内核 3.0） | 0001 | 内置 DNS、`getprop`、`/dev/tun`、busybox `ip`、`throw` 路由降级，带 `--dns`、`--ip-cmd`、`--resolve`（0006） |

想单独撤掉其中某一处时，合并前的一个个补丁在 git 历史里：`git log -- patches/common` 找到"补丁合并成 8 个"那次提交，看它的上一个提交。

`./build.sh aarch64` 和 `./build.sh x86_64` 用 common + router（`opt-level=z`），`./build.sh arm` 用 common + car（`opt-level=3`）。
router 和 car 都直接接在 common 后面，不能叠在一起用。改了补丁后，`build.sh` 会拒绝复用旧源码树，把 `$WORK/router` 或 `$WORK/car` 移走再编。

## 构建

```sh
./build.sh x86_64 aarch64          # 输出 openwrt/tsrsd/prebuilt/tsrsd-x86_64（约 10.8 MB）和 tsrsd-aarch64（约 8.5 MB）

./pack-apk.sh x86_64               # 25.12：dist/tsrsd-…-x86_64.apk
./pack-apk.sh aarch64              # 25.12：dist/tsrsd-…-aarch64_cortex-a53.apk
./pack-luci-apk.sh                 # 25.12：LuCI

./pack-ipk.sh x86_64               # 24.10：dist/24.10/tsrsd_…_x86_64.ipk
./pack-ipk.sh aarch64              # 24.10：dist/24.10/tsrsd_…_aarch64_cortex-a53.ipk
./pack-luci-ipk.sh                 # 24.10：LuCI
```

- 依赖：rustup/cargo、zig（编译 aws-lc 的 C 代码）、clang 和 ld.lld（链接器）。
- 必须用 lld 链接：它会执行 rustc 为 aarch64 传入的 `--fix-cortex-a53-843419`（Cortex-A53 勘误修正）。zig 的链接器不支持这个参数。
- 编译配置：`opt-level=z`（arm 为 3）、`lto`、`codegen-units=1`、`panic=unwind`。用 `unwind` 而不用 `abort`，是为了让单个 actor 的 panic 由框架接住并重启，而不是让整个进程退出；代价是压缩后多约 0.5 MB。
- 放进固件编译：先跑 `build.sh`，把 `openwrt/tsrsd/`（连同 `prebuilt/`）放到 `package/` 下，在 menuconfig 里选 Network → VPN → tsrsd。24.10 和 25.12 的源码树都可以，target 选 `x86/64` 或任何 aarch64；kmod-tun 和 ip-full 会自动选上。LuCI 那个目录放到 `feeds/luci/applications/`。
- 版本对不上就不打包（0.1.0-r12 起）：`build.sh` 从 `openwrt/tsrsd/Makefile` 读出版本（例如 `0.1.0-r12`），写进程序（`tsrsd --version`）。`pack-*.sh` 和固件编译时的 Makefile 都检查 `prebuilt/` 里的程序是不是这个版本，不是就报错停下。所以改了 `PKG_RELEASE` 要重新跑 `build.sh`。
- 包里没有 32 位 arm：`prebuilt/tsrsd-arm` 是给车机编译的，需要带 NEON 的 Cortex-A9，也不认识 init 脚本传的参数。

## 在路由器上使用

```sh
# 25.12（kmod-tun 和 ip-full 从软件源自动装，所以先 update）
apk update && apk add --allow-untrusted ./tsrsd-*-x86_64.apk ./luci-app-tsrsd-*-noarch.apk
# 24.10
opkg update && opkg install ./tsrsd_*_aarch64_cortex-a53.ipk ./luci-app-tsrsd_*_all.ipk

uci add_list tsrsd.main.advertise_routes='192.168.31.0/24'
uci commit tsrsd && /etc/init.d/firewall restart
/usr/libexec/tsrsd-login key tskey-...             # 或 tsrsd-login browser，然后在 LuCI 概览页打开登录链接
logread -e tsrsd
```

- 升级：装新版的包就行，命令和第一次一样，配置、节点身份、地址和防火墙区域都不变，tsrsd 会自动换成新程序（隧道断几秒）。改过的 `/etc/config/tsrsd` 保留，新版的默认配置放在旁边（25.12 叫 `tsrsd.apk-new`，24.10 叫 `tsrsd-opkg`），可以不管。
- 刷固件（sysupgrade 保留配置）：`/etc/config/tsrsd` 和 `/etc/tsrsd/` 会保留。包本身要重新装，除非编进了固件。用 `pack-apk.sh` 打的旧 apk（31.1 上的 r3 也是）漏了后一项，刷固件会丢掉节点身份：先升到 r11 再刷，或者把 `/etc/tsrsd/` 写进 `/etc/sysupgrade.conf`。
- 登录不再写在 UCI 里：`tsrsd-login` 把 key 写到 `/var/run/tsrsd/authkey`，tsrsd 用完（登录成功或被拒绝）就删掉。旧配置里的 `auth_key` / `login_mode` 会在下次开机或启动服务时（没启用也会）自动迁移并从配置中删除。
- `tsrsd-login --new browser|key KEY`：把当前节点身份改名备份（`state.json.bak-时间`），注册成新节点（换账号）。当前身份如果从没登录成功过，直接丢掉不备份。
- `tsrsd-login restore`：回到最近一次 `--new` 备份的旧节点（key 输错、浏览器没登录完时用）。当前身份已登录的话会先备份，等于互换。
- tsrsd 在状态文件旁边维护 `state.json.registered`：没登录完是 `pending`，登录后是节点名、tailnet 和地址（0.1.0-r8 起）。LuCI 靠它判断停止时要不要显示登录卡片；没有这个文件（旧版留下的）就按状态文件是否为空判断。
- tsrsd 把状态写在 `/var/run/tsrsd/status.json`（`--status-file`），LuCI 从这里读；key 被拒绝时 tsrsd 不再退出重启，而是停在 `key_rejected` 状态，原因一直显示在概览页。状态文件每 30 秒至少重写一次（`updated`），LuCI 超过 90 秒没看到更新就提示 tsrsd 可能卡住。登录后控制服务器 150 秒没有任何回应（正常约每分钟一次保活），状态变成 `disconnected`，恢复后自动回到 `running`。

- 安装时 uci-defaults 会新建 fw4 区域 `tailscale`（设备 `tsrs0`，input/forward 均 ACCEPT，打开 mtu_fix），以及 lan↔tailscale 的转发。tsrsd 自己不改防火墙。
- 默认 TUN 设备名是 `tsrs0`，可以和现有的 Go tailscaled（`tailscale0`）同时存在，方便平滑迁移。
- 路由：tailnet 网段和对端子网写在表 52。策略规则和 tailscaled 一致：
  - `5210 fwmark 0x80000 → main`
  - `5230 main suppress_prefixlength 0`
  - `5250 fwmark unreachable`
  - `5270 → 52`

  tsrsd 自己的底层 socket（连控制服务器、DERP、STUN/disco、WireGuard）都打上 `SO_MARK 0x80000`，所以不会被路由回隧道。
- （仅车机版）内核不支持 `suppress_prefixlength`（低于 3.12，例如车机）或者用的是 busybox `ip` 时，会自动降级：在表 52 里给本地网段加 `throw` 路由，fwmark 防回环照常生效。带标记的包遇到"不可达"时，改用"表 53 里放一条 `unreachable default`"实现，不用 `unreachable` 规则动作，因为 busybox 不支持。
- `--table main`：不加任何策略规则，路由直接写进主表。没有 fwmark 防护，不要同时开 accept-routes。一般用不上，默认的降级方案就够了。
- 其他参数：
  - `--no-keepalive`：关闭对子网路由器对端的空闲保活。
  - `--dns`（仅车机版）：指定 DNS 服务器。没有 `/etc/resolv.conf` 时会自动读安卓的 `getprop`。
  - `--resolve HOST`（仅车机版）：测试域名解析。
  - `--ip-cmd`（仅车机版）：指定用哪个 `ip` 程序。
  - `--fwmark`：自定义 socket 标记值。程序默认 `0x80000`，OpenWrt 包的 init 传 `0x800ff`（见下面"与 PassWall2 共存"）。
  - `--tcp-fwmark`（仅路由器版）：控制服务器和 DERP 的 TCP 连接单独用另一个标记。
  - `--passwall2`（仅路由器版）：把对端宣告的公网网段加进 PassWall2 的直连集合。
  - `--queue-limit KB`（仅路由器版）：每个收发队列的内存上限，默认 1024，0 = 不限。
  - `--port`：直连 UDP 端口，IPv4 和 IPv6 共用（IPv6 socket 设了 `IPV6_V6ONLY`），默认 41641，与 tailscaled 相同；0 表示随机，端口被占用时自动改用随机端口。
- 直连端口放行（0.1.0-r5 起）：UCI `port`（默认 `41641`）和 `open_port`（默认 `1`）。启用时 init 脚本写 `/usr/share/nftables.d/chain-pre/input_wan/90-tsrsd-port.nft`，在 wan 区域放行这个 UDP 端口（IPv4 和 IPv6），内容变了才重载防火墙；关闭 tsrsd、关掉 `open_port` 或端口设为 0 时删除。IPv6 没有 NAT，不放行的话对端主动发来的 disco 会被 wan 的 input 策略丢掉。
- STUN 只用控制服务器下发的 DERP 列表（0.1.0-r4 的小米 STUN 补丁已撤掉，避免和 DERP 看到的映射不一致）。除了每 20 秒一次，本机地址或默认路由接口变化（例如 PPPoE 重拨）后约 2 秒也会重新 STUN。

## 与 PassWall2 共存（0.1.0-r9 起）

PassWall2 的"路由器本机代理"（默认开）会接管 tsrsd 自己的连接：STUN 拿到的是代理服务器的映射，打洞从代理服务器出去，"直连"其实绕了一圈代理；PassWall2 重启时隧道还会断一阵。UDP 总是走 TPROXY，所以 TCP 用 Redirect 模式一样中招。

| 冲突 | r9 的处理 |
|---|---|
| STUN、打洞、直连 UDP 被代理；PassWall2 重启时已有连接的标记被清掉 | 标记改成 `0x800ff`：低 8 位 `ff` 是 PassWall2 给自己内核留的绕过标记，`0xff0000` 部分照旧命中 tsrsd 的策略规则 |
| 控制服务器、DERP 的 TCP | LuCI"设置 → 与 PassWall2 共存"里选：直连（默认），或跟随 PassWall2（标记 `0x80000`）。UCI `control_via`=`direct`/`proxy` |
| FakeDNS 给出 198.18.x.x / 2001:2::/48 假地址 | 连假地址时去掉绕过标记，交给 PassWall2 还原；10 秒连不上就重新解析。STUN 跳过假地址 |
| 局域网设备（例如自己装了 Tailscale 的）经代理访问 `对端:41641` 收不到回包，或 tsrsd 重启后抢不到 41641 | 内核代替对端回包时要绑定 `对端:41641`，和 tsrsd 的 `0.0.0.0:41641` 冲突；现在 tsrsd 的 UDP socket 允许共用端口（`SO_REUSEADDR`） |
| 对端宣告的公网网段被代理 | 自动加进 `psw2_direct` / `psw2_direct6`，PassWall2 重启后最多 30 秒内补回 |
| 跨 tailnet 的 DNS 查询被"DNS 重定向"截走 | `/etc/nftables.d/90-tsrsd-dns.nft`，UCI `tailnet_dns`（默认 `1`）。发给本路由器的查询不变 |

只能在 PassWall2 里解决的：

- 远端设备拿这台路由器当 DNS，而 PassWall2 开了 FakeDNS：它会拿到假地址，用不了。关掉 FakeDNS，或者别让远端设备用这台路由器的 DNS。
- "直连"档加 FakeDNS：按域名连控制服务器仍然经过代理。要完全直连，在分流规则里把 `tailscale.com`（自建则是它的域名）设成直连。自建 DERP 如果只有域名没有 IPv4，也必须这样做，否则没有 STUN。
- 局域网里自己装了 Tailscale 的设备：它们的打洞仍被代理。在"访问控制"里给这台设备加一条，"UDP不转发端口"选"所有"。
- 改过 PassWall2 的"直连 IP 列表"：要保留 `100.64.0.0/10`、各私网网段和 `fc00::/7`。

要求 PassWall2 2026-09-09 以后的版本（从那时起按 `mark & 0xff` 判断绕过，更早的只认完整的 `0xff`）。

测试（`lab/passwall2/`，用 PassWall2 7d543f5 自己的 `nftables.sh` 生成规则，xray 26.3.27、sing-box 1.14.12，对端是 Go tailscaled）：两个内核 × TPROXY/Redirect × 开关两档 × FakeDNS 开关，16 种组合全部通过；补丁合并后的 r10 重跑过，结果一样。没测到的：IPv6（测试机内核关了 IPv6，只核对过规则）、iptables 版规则、真实路由器。

```sh
cd lab/passwall2            # 需要 root；BIN 目录放 xray、sing-box、headscale、tailscale、tailscaled
./matrix.sh /tmp/out /path/to/tsrsd "direct xray tproxy 0" "proxy sing-box redirect 1"
./check.py /tmp/out
```

## 31.1 已切换到 tsrsd（2026-12-06）

- 包：`tsrsd` 0.1.0-r2 和 `luci-app-tsrsd` 0.1.0-r2；Go 版 tailscale 已停止并关闭开机自启。
- 新节点 100.74.137.104，发布 `192.168.31.0/24`。与 .222 之间通过公网 IPv6 直连。tsrsd 的 RSS 约 7.7 MB，系统可用内存从约 29 MB 涨到 135 MB。
- 回滚：在 LuCI 取消勾选"启用"，然后启动 tailscale 并打开它的开机自启。切换前的备份在 `/root/tsrsd-switch-backup-*`。
- 链接登录在开发板容器里完整验证过：切换登录方式后 key 输入框隐藏、UCI 里的 key 被清除；点"重新登录"后出现注册链接，批准后自动连上并分到新地址。

## 测试结果（2026-12-06）

### 实验环境：`lab/setup.sh`、`run-sites.sh`、`test-l3.sh`、`test-resilience.sh`

拓扑：
- Headscale 0.29.8（带内置 DERP 和 STUN）跑在本机。
- site B：Go tailscaled，有公网地址，相当于 .222，LAN 10.216.0.0/21。
- site A：tsrsd，在 NAT 后面，相当于 31.1，LAN 10.31.0.0/24。
- phone：Go tailscaled，在另一个 NAT 后面，开 accept-routes。

`test-l3.sh`：**18/18 通过**：
- 两边 LAN 互通（ping 和 TCP 双向），不做 SNAT（对端看到的是原始源地址）。
- 从 tailnet 通过 TCP 访问路由器本身；IPv6 tailnet 地址。
- phone 能访问两边的子网。
- 1280 MTU 下 PMTUD 正常。
- 空闲时隧道没有回环流量。

另外单独验证过：
- 从状态文件重启（不用 auth key，IP 不变）。
- 对端路由动态增删。

`test-resilience.sh`：
- Headscale（控制服务器加 DERP）宕机期间，已建立的直连不中断（10/10）；重启后 14 秒恢复。
- 断网 60 秒后，约 50 秒恢复。
- 断网 5 分钟后，约 52 秒恢复。

路径：
- site A ↔ site B：穿过 NAT 直连。
- site A ↔ phone（两边都在 Linux masquerade 后面）：走 DERP 中继。同一位置换成 Go tailscaled 也一样走中继，说明这是这种 NAT 的特性，不是 tsrsd 的问题。

### 开发板（Orange Pi 5，RK3588，Debian）

- arm64 静态程序直接跑，作为子网路由器（10.32.0.0/24）连入实验环境：
  - 经 DERP 的 iperf3 约 40 Mbit/s，受两段真实链路限制。
  - 内存：空闲约 9 MB RSS，满载约 23 MB。

### ImmortalWrt 25.12.1 aarch64 容器（在开发板上，`lab/owrt-test.sh`，有 procd、fw4、netifd）：**18/18 通过**

- apk 安装成功，uci-defaults 建好 fw4 区域，fw4 规则里有 tsrs0，开机自启。
- 进程由 procd 管理；logread 里能看到登录成功，日志里没有 ANSI 颜色码。
- 容器 LAN 与实验环境两个 LAN 都互通。
- `kill -9` 后 procd 自动拉起，流量恢复。
- `stop` 后 tsrs0 和策略规则都清理干净。
- 清空 auth key 后重启，tailnet IP 不变。
- `uci reload` 能让新的 advertise_routes 生效。
- 内存：**RSS 7.2 MB，其中匿名内存 1.2 MB**。

### x86-64 和两代打包（2026-12-29，`lab/owrt-pkg.sh`，r11 / LuCI r8）

在 ImmortalWrt 24.10.7（opkg）和 25.12.2（apk）的 x86-64 rootfs 容器里，连实验环境的 Headscale 和 Go tailscaled 对端：

- 全新安装、从 r3 升级、同样参数的两个版本之间升级、卸载再装：两个系列全部通过。升级后 tailnet 地址、配置、fw4 区域不变，运行的是新程序。
- LAN 双向访问对端局域网、直连、wan 端口放行、`tsrsd-login --new` / `restore`、procd 拉起、`sysupgrade -l` 列出节点身份。
- LuCI 三页用路由器自己的 LuCI JS 渲染，没有报错；启动、停止按钮有效。
- 修了一处：25.12 的 apk 升级时不停服务，参数没变的话旧进程会一直跑，LuCI 还显示"未运行"。现在升级后自动重启。
- RSS 约 9.8 MB，其中匿名内存 1.7 MB。
- `lab/passwall2` 的 16 种组合用 x86-64 版重跑，全部通过。
- aarch64 版在 qemu 用户态模拟的 Cortex-A53 / A72 上能登录、直连、传输（qemu 没有 A73 型号；模拟时要关掉 `--fwmark`）。

rootfs 里的 kmod-tun 和 ip-full 是替身（容器用宿主机内核）。没测：官方 OpenWrt 25.12.7 的镜像（只对照过源码：functions.sh、rc.common、procd.sh 与测试用的相同，firewall4、procd、apk、nftables 与 ImmortalWrt 25.12 分支同版本）、真实的 MT7986A / MT7988DV、IPv6、完整的固件编译（两棵 25.12 和一棵 24.10 源码树里跑过 `make defconfig`，x86/64 和 filogic 都能选上包和依赖）。

```sh
OUT=/tmp/new ./pack-ipk.sh x86_64; OUT=/tmp/new ./pack-luci-ipk.sh
BIN=/目录 lab/owrt-pkg.sh 24.10.7 /tmp/new/24.10         # BIN 里要有 headscale、tailscale、tailscaled
```

### 节点变动和 /32（2027-01-01，`lab/peer-churn.sh`，r12 / LuCI r9）

rA 跑 tsrsd，本机有 `10.216.0.254/32`（像 x86 软路由上的 `192.168.1.254/32`）和真正的本地子网 `10.60.0.0/24`；对端是 Go tailscaled 的 rB（`10.216.0.0/21`）、rC，和第二个 tsrsd rD（和 rC 同一个局域网 `10.50.0.0/24`）。Headscale 0.29.9，Go tailscaled 1.106.8。

| 情况 | r11 | r12 |
|---|---|---|
| 启动：对端 `10.216.0.0/21` 和本机 /32 | 整条跳过，lanA 到 lanB 不通 | 装上，双向通 |
| 真正的本地 /24 被对端发布 | 跳过 | 跳过，状态文件里有原因 |
| 1. 运行中加入新节点 | 通 | 通 |
| 2. 同一子网再来一个路由器 | 通 | 通 |
| 3. 删掉旧节点，同一子网改走另一台 | 通 | 通 |
| 4. 对端重新登录换 node key | 通 | 通 |
| 5. 节点删掉后带着同一个 key、以新 ID 回来 | 通 | 通 |
| 6. 同 5，但 rA 当时连不上控制服务器，重连后收到完整节点列表 | 数据面 panic（`nodekey collision`）停掉，tsrsd 进程还在，和对端不通 | 通；回来的那个节点发往 rA 的方向断约 45 秒，见“已知限制” |

- 两个版本都没复现 `no peer id stored`。r12 全程没有出现需要兜底修正的情况（日志里没有 `out of step`）。
- r12 用 debug 版和 build.sh 编出的正式版各跑了一遍，结果一样。
- ts_tunnel 新加的两个测试（同一个 key 换到新 ID、换 key 撞上别的 ID 的 key）在上游代码上失败，打补丁后通过；整个 workspace 的单元测试：路由器版 738 个、车机版 734 个，全部通过。
- 打包：ImmortalWrt 25.12.2 从 r11 升级到 r12 43/43，24.10.7 全新安装 33/33（`lab/owrt-pkg.sh`）。官方 OpenWrt 25.12.7 x86-64 SDK 里编 `package/tsrsd`：没有程序、放 r11 的程序都停在 Makefile 的检查，放 r12 的编出 `tsrsd-0.1.0-r12.apk`。
- 没测：真实路由器、IPv6（测试机内核没有 IPv6）、车机（arm 版没编）、完整的固件编译。

```sh
BIN=/目录 lab/peer-churn.sh /path/to/tsrsd             # BIN 里要有 headscale、tailscale、tailscaled
```

### 真实 tailnet（官方控制服务器，开发板上的隔离网络命名空间，2026-12-06）

- 两种登录方式都通过：用 auth key（临时节点），以及用登录链接（`login.tailscale.com/a/...`）。从状态文件重启后不需要重新登录。
- 子网路由两个方向都通过：访问 31.1、.222 的局域网；从 tailnet 访问 tsrsd 发布的 10.32.1.0/24（需要在控制台批准）。
- 直连：
  - 与 31.1 走局域网直连，约 2 ms。
  - 与 .222 穿过 31.1 那边的运营商 NAT 直连，约 26 ms。
- 吞吐与 31.1 上的 Go tailscale 持平（46.4 对比 45.0 Mbit/s，受上行带宽限制）。
- **空闲保活**：路由器之间默认开启。空闲 240 秒后的首包：
  - 开启保活：31.1 是 70 ms 后立即降到 1.3 ms；.222 是 62 ms 后立即降到 28 ms。首包多出的约一个往返时间是 WireGuard 会话重新握手。
  - 不开保活：31.1 是 352 ms；.222 是 1.2 秒，之后还要好几个包才恢复。
- armv7 版：用车机原样的 busybox `ip` 在开发板上原生运行，登录、路由、双向访问都正常，RSS 约 9 MB。详见 `android/README-car.md`。

## 原型期间发现并修复的问题

1. **kameo 0.21.1**：`forward`/`try_forward` 在目标邮箱满了或 actor 已停止时，会把类型 downcast 错，然后 `unwrap()` 直接 panic（`error.rs:305`）。在开发板和实验环境里都导致过进程崩溃；已加回归测试 `crates/ts_runtime/tests/kameo_forward.rs`。
2. **控制服务器连不上时**，ControlRunner 的 `on_start` 直接失败，5 次重启额度在 1 毫秒内耗尽，之后 runtime 永久失去控制连接。已改为带退避的重试。
3. **DERP**：
   - 连接失败后 runner 不再重连（参考 linyiru/tailscale-rs@9922d68，#439）。
   - 一个服务器都连不上时，`connect().unwrap()` 会 panic。
   - TLS 拨号出错也会 panic。
4. **netmon**：几个初始 netlink dump 并发跑在同一个 socket 上，触发 `EBUSY`（#485，已在 x86_64 上复现）。改为依次执行。
5. **STUN** 返回的地址是 IPv4 映射成的 IPv6 形式（`::ffff:a.b.c.d`），已改为规范的 IPv4。
7. **路径探测**：
   - 每轮探测结束只在"从无到有"时发布最佳路径，导致直连失效后不会回落到 DERP。
   - 刚恢复流量的那一轮，把"空闲期间没有探测结果"误当成"路径已断"，造成约 1 秒的延迟尖峰。
   - 第一轮探测要等 5 秒才发布结果，现在收到第一个 pong 就立即发布。
6. **路由回环**：发往对端端点的 disco/WireGuard 包，如果目标地址落在已接收的子网路由里，会被路由回 TUN，形成约 9000 包/秒的放大。已改成和 tailscaled 一样的 fwmark 绕行方案。

## 已知限制和后续

待办和已知问题见 [TODO.md](TODO.md)。

- 不支持：MagicDNS、出口节点、Tailscale SSH、Taildrop、自动换 key（这个节点要在控制台关掉 key 过期）、端口映射（UPnP/NAT-PMP/PCP）、netcheck（多区域 STUN 判断硬 NAT）。
- 卸载包不会删除 init 脚本生成的 SNAT、DNS 和直连端口规则文件，卸载前先在 LuCI 关闭"启用"，或手动删掉这几个文件再重载防火墙。
- 包过滤没有连接状态跟踪：回程流量也需要 ACL 放行（31.1 本来就是 `NoStatefulFiltering=true`）。
- 断网后恢复约 50 秒，Go 一般 10 到 20 秒。空闲保活已经解决了"空闲后首包慢"，但断网后重新探测的节奏还可以继续优化。
- armv7 的 Rust 代码仍不用 NEON，但隧道数据的加解密已换成 aws-lc，运行时检测到 NEON 就启用；Cortex-A9 上的实际提速还没测。
- 车机上还没实际跑过（见 `android/README-car.md` 末尾的待验证项）。
- 删掉的节点带着同一个 node key 回来、而这台 tsrsd 当时连不上控制服务器时（`lab/peer-churn.sh` 第 6 种），那个节点发给这台的方向会断约 45 秒：它在旧节点 ID 上建的会话随旧 ID 一起删了，要等它重新握手。r11 在这种情况下数据面直接 panic，要重启 tsrsd。
- 满载 RSS 约 23 MB 是加队列上限之前测的；路由器版现在有 `--queue-limit`，满载内存还没重新测。车机版的队列仍然没有上限。
- apk 未签名；正式使用应放进你自己的固件编译，或者用你的 key 签名。
- 上游 tailscale-rs 每月都有不兼容变更，而且目前不接收外部 PR，这些补丁需要自己维护。
