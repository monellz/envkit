# 网络：wan0 是校园网上行，lan0 是网线直连笔记本的应急通道。由 systemd-networkd 管理。
#
# 网卡按 MAC 地址改名为 wan0 / lan0，不用 eth0 / eth1：内核按驱动加载的先后分配 ethN，
# 主线内核下 USB 网卡先出现，拿到 eth0，和 Debian 时期正好相反。两块网卡要互换名字时，
# 目标名字已被对方占用，改名会失败，结果校园网口上配的是直连用的静态地址，认证不上（2026-12-05 迁移时实际发生）。
# 用 ethN 以外的名字就不会撞名
{ ... }:

let
  # 按 MAC 固定网卡名，不依赖内核探测顺序
  wanMac = "e4:5f:01:d9:72:ff"; # 板载网卡（bcmgenet）
  lanMac = "c8:a3:62:0e:e8:5f"; # USB 网卡（cdc_ncm）

  # 校园网 DNS；DHCP 下发的 DNS 一律不用
  campusDns = [ "166.111.8.28" "166.111.8.29" "101.7.8.9" ];
in
{
  networking.useNetworkd = true;
  networking.useDHCP = false;
  networking.nameservers = campusDns;
  services.resolved.enable = false;

  systemd.network = {
    enable = true;

    links = {
      "10-wan0" = {
        matchConfig.PermanentMACAddress = wanMac;
        linkConfig.Name = "wan0";
      };
      "10-lan0" = {
        matchConfig.PermanentMACAddress = lanMac;
        linkConfig.Name = "lan0";
      };
    };

    # Docker 和 sing-box 自己管理的路由和策略规则，networkd 不要清理
    config.networkConfig = {
      ManageForeignRoutes = false;
      ManageForeignRoutingPolicyRules = false;
    };

    networks = {
      # 校园网上行。DHCP 身份标识必须和原系统一致，才能继续拿到固定的
      # 166.111.238.16 / 2402:f000:4:1007:809:ffff:fffc:156f
      "10-wan0" = {
        matchConfig.Name = "wan0";
        linkConfig = {
          RequiredForOnline = "routable";
          RequiredFamilyForOnline = "ipv4";
        };
        networkConfig = {
          DHCP = "yes";
          IPv6AcceptRA = true;
          LinkLocalAddressing = "ipv6";
        };
        dhcpV4Config = {
          ClientIdentifier = "mac";
          # 网络里有一台配置错误的 DHCP 服务器，会下发 192.168.31.0/24 的地址
          DenyList = [ "192.168.31.1" ];
          RouteMetric = 101;
          UseDNS = false;
          UseHostname = false;
        };
        dhcpV6Config = {
          DUIDType = "link-layer-time";
          DUIDRawData = "00:01:30:e0:ba:65:e4:5f:01:d9:72:ff";
          IAID = 31027967;
          UseDNS = false;
        };
        ipv6AcceptRAConfig = {
          UseDNS = false;
          RouteMetric = 101;
        };
      };

      # 网线直连笔记本：只分配地址（192.168.0.51–150），不下发网关和 DNS，
      # 笔记本照常用自己的其他网络上网
      "20-lan0" = {
        matchConfig.Name = "lan0";
        linkConfig.RequiredForOnline = "no";
        networkConfig = {
          DHCP = "no";
          DHCPServer = true;
          IPv6AcceptRA = false;
          LinkLocalAddressing = "ipv6";
          ConfigureWithoutCarrier = true;
        };
        dhcpServerConfig = {
          PoolOffset = 51;
          PoolSize = 100;
          DefaultLeaseTimeSec = "12h";
          MaxLeaseTimeSec = "12h";
          EmitRouter = false;
          EmitDNS = false;
          EmitNTP = false;
          EmitSIP = false;
          EmitPOP3 = false;
          EmitSMTP = false;
          EmitLPR = false;
          EmitTimezone = false;
        };
        addresses = [
          {
            Address = "192.168.0.50/24";
            AddPrefixRoute = false;
          }
        ];
        routes = [
          {
            Destination = "192.168.0.0/24";
            Scope = "link";
            PreferredSource = "192.168.0.50";
          }
        ];
      };
    };
  };

  # 防火墙：只放行 ssh；lan0（直连笔记本）视为可信（tailscale0 见 tailscale.nix）。
  # sing-box 的 auto_redirect 和 Docker 会另外写 nftables 规则，这里不干涉它们
  # 在局域网里用 hub.local 找到本机（mDNS）。Debian 时期是 raspberrypi.local，ssh 主机清单里的 pi-local 用它
  services.avahi = {
    enable = true;
    publish = { enable = true; addresses = true; };
  };

  networking.firewall = {
    enable = true;
    # 反向路径检查用宽松模式：sing-box 的策略路由和 tailscale 都会让回包走和来包不同的网卡，
    # 严格模式会把这些包丢掉
    checkReversePath = "loose";
    allowedTCPPorts = [ 3333 ];
    trustedInterfaces = [ "lan0" ];
  };
}
