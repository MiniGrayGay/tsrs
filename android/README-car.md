# tsrsd 车机（GS5，Android 4.4.2 / kernel 3.0.35 / i.MX6）

程序：`../openwrt/tsrsd/prebuilt/tsrsd-arm`，用 `../build.sh arm` 生成（不在 git 里）。

- 格式：ARMv7 EABI5 hard-float，musl 完全静态链接，不加载 `/system/lib` 里的任何库。所以 NDK 的 softfp 调用约定对它没有影响；只要 CPU 支持 VFPv3 就能跑。
- 编译参数：`-C target-cpu=cortex-a9`。
- 大小：约 13 MB（opt-level 3）。

## 在 EngineerMode 里的路径（以 `EngineRuntime.java` 为准）

| 用途 | 路径 |
|---|---|
| assets 释放到应用私有目录（uid 1000） | `/data/data/gaei.engineer/files/bin/tsrsd` |
| 经 smcd 部署到公共目录（`deployPublic`，root:1000，权限 0750，按 SHA-256 判断是否替换） | **`/data/local/bin/tsrsd`** |
| busybox | `/data/local/bin/busybox` |
| `ip`（`busybox --install -s` 建的软链接） | **`/data/local/bin/ip`** |
| 节点状态、key（root，权限 0700） | `/data/local/tsrsd/state.json` |
| 日志 | `/data/local/tmp/tsrsd.log` |

## 接入步骤（替换 OpenVPN）

1. 把 `tsrsd-arm` 改名为 `tsrsd`，连同 `tsrsd-car.sh` 一起放进 `app/src/main/assets/`。
2. `installPrivate()` 里增加 `extractAsset(assets, "tsrsd", dir)`；`deployPublic()` 的 `files` 列表里增加 `{"tsrsd", "tsrsd"}`。
3. 启动和保活参照 `VpnKeep`/`SshKeep` 的写法：`SmcdSocket.system("sh <files>/tsrsd-car.sh start")`。脚本自带守护循环，进程退出后 5 秒自动重启；`status`、`stop` 可以接到界面上。
4. 首次登录二选一：
   - 写入 `/data/local/tsrsd/authkey`，登录成功后删掉这个文件；
   - 不写 key，从日志里找 `login.tailscale.com/a/...` 登录链接，用浏览器登录批准。
5. 可选配置写在 `/data/local/tsrsd/env`，例如：`HOSTNAME=gs5`、`ADVERTISE=192.168.104.0/24`、`DNS=223.5.5.5`。

## 针对车机做的适配

- **TUN**：先试 `/dev/net/tun`，不存在就打开 `/dev/tun`，不再需要 OpenVPN 启动脚本里那种软链接。
- **DNS**：车机没有 `/etc/resolv.conf` 时，自动用 `getprop net.dns1/net.dns2`（PATH 里找不到 getprop 就用 `/system/bin/getprop`），通过内置解析器解析控制服务器和 DERP 的域名；也可以用 `DNS=` 或 `--dns` 指定。诊断命令：`tsrsd --resolve controlplane.tailscale.com`。
- **路由**：
  - tailnet 路由放在表 52，tsrsd 自己的连接打上标记 `0x80000`，带标记的包走主路由表，防止路由回环。
  - 内核 3.0 不支持 `suppress_prefixlength`，会自动降级：在表 52 里给本机所在的每个网段加 `throw` 路由，保证本地流量不进隧道。
  - busybox `ip` 不支持 `unreachable` 规则动作，改用"表 53 里放一条 `unreachable default`"实现同样的效果。
- **系统调用**：getrandom 在 3.0 上没有，Rust 标准库、rand、aws-lc 都会回落到 `/dev/urandom`。
- **socket 标记失败不致命**：没有 `CAP_NET_ADMIN` 时只是失去防回环保护，程序照常运行。但正常情况下应以 root 运行。

## 已验证 / 未验证

已验证（2026-12-06）：
- 在开发板上原生运行 32 位版（真实内核，不经过 qemu），用**车机原样的 busybox 1.38 `ip`**，以内置 DNS 解析器登录官方 tailnet。
- 双向访问 31.1 和 .222 的局域网，从 tailnet 访问它发布的子网，TCP 正常。
- RSS 约 9 MB，其中匿名内存约 1.9 MB。
- 一个吞吐样本 15.9 Mbit/s，进程 CPU 约 25%，属于链路受限。
- `tsrsd-car.sh` 的启动、状态查看、杀掉后自动拉起、停止后清理规则和 TUN 设备。
- 车机 busybox 的 `ip` 逐条命令都在真实内核上测过（`fwmark 值/掩码`、`suppress_prefixlength`、`throw`、`addr replace`、`-o addr show` 都支持）。
- 不支持 `suppress_prefixlength` 时的 throw 路由降级（实验环境 18/18 通过）。

**还没在车上跑过**，下面这些要上车才能确认：
- 内核 3.0.35 上的系统调用兼容性。
- 安卓 4.4 自带的策略路由会不会和表 52 的规则冲突（对照 `ip rule` 的输出看一下）。
- netd 有没有自己的 fwmark。
- Cortex-A9 上的实际吞吐。

建议第一次在车上跑时：
1. 先执行 `tsrsd --resolve controlplane.tailscale.com`；
2. 再用 `RUST_LOG=debug` 前台跑一遍；
3. 保存 `ip rule` 和 `ip route show table 52` 的输出。
