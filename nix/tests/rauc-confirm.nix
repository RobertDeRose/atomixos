# NixOS test: verify os-verification service confirms a RAUC slot after
# successful health checks.
#
# This test:
# 1. Boots a QEMU VM with RAUC + dnsmasq + chronyd + two network interfaces
# 2. Creates /data/.completed_first_boot so the service condition is met
# 3. Seeds the booted slot as pending in the custom backend
# 4. Starts the os-verification service and verifies it marks the slot good
#
# Exercise missing, empty and malformed required-unit manifests.
# Only imports rauc.nix + hardware-qemu.nix — no podman/cockpit/traefik.
#
# Run:  nix build .#checks.aarch64-linux.rauc-confirm
{
  pkgs,
  hostPkgs ? pkgs,
  raucModule,
  qemuModule,
  ...
}:

let
  nixos-lib = import (pkgs.path + "/nixos/lib") { };
  raucStub = pkgs.writeShellScriptBin "rauc" ''
    set -euo pipefail

    if [ "''${ATOMIXOS_TEST_INVALID_STATUS:-0}" = "1" ] \
      && [ "''${1:-}" = "status" ] \
      && [ "''${2:-}" = "--output-format=json" ]; then
      printf '{invalid json\n'
      exit 0
    fi

    if [ "''${1:-}" = "status" ] && [ "''${2:-}" = "mark-good" ]; then
      echo "mark-good ''${3:-}" >>/tmp/rauc-mark-good.log
      if [ "''${ATOMIXOS_TEST_FAIL_MARK_GOOD:-0}" = "1" ]; then
        exit 1
      fi
    fi

    exec ${pkgs.rauc}/bin/rauc "$@"
  '';
  provision = import ../provision-cli.nix { inherit pkgs; };
  # The os-verification script — same source as modules/os-verification.nix
  verificationScript = pkgs.writeShellScript "os-verification" ''
    export PATH=${provision}/bin:$PATH
    export ATOMIXOS_VERIFY_SERVICES="chronyd.service dnsmasq.service"
    export ATOMIXOS_LAN_APPLY_UNIT=lan-gateway-apply.service
    ${builtins.readFile ../../scripts/os-verification.sh}
  '';
in
nixos-lib.runTest {
  name = "rauc-confirm";

  inherit hostPkgs;

  nodes.gateway =
    { ... }:
    {
      imports = [
        raucModule
        qemuModule
        ./rauc-qemu-config.nix
      ];

      virtualisation = {
        emptyDiskImages = [
          128 # vdb — boot slot A
          128 # vdc — boot slot B
          1024 # vdd — rootfs slot A
          1024 # vde — rootfs slot B
        ];
        memorySize = 1024;
        diskSize = 2048;
      };

      system.stateVersion = "25.11";
      environment.systemPackages = [
        raucStub
        pkgs.jq
      ];
      environment.etc."atomixos/lan-defaults.json".source = ../../defaults/lan.json;

      boot.kernelParams = [ "rauc.slot=boot.0" ];
      atomixos.rauc.statusFile = "/tmp/rauc.status";

      # ── Network: eth1 dummy created at test time ──
      # eth0 is provided by the NixOS test VLAN (gets DHCP automatically).
      # eth1 is created as a dummy in the test script with the static LAN IP.
      # This avoids race conditions between netdev creation and dnsmasq startup.

      # ── dnsmasq ──
      # The os-verification script checks `systemctl is-active dnsmasq.service`.
      # Bind to loopback so it starts reliably. eth1 is created later in test.
      services.dnsmasq = {
        enable = true;
        resolveLocalQueries = false;
        settings = {
          listen-address = "127.0.0.1";
          bind-interfaces = true;
          no-resolv = true;
          no-dhcp-interface = "lo";
        };
      };

      # ── Chrony ──
      # The os-verification script checks `systemctl is-active chronyd.service`.
      services.chrony = {
        enable = true;
        enableRTCTrimming = false;
        extraConfig = ''
          local stratum 10
        '';
      };

      # ── os-verification service ──
      # Start manually after the test creates the LAN interface and RAUC state.
      systemd.services.os-verification = {
        # QEMU keeps kernel names; production boards use wan/lan.
        environment = {
          ATOMIXOS_WAN_INTERFACE = "eth0";
          ATOMIXOS_LAN_INTERFACE = "eth1";
        };
        description = "OS update verification - local health check";
        after = [
          "multi-user.target"
          "network-online.target"
          "dnsmasq.service"
          "chronyd.service"
          "rauc.service"
        ];
        wants = [
          "network-online.target"
          "rauc.service"
        ];
        # Do NOT add wantedBy — we start it manually in the test script
        # so we can set up preconditions first.

        unitConfig.ConditionPathExists = "/data/.completed_first_boot";
        path = [
          raucStub
          pkgs.jq
          pkgs.systemd
          pkgs.iproute2
          pkgs.coreutils
          pkgs.gnugrep
        ];

        serviceConfig = {
          Type = "oneshot";
          ExecStart = verificationScript;
          Environment = [
            "ATOMIXOS_VERIFICATION_SUSTAIN_DURATION=1"
            "ATOMIXOS_VERIFICATION_CHECK_INTERVAL=1"
          ];
          RemainAfterExit = true;
          TimeoutStartSec = 600;
        };
      };

      # ── /data tmpfs ──
      # The real device has /data on f2fs. For the test, a tmpfs suffices.
      systemd.tmpfiles.rules = [
        "d /data 0755 root root -"
      ];
    };

  testScript = ''
    gateway.start()
    gateway.wait_for_unit("multi-user.target")
    gateway.wait_for_unit("rauc.service")

    # ── Preconditions ──

    # 1. Create the first-boot sentinel so os-verification's condition passes
    gateway.succeed("date -Iseconds > /data/.completed_first_boot")

    # 2. Set up eth1 with the LAN IP the os-verification script expects.
    #    eth1 exists from the NixOS test infra but has no IP.
    #    If it doesn't exist, create a dummy (e.g., single-VLAN setup).
    gateway.succeed("ip link add eth1 type dummy 2>/dev/null || true")
    gateway.succeed("ip addr flush dev eth1")
    gateway.succeed("ip addr add 172.20.30.1/24 dev eth1")
    gateway.succeed("ip link set eth1 up")

    # 3. Verify dnsmasq and chronyd are running
    gateway.wait_for_unit("dnsmasq.service")
    gateway.wait_for_unit("chronyd.service")

    # 4. Verify network interfaces have correct IPs
    #    eth0 gets DHCP from test VLAN; eth1 has static 172.20.30.1
    gateway.wait_until_succeeds("ip -4 addr show eth0 | grep 'inet '", timeout=60)
    gateway.succeed("ip -4 addr show eth1 | grep '172.20.30.1'")

    # 5. Seed the booted slot as pending so os-verification must confirm it.
    gateway.succeed("printf 'pending\n' > /var/lib/rauc/state.A")

    # 6. Inspect initial RAUC state.
    status_json = gateway.succeed("rauc status --output-format=json 2>&1")
    gateway.log(f"Initial RAUC status: {status_json[:2000]}")

    # ── Run os-verification ──
    gateway.log("Starting os-verification service...")
    gateway.succeed("systemctl start os-verification.service")

    # ── Verify outcome ──
    # The script should have run health checks and called `rauc status mark-good`.
    state_after = gateway.succeed("cat /var/lib/rauc/state.A").strip()
    assert state_after == "good", f"Expected state=good after verification, got: {state_after}"

    # Verify the service completed successfully (RemainAfterExit=true)
    gateway.succeed("systemctl is-active os-verification.service")

    # Verify RAUC now reports the slot as good
    status_after = gateway.succeed("rauc status --output-format=json 2>&1")
    gateway.log(f"Final RAUC status: {status_after[:2000]}")

    gateway.succeed("printf 'pending\n' > /var/lib/rauc/state.A")
    gateway.succeed("ip addr flush dev eth1")
    gateway.succeed("ip addr add 172.20.30.1/24 dev eth1")
    gateway.succeed("ip link set eth1 up")
    gateway.succeed("rm -f /tmp/rauc.status")
    gateway.succeed("systemctl restart rauc.service")
    gateway.wait_for_unit("rauc.service")
    gateway.fail("PATH=${raucStub}/bin:${pkgs.jq}/bin:${pkgs.systemd}/bin:${pkgs.iproute2}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:$PATH ATOMIXOS_TEST_FAIL_MARK_GOOD=1 ATOMIXOS_VERIFICATION_SUSTAIN_DURATION=1 ATOMIXOS_VERIFICATION_CHECK_INTERVAL=1 ATOMIXOS_WAN_INTERFACE=eth0 ATOMIXOS_LAN_INTERFACE=eth1 ${verificationScript} >/tmp/os-verification-fail.log 2>&1")
    gateway.succeed("grep 'Failed to mark slot good after successful health checks' /tmp/os-verification-fail.log")
    gateway.succeed("mkdir -p /data/config")
    gateway.succeed("printf '{bad json\n' >/data/config/lan-settings.json")
    gateway.succeed("PATH=${raucStub}/bin:${pkgs.jq}/bin:${pkgs.systemd}/bin:${pkgs.iproute2}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:$PATH ATOMIXOS_VERIFICATION_SUSTAIN_DURATION=1 ATOMIXOS_VERIFICATION_CHECK_INTERVAL=1 ATOMIXOS_WAN_INTERFACE=eth0 ATOMIXOS_LAN_INTERFACE=eth1 ${verificationScript} >/tmp/os-verification-malformed.log 2>&1")
    gateway.succeed("grep 'All checks passed, marking slot as good: boot.0' /tmp/os-verification-malformed.log")
    gateway.succeed("printf 'pending\n' > /var/lib/rauc/state.A")
    gateway.succeed("rm -f /data/config/lan-settings.json /data/config/health-required.json")
    gateway.succeed("systemctl restart chronyd.service")
    gateway.wait_for_unit("chronyd.service")
    gateway.fail("(while ! grep -q 'Starting sustained health check' /tmp/os-verification-chrony-regress.log; do sleep 0.1; done; sleep 1; systemctl stop chronyd.service) & PATH=${raucStub}/bin:${pkgs.jq}/bin:${pkgs.systemd}/bin:${pkgs.iproute2}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:$PATH ATOMIXOS_VERIFICATION_SUSTAIN_DURATION=5 ATOMIXOS_VERIFICATION_CHECK_INTERVAL=1 ATOMIXOS_WAN_INTERFACE=eth0 ATOMIXOS_LAN_INTERFACE=eth1 ${verificationScript} >/tmp/os-verification-chrony-regress.log 2>&1")
    gateway.succeed("grep 'FAIL: System health regressed during sustained check' /tmp/os-verification-chrony-regress.log")
    gateway.succeed("test \"$(cat /var/lib/rauc/state.A)\" = pending")
    gateway.succeed("systemctl restart chronyd.service")
    gateway.wait_for_unit("chronyd.service")
    gateway.succeed("ip addr flush dev eth1")
    gateway.succeed("ip addr add 172.20.30.1/24 dev eth1")
    gateway.succeed("ip link set eth1 up")
    gateway.succeed("printf 'pending\n' > /var/lib/rauc/state.A")
    gateway.fail("PATH=${raucStub}/bin:${pkgs.jq}/bin:${pkgs.systemd}/bin:${pkgs.iproute2}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:$PATH ATOMIXOS_TEST_INVALID_STATUS=1 ATOMIXOS_VERIFICATION_SUSTAIN_DURATION=1 ATOMIXOS_VERIFICATION_CHECK_INTERVAL=1 ATOMIXOS_WAN_INTERFACE=eth0 ATOMIXOS_LAN_INTERFACE=eth1 ${verificationScript} >/tmp/os-verification-invalid-status.log 2>&1")
    gateway.succeed("grep 'Refusing to mark slot good without a parseable RAUC status' /tmp/os-verification-invalid-status.log")
    gateway.succeed("test \"$(cat /var/lib/rauc/state.A)\" = pending")
    gateway.succeed("printf '[\"edgeproxy\"\n' >/data/config/health-required.json")
    gateway.fail("PATH=${raucStub}/bin:${pkgs.jq}/bin:${pkgs.systemd}/bin:${pkgs.iproute2}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:$PATH ATOMIXOS_VERIFICATION_SUSTAIN_DURATION=1 ATOMIXOS_VERIFICATION_CHECK_INTERVAL=1 ATOMIXOS_WAN_INTERFACE=eth0 ATOMIXOS_LAN_INTERFACE=eth1 ${verificationScript} >/tmp/os-verification-health-required.log 2>&1")
    gateway.succeed("grep 'Invalid required unit manifest: /data/config/health-required.json' /tmp/os-verification-health-required.log")
    gateway.succeed("test \"$(cat /var/lib/rauc/state.A)\" = pending")
    gateway.succeed("printf '[\"edgeproxy\", 7]\n' >/data/config/health-required.json")
    gateway.fail("PATH=${raucStub}/bin:${pkgs.jq}/bin:${pkgs.systemd}/bin:${pkgs.iproute2}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:$PATH ATOMIXOS_VERIFICATION_SUSTAIN_DURATION=1 ATOMIXOS_VERIFICATION_CHECK_INTERVAL=1 ATOMIXOS_WAN_INTERFACE=eth0 ATOMIXOS_LAN_INTERFACE=eth1 ${verificationScript} >/tmp/os-verification-health-required-type.log 2>&1")
    gateway.succeed("grep 'Invalid required unit manifest: /data/config/health-required.json' /tmp/os-verification-health-required-type.log")
    gateway.succeed("test \"$(cat /var/lib/rauc/state.A)\" = pending")
    gateway.succeed("printf 'pending\n' > /var/lib/rauc/state.A")
    gateway.succeed("printf '[]\n' >/data/config/health-required.json")
    gateway.succeed("PATH=${raucStub}/bin:${pkgs.jq}/bin:${pkgs.systemd}/bin:${pkgs.iproute2}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:$PATH ATOMIXOS_VERIFICATION_SUSTAIN_DURATION=1 ATOMIXOS_VERIFICATION_CHECK_INTERVAL=1 ATOMIXOS_WAN_INTERFACE=eth0 ATOMIXOS_LAN_INTERFACE=eth1 ${verificationScript} >/tmp/os-verification-empty-required.log 2>&1")
    gateway.succeed("grep 'All checks passed, marking slot as good: boot.0' /tmp/os-verification-empty-required.log")
    gateway.succeed("test \"$(cat /var/lib/rauc/state.A)\" = good")
    gateway.succeed("printf 'pending\n' > /var/lib/rauc/state.A")
    gateway.succeed("rm -f /data/config/health-required.json")
    gateway.succeed("printf '{\"gateway_ip\": true}\n' >/data/config/lan-settings.json")
    gateway.succeed("PATH=${raucStub}/bin:${pkgs.jq}/bin:${pkgs.systemd}/bin:${pkgs.iproute2}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:$PATH ATOMIXOS_VERIFICATION_SUSTAIN_DURATION=1 ATOMIXOS_VERIFICATION_CHECK_INTERVAL=1 ATOMIXOS_WAN_INTERFACE=eth0 ATOMIXOS_LAN_INTERFACE=eth1 ${verificationScript} >/tmp/os-verification-invalid-gateway-type.log 2>&1")
    gateway.succeed("grep 'All checks passed, marking slot as good: boot.0' /tmp/os-verification-invalid-gateway-type.log")
    gateway.succeed("test \"$(cat /var/lib/rauc/state.A)\" = good")

    gateway.succeed("rm -f /data/config/lan-settings.json")

    # An already-good slot is marked good again, so U-Boot's per-boot try
    # decrement is restored after every healthy boot, not only the first.
    gateway.succeed("printf 'good\n' > /var/lib/rauc/state.A && rm -f /tmp/rauc-mark-good.log")
    gateway.succeed("PATH=${raucStub}/bin:${pkgs.jq}/bin:${pkgs.systemd}/bin:${pkgs.iproute2}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:$PATH ATOMIXOS_VERIFICATION_SUSTAIN_DURATION=1 ATOMIXOS_VERIFICATION_CHECK_INTERVAL=1 ATOMIXOS_WAN_INTERFACE=eth0 ATOMIXOS_LAN_INTERFACE=eth1 ${verificationScript} >/tmp/os-verification-good-slot.log 2>&1")
    gateway.succeed("grep 'All checks passed, marking slot as good: boot.0' /tmp/os-verification-good-slot.log")
    gateway.succeed("grep -x 'mark-good boot.0' /tmp/rauc-mark-good.log")

    # A missing WAN address is an outage: warn, and still confirm the slot.
    gateway.succeed("ip link set eth0 down && ip -4 addr flush dev eth0")
    gateway.succeed("printf 'pending\n' > /var/lib/rauc/state.A")
    gateway.succeed("PATH=${raucStub}/bin:${pkgs.jq}/bin:${pkgs.systemd}/bin:${pkgs.iproute2}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:$PATH ATOMIXOS_VERIFICATION_SUSTAIN_DURATION=1 ATOMIXOS_VERIFICATION_CHECK_INTERVAL=1 ATOMIXOS_WAN_INTERFACE=eth0 ATOMIXOS_LAN_INTERFACE=eth1 ${verificationScript} >/tmp/os-verification-no-wan-address.log 2>&1")
    gateway.succeed("grep 'WARN eth0 has no WAN address' /tmp/os-verification-no-wan-address.log")
    gateway.fail("grep 'FAIL eth0' /tmp/os-verification-no-wan-address.log")
    gateway.succeed("test \"$(cat /var/lib/rauc/state.A)\" = good")

    # A missing WAN interface is an image regression: do not confirm the slot.
    gateway.succeed("ip link set eth0 name wan0")
    gateway.succeed("printf 'pending\n' > /var/lib/rauc/state.A")
    gateway.fail("PATH=${raucStub}/bin:${pkgs.jq}/bin:${pkgs.systemd}/bin:${pkgs.iproute2}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:$PATH ATOMIXOS_VERIFICATION_SUSTAIN_DURATION=1 ATOMIXOS_VERIFICATION_CHECK_INTERVAL=1 ATOMIXOS_WAN_INTERFACE=eth0 ATOMIXOS_LAN_INTERFACE=eth1 ${verificationScript} >/tmp/os-verification-no-wan.log 2>&1")
    gateway.succeed("grep 'FAIL eth0 (WAN) interface is missing' /tmp/os-verification-no-wan.log")
    gateway.succeed("test \"$(cat /var/lib/rauc/state.A)\" = pending")
    gateway.succeed("ip link set wan0 name eth0 && ip link set eth0 up")

    # Failed WAN configuration is an image regression: do not confirm the slot.
    gateway.succeed("mkdir -p /tmp/networkctl-failed && printf '#!/bin/sh\\necho \"2 eth0 ether routable failed\"\\n' >/tmp/networkctl-failed/networkctl && chmod +x /tmp/networkctl-failed/networkctl")
    gateway.succeed("printf 'pending\n' > /var/lib/rauc/state.A")
    gateway.fail("PATH=/tmp/networkctl-failed:${raucStub}/bin:${pkgs.jq}/bin:${pkgs.systemd}/bin:${pkgs.iproute2}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:$PATH ATOMIXOS_VERIFICATION_SUSTAIN_DURATION=1 ATOMIXOS_VERIFICATION_CHECK_INTERVAL=1 ATOMIXOS_WAN_INTERFACE=eth0 ATOMIXOS_LAN_INTERFACE=eth1 ${verificationScript} >/tmp/os-verification-wan-failed.log 2>&1")
    gateway.succeed("grep 'FAIL eth0 (WAN) network configuration failed' /tmp/os-verification-wan-failed.log")
    gateway.succeed("test \"$(cat /var/lib/rauc/state.A)\" = pending")

    gateway.log("os-verification confirmation test passed — slot marked good after health checks")
  '';
}
