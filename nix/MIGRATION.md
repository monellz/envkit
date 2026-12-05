# hub：Debian → NixOS 迁移清单

**状态：2026-12-05 已完成切换，hub 默认启动 NixOS。** 下面没勾的几项是还没验证或还没做的。迁移中遇到的问题见文末「迁移记录」。

hub（树莓派 4）从 SD 卡上的 Debian（docker compose）迁移到本 flake 描述的 NixOS。
可以全程远程完成：NixOS 先用树莓派固件的 tryboot「只试启动一次」，失败时重启就自动回到 Debian。
迁移由 Mac 上的 Claude Code 经 ssh 操作 hub：会话跑在 Mac 上（用 Mac 本机的 sing-box 访问海外），hub 重启、试启动、退回 Debian 都不会中断它。

## 布局

| 位置 | 内容 |
| --- | --- |
| SD 卡启动分区（FAT，`/boot/firmware`） | Debian 的 `config.txt` 不动；新增启动位 `nixos-try/`（待试启动）、`nixos/`（已确认）和 `tryboot.txt`，由 `hub-boot` 管理 |
| SD 卡根分区（ext4） | Debian，原样保留，作为回退系统 |
| 数据盘 btrfs 子卷 `@nixos` | NixOS 的根文件系统 |
| 数据盘 btrfs 顶层 `/mnt/disk` | gitea / vaultwarden / webdav 等数据，两个系统共用 |

## 自动回退

tryboot 只对下一次开机生效，之后任何一次重启都回到 `config.txt`（Debian）。NixOS 试启动期间：

| 失败情况 | 回退方式 |
| --- | --- |
| 内核崩溃 / initrd 找不到根分区 | `panic=10` + `boot.panic_on_fail`：自动重启 |
| 系统卡死 | 硬件看门狗（systemd 喂狗）：自动重启 |
| 起来了但网络 / 认证 / ssh 不通 | 超时未确认自动重启：启动后开始倒计时，到时间还没有登录执行确认命令，就自动重启 |
| 开机时有挂载或服务失败 | 紧急模式已关闭，系统继续开机，由上一行的超时重启兜底 |
| 内核在 initrd 里卡死但没有崩溃 | **无法自动恢复**：看门狗要等系统的 systemd 起来后才开始工作，需要断电重启一次 |
| 固件在加载内核前卡住 | **无法自动恢复**，需要断电重启一次（智能插座或现场） |

## 一、准备（在 Debian 上，不影响线上）

- [x] `nix flake check` 通过；hub 系统构建通过
- [x] agents-hub：本 flake 不包含它，也不为它保留 tailscale 转发规则。迁移后 `https://hub.<tailnet>.ts.net/` 根路径没有内容，其他路径不受影响（已接受）。等它重构后再加入 Nix
- [x] Claude Code：不在 hub 上运行，改在 Mac 上经 ssh 操作 hub
- [x] Mac 上能经 ssh 登录 hub（公网 166.111.238.16:3333 和 tailnet 两条路都试一下）
- [ ] 备份管理密钥 `~/.config/sops/age/keys.txt`（已存 vaultwarden）

## 二、搬状态（在 Debian 上）

- [x] 停止 gitea、vault、webdav 容器（保证 sqlite 一致；不要停 sing-box、auth-thu）
- [x] 数据盘做只读快照：`btrfs subvolume snapshot -r /mnt/disk /mnt/disk/.snapshots/pre-nixos-<日期>`
- [x] 创建子卷 `@nixos`，挂载到临时目录（`/mnt/nixos-root`），安装系统闭包（`nixos-install --system <闭包> --no-bootloader`）。这一步不依赖停服务和快照，已提前做完；配置再改动时重新执行一次即可
- [x] 复制到新根：
  - [x] `/etc/ssh/ssh_host_*`：主机身份（各设备记录的指纹不变）+ sops-nix 解密密钥
  - [x] `/var/lib/tailscale/`：节点身份（hub / 100.66.22.71 / *.ts.net 证书）
  - [x] 飞连登录状态：容器内 `/opt/Corplink/` 下除程序外的文件 → `/var/lib/corplink/opt/`；`/usr/local/etc/corplink/udid` → `/var/lib/corplink/etc/`
  - [ ] sing-box 的 `cache.db`（docker 卷 `my_sing-box-data`）→ `/var/lib/sing-box/`（可选，保留节点选择）。没有拷：从运行中的服务拷出来可能不完整，代价只是节点的手动选择回到默认
  - [x] `~zrx`：`~/.config/sops/age/keys.txt`、`~/.ssh/`（私钥、known_hosts）、`~/dev/envkit`、`~/.claude` 等需要的家目录内容
- [x] `hub-boot install <系统闭包>`：把内核、initrd、设备树、cmdline 写进 SD 启动分区的 `nixos-try/`，并写 `tryboot.txt`

## 三、试启动

- [x] 重启服务器上的 `ssh -R` 常驻转发前先记下它们（重启后要重新建立）
- [x] `sudo reboot '0 tryboot'`（只能从 Debian 发起，见「以后的部署」）
- [x] 在倒计时结束前经公网 ssh（166.111.238.16:3333）或 tailnet 登录，逐项验证（第四节）
- [x] 全部通过后执行 `hub-boot confirm`（取消倒计时）

## 四、验证

- [x] 公网 ssh 3333 可登录；主机指纹没变
- [x] 局域网里 `hub.local` 能解析；把 ssh 主机清单（dotfiles 仓库）里 `pi-local` 的 `raspberrypi.local` 改成 `hub.local`
- [x] 校园网认证：`systemctl status auth-thu` 在线；IP 仍是 166.111.238.16
- [x] tailscale：节点名 hub、地址 100.66.22.71；`tailscale serve status` 各路径都在
- [x] sing-box：`curl -x http://127.0.0.1:9870 https://claude.ai/cdn-cgi/trace` 出口不是 CN；baidu 直连正常
- [x] corplink：`podman ps` 健康；经 1088 访问 git.qcjzai.cn 正常（没有要求重新扫码）
- [x] gitea：网页 `/gitea/`、`git ls-remote git@gitea:...` 正常；仓库、用户都在；版本升级的数据库迁移成功
- [ ] vaultwarden：Bitwarden 客户端能同步
- [ ] webdav：`/dav/` 用新密码能登录，Zotero 同步正常
- [ ] `/sing-box/` 发布的客户端配置能下载（已验证），Mac 的 `sync_sing_box.sh` 正常（未验证）
- [ ] tailnet-gateway-in（100.66.22.71:9870，带认证）可用（端口在监听，没有用账号实际访问过）
- [x] ssh-forward-in（hub 本机 9871）：重新建立服务器的 `ssh -R` 转发后，服务器上经 9870 访问公网正常
- [x] 数据目录属主已改为各服务用户（gitea / vaultwarden / webdav）

## 五、确认切换

- [x] `hub-boot confirm` 会把 `config.txt` 改为启动 NixOS，Debian 的原配置另存为 `config-debian.txt`
- [x] 观察一段时间（重启一次，确认能正常起来）
- [ ] 之后再清理：Debian 上的 docker 镜像和卷、`services/` 下的旧部署文件、git-crypt 加密的旧密钥

## 回滚

- 试启动阶段：任何一次重启都会回到 Debian
- 确认切换之后：把 `config-debian.txt` 恢复为 `config.txt` 并重启
- 回到 Debian 后：
  - gitea 的数据库已被新版本升级，需要从快照恢复 `/mnt/disk/gitea`
  - vaultwarden / webdav 的容器以 root 运行，属主变化不影响；但 NixOS 期间的写入会保留
  - 重新启动 docker 容器：`docker compose up -d --no-deps gitea vault webdav`

## 以后的部署

主线内核不支持在重启时设置固件的 tryboot 标志（树莓派专用内核才支持），所以 NixOS 上不能自己发起试启动，`hub-boot try` 在这里只是普通重启。部署分两种情况。

**只改了系统起来之后的部分**（服务、软件包、网络配置等，内核和 initrd 没变）：

```bash
cd ~/dev/envkit/nix
sudo nixos-rebuild switch --flake .#hub   # 在线切换，同时把新系统写进 nixos-try/
# 检查各服务正常后：
sudo hub-boot promote                     # 设为默认启动
```

`hub-boot promote` 会比较 nixos-try/ 和 nixos/ 的内核、initrd、设备树和内核参数，有任何不同就拒绝执行。
不执行 promote 的话，下次开机启动的仍是 nixos/ 里上一个已确认的系统。

**改了内核或 initrd**（升级 nixpkgs、改 `boot.*` 等）：必须试启动，而试启动只能从 SD 卡上的 Debian 发起。

```bash
sudo nixos-rebuild boot --flake .#hub                          # 新系统写进 nixos-try/
sudo cp /boot/firmware/config-debian.txt /boot/firmware/config.txt && sudo reboot   # 回到 Debian
# 在 Debian 上：
sudo reboot '0 tryboot'                                        # 试启动 nixos-try/；15 分钟内不确认会自动重启回 Debian
# 在试启动的 NixOS 上验证通过后：
sudo hub-boot confirm                                          # config.txt 重新指向 NixOS
```

这条路要重启三次，并且依赖 SD 卡上的 Debian 还能启动。以后可以写一个小的内核模块，让主线内核也能设置 tryboot 标志，就不用再绕 Debian。

在 hub 上构建需要 sing-box 的本机代理端口可用（nix-daemon 的下载走 127.0.0.1:9870）。

## 注意

- hub 上原来的 Claude Code 会话运行在 Debian 上，重启后结束；迁移改由 Mac 上的 Claude Code 进行
- `ssh -R` 常驻转发（tmux `alive`）、agents-hub、各 tmux 会话在重启后都不会自动恢复
- 迁移后到 `qc` 的转发已在 tmux `alive` 里重新建立；到 `qc-950dt` 的没有恢复：hub 上连它时报主机密钥变了，需要人工确认

## 迁移记录（2026-12-05）

第一次试启动暴露了三个问题，都是 Debian 上不存在的差异，修复后第二次试启动一次通过：

| 问题 | 原因 | 修复 |
| --- | --- | --- |
| 校园网认证不上，公网和 tailnet 都不通 | 主线内核下 USB 网卡先出现，拿到 eth0；按 MAC 互换 eth0 / eth1 时目标名字被占用，改名失败，校园网口上配的是直连用的静态地址 | 网卡改名为 wan0 / lan0 |
| 飞连容器循环重启 | 基础镜像默认用 iptables-legacy，NixOS 的内核没有对应模块 | 镜像里把 iptables 指向 nftables 版 |
| 飞连容器上不了网 | sing-box 把容器的出站 TCP 重定向成 podman0 上的入站连接，被主机防火墙丢弃 | 防火墙信任 podman0 |

另外在准备阶段修了这些：

- sing-box 网关缺少 corplink 防回环规则
- gitea 的 `SECRET_KEY` 原值为空，模块会因此启动失败，改为首次启动时生成
- 启动位改用固件文档写明的 `os_prefix` 选择，不再在 `kernel=` / `cmdline=` 里写子目录路径
- 关闭紧急模式、给根分区等待设超时，补上试启动自动回退的两个缺口
- nix-daemon 走本机代理，否则在 hub 上拉不到飞连基础镜像
- tailscale 登录慢时 `tailscale-serve` 会超时失败，加了失败重试

第一次试启动时可以经网线直连用 `hub.local` 登录排查，是因为 USB 网卡上有 IPv6 链路本地地址。
