# All roles retain the management address. Only gateways serve LAN clients.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  gateway = config.atomixos.role == "gateway";
  lanDefaults = builtins.fromJSON (builtins.readFile ../defaults/lan.json);
  gatewayHosts = builtins.concatStringsSep " " (
    [ lanDefaults.gateway_ip ] ++ lanDefaults.gateway_aliases
  );
  ntpServers = builtins.concatStringsSep "\n" (
    map (server: "server ${server} iburst") lanDefaults.ntp_servers
  );
  bootstrapTransport = lib.attrByPath [
    "atomixos"
    "provisioning"
    "bootstrapTransport"
  ] "network" config;
  lanGatewayApply = pkgs.runCommand "lan-gateway-apply" { } ''
    mkdir -p "$out/bin"
    install -m0755 ${../scripts/lan-gateway-apply.py} "$out/bin/lan-gateway-apply"
  '';
in
{
  config = lib.mkMerge [
    {
      services.chrony = {
        enable = true;
        # Rock64 boards have an RK808 RTC, but chronyd holding /dev/rtc open causes
        # systemd-timedated to log repeated busy warnings. NTP is authoritative for
        # AtomixOS, so do not let chrony track/trim the RTC.
        enableRTCTrimming = false;
        servers = [ ];
        initstepslew.enabled = false;
        extraConfig = ''
          # Step large RTC drift whenever upstream time becomes available.
          makestep 1.0 -1

          # Once synchronized, let the kernel copy the time to the RTC every 11
          # minutes, so a board with a battery-backed RTC boots with the right time.
          # The kernel writes the RTC, so chronyd never holds /dev/rtc open.
          rtcsync

          include /etc/atomixos/chrony-lan.conf
          deny all
          # Gateways can serve local time offline. Client-only systems disable the NTP listener.
          ${if gateway then "local stratum 10" else "port 0"}
        '';
      };

      environment.etc."systemd/network/20-lan.network.d/50-atomixos.conf".text = ''
        [Network]
        Address=${lanDefaults.gateway_cidr}
      '';

      environment.etc."atomixos/chrony-lan.conf".text = ''
        # Managed at runtime by lan-gateway-apply.
        ${ntpServers}
      '';

      environment.etc."atomixos/lan-defaults.json".source = ../defaults/lan.json;

      systemd.services.lan-gateway-apply = {
        description = "Apply provisioned LAN gateway settings";
        after = [ "data.mount" ];
        wants = [ "data.mount" ];
        wantedBy = [ "multi-user.target" ];

        unitConfig = {
          ConditionPathExists = "/data/config/lan-settings.json";
          RequiresMountsFor = [ "/data" ];
        };

        path = [
          pkgs.coreutils
          pkgs.iproute2
          pkgs.python3Minimal
          pkgs.systemd
        ];

        environment = {
          ATOMIXOS_LAN_SERVE_CLIENTS = if gateway then "1" else "0";
          ATOMIXOS_BOOTSTRAP_TRANSPORT = bootstrapTransport;
          ATOMIXOS_WAN_INTERFACE = config.atomixos.network.wanInterface;
          ATOMIXOS_LAN_INTERFACE = config.atomixos.network.lanInterface;
        };
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${lanGatewayApply}/bin/lan-gateway-apply";
        };
      };

      systemd.services.atomixos-bootstrap-rebind = lib.mkIf (bootstrapTransport == "network") {
        description = "Rebind bootstrap API socket to provisioned LAN address";
        after = [
          "atomixos-config-recover.service"
          "lan-gateway-apply.service"
        ];
        wants = [ "lan-gateway-apply.service" ];
        wantedBy = [ "multi-user.target" ];

        unitConfig = {
          ConditionPathExists = [
            "/data/config/config.toml"
            "/data/config/lan-settings.json"
          ];
          RequiresMountsFor = [ "/data" ];
        };

        path = [
          pkgs.coreutils
          pkgs.systemd
        ];

        serviceConfig = {
          Type = "oneshot";
          ExecStart = pkgs.writeShellScript "atomixos-bootstrap-rebind" ''
            gateway_ip="$(${pkgs.jq}/bin/jq -er '.gateway_ip' /data/config/lan-settings.json)"
            case "$gateway_ip" in
              *[!0-9.]*|"" ) exit 1 ;;
            esac
            mkdir -p /run/systemd/system/atomixos-bootstrap.socket.d
            printf '[Socket]\nListenStream=\nListenStream=%s:8080\n' "$gateway_ip" \
              >/run/systemd/system/atomixos-bootstrap.socket.d/50-lan-bind.conf
            systemctl daemon-reload
            systemctl try-restart atomixos-bootstrap.socket >/dev/null 2>&1 || true
          '';
        };
      };
    }
    (lib.mkIf gateway {
      atomixos.verification = {
        services = [ "dnsmasq.service" ];
        lanApplyUnit = "lan-gateway-apply.service";
      };
      environment.etc."atomixos/chrony-lan.conf".text = lib.mkAfter "allow ${lanDefaults.subnet_cidr}\n";

      # ── DHCP server via dnsmasq ──────────────────────────────────────────────────

      # The immutable root cannot provide the mount namespaces used by dnsmasq.
      systemd.services.dnsmasq = {
        serviceConfig = {
          ProtectSystem = lib.mkForce false;
          ProtectHome = lib.mkForce false;
          PrivateTmp = lib.mkForce false;
        };
      };
      systemd.tmpfiles.rules = [ "d /var/lib/dnsmasq 0755 dnsmasq dnsmasq -" ];

      services.dnsmasq = {
        enable = true;
        # We intentionally run dnsmasq as LAN-only DHCP/DNS authority. Avoid the
        # module's default resolv-file flag, which is ignored when no-resolv is set.
        resolveLocalQueries = false;
        settings = {
          # Only listen on LAN interface
          interface = config.atomixos.network.lanInterface;
          bind-dynamic = true; # Wait for the LAN NIC to appear (bind-interfaces fails immediately)
          local-service = true;
          no-resolv = true;

          conf-file = "/etc/dnsmasq.d/atomixos-lan.conf";

          # Logging
          log-dhcp = true;
        };
      };

      environment.etc."dnsmasq.d/atomixos-lan.conf" = {
        text = ''
          dhcp-range=${lanDefaults.dhcp_start},${lanDefaults.dhcp_end},${lanDefaults.netmask},24h
          dhcp-option=3,${lanDefaults.gateway_ip}
          dhcp-option=6,${lanDefaults.gateway_ip}
          dhcp-option=42,${lanDefaults.gateway_ip}
          domain=${lanDefaults.domain}
          expand-hosts
          addn-hosts=/etc/atomixos/dnsmasq-hosts
          local=/${lanDefaults.domain}/
          log-dhcp
        '';
      };

      environment.etc."atomixos/dnsmasq-hosts" = {
        text = ''
          ${gatewayHosts} ${
            builtins.concatStringsSep " " (
              map (alias: "${alias}.${lanDefaults.domain}") lanDefaults.gateway_aliases
            )
          }
        '';
      };
    })
  ];
}
