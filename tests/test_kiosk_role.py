"""Exercise the kiosk launcher and slot confirmation with local doubles."""

import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path
from shutil import which
from unittest import skipUnless

import pytest


ROOT = Path(__file__).resolve().parents[1]
VERIFY = (ROOT / "scripts/os-verification.sh").read_text()
STUBS = r"""
rauc() {
    case "$*" in
        "status --output-format=json") echo '{"booted":"boot.1","slots":[]}' ;;
        "status mark-good boot.1") echo confirmed ;;
        *) return 1 ;;
    esac
}
systemctl() {
    echo "$*"
    [[ $1 == is-active && ($3 != "$FAILED" || ${ELAPSED:-0} == 0) ]]
}
networkctl() { echo "2 radio wlan no-carrier $SETUP"; }
ip() {
    case "$*" in
        "link show radio") [[ $SETUP != missing ]] ;;
        "-4 addr show radio")
            if [[ $LINK == reconnect && ${ELAPSED:-0} != 1 ]]; then
                echo '    inet 192.0.2.2/24'
            fi ;;
        "-4 addr show lan") [[ $LINK == gateway ]] && echo '    inet 172.20.30.1/24' ;;
        *) return 1 ;;
    esac
}
sleep() {
    if [[ $FAILED == demo.service ]]; then touch app-down; fi
}
"""


def verify(role="kiosk", *, failed="", link="offline", setup="configuring"):
    """Run the real check with two sustained samples and a simulated boot slot."""
    env = {
        "PATH": os.environ["PATH"],
        "ATOMIXOS_VERIFICATION_SUSTAIN_DURATION": "2",
        "ATOMIXOS_VERIFICATION_CHECK_INTERVAL": "1",
        "ATOMIXOS_LAN_DEFAULTS_FILE": str(ROOT / "defaults/lan.json"),
        "ATOMIXOS_WAN_INTERFACE": "radio",
        "FAILED": failed,
        "LINK": link,
        "SETUP": setup,
    }
    if role:
        env["ATOMIXOS_VERIFICATION_ROLE"] = role
    with tempfile.TemporaryDirectory() as tmp:
        Path(tmp, "cmdline").write_text("rauc.slot=boot.1\n")
        script = VERIFY.replace("/proc/cmdline", "cmdline").replace("/data/config/", "./")
        return subprocess.run(
            [which("bash") or "/bin/bash", "-s"],
            input=STUBS + script,
            env=env,
            cwd=tmp,
            text=True,
            capture_output=True,
            check=False,
        )


def test_kiosk_without_lan_or_lease():
    result = verify()
    assert result.returncode == 0, result.stderr
    assert result.stdout.count("confirmed") == 1
    assert "dnsmasq" not in result.stdout
    assert "lan-gateway" not in result.stdout


def test_kiosk_remains_healthy_across_lease_loss_and_recovery():
    result = verify(link="reconnect")
    assert result.returncode == 0, result.stderr
    assert result.stderr.count("WAN address: 192.0.2.2") == 2
    assert result.stderr.count("has no WAN address") == 1


def test_local_service_regression_blocks_confirmation():
    for service in ("kiosk", "wpa_supplicant-radio", "systemd-networkd", "systemd-resolved"):
        result = verify(failed=f"{service}.service")
        assert result.returncode != 0
        assert "regressed during sustained check" in result.stderr
        assert "confirmed" not in result.stdout


def test_broken_uplink_blocks_confirmation():
    for setup in ("failed", "missing", "unmanaged", ""):
        result = verify(setup=setup)
        assert result.returncode != 0
        assert "confirmed" not in result.stdout


def test_gateway_still_requires_lan_and_gateway_services():
    result = verify(role="", link="gateway")
    assert result.returncode == 0, result.stderr
    assert "confirmed" in result.stdout
    assert "dnsmasq.service" in result.stdout
    assert "lan-gateway-apply.service" in result.stdout
    assert "kiosk.service" not in result.stdout
    assert "confirmed" not in verify(role="gateway").stdout
    assert "confirmed" not in verify(role="unknown", link="gateway").stdout


def run_first_boot(tmp_path, *, failed="", frame=True):
    """Run first boot against a temporary seed, config and simulated system services."""
    checker = tmp_path / "verify"
    checker.write_text("#!/usr/bin/env bash\n" + STUBS + VERIFY)
    checker.chmod(0o755)
    config = tmp_path / "config"
    config.mkdir(exist_ok=True)
    (config / "health-required.json").write_text('["demo.service"]')
    first_boot = (ROOT / "scripts/first-boot.sh").read_text()
    stubs = r"""
        systemctl() { [[ $1 != cat && $2 != "$FAILED" ]]; }
        mountpoint() { return 0; }
        sleep() { exit 77; }  # Reached the console wait loop.
        first-boot-provision() {
            echo "$1"
            [[ $1 != "$FAILED" ]] || return 1
            case "$1" in
                import) cp "$2" "$3/config.toml" && touch "$3.atomixos-promotion-pending" ;;
                validate) test -s "$2" ;;
                check-health) [[ ! -f app-down ]] ;;
                complete-initial) rm "$2.atomixos-promotion-pending" ;;
                *) return 1 ;;
            esac
        }
        fw_printenv() { return 0; }
        rauc() { echo "$*"; }
    """
    env = {
        "PATH": os.environ["PATH"],
        "FAILED": failed,
        "ATOMIXOS_CONFIG_ROOT": str(config),
        "ATOMIXOS_FIRST_BOOT_SENTINEL": str(tmp_path / "sentinel"),
        "ATOMIXOS_INITRD_MARKER": str(tmp_path / "fresh-flash"),
        "ATOMIXOS_BOOT_CONFIG_PATH": str(tmp_path / "seed.toml"),
        "ATOMIXOS_USB_SEARCH_DIRS": str(tmp_path / "no-usb"),
        "ATOMIXOS_BOOT_SLOT": "boot.0",
        "ATOMIXOS_BOOTSTRAP_TRANSPORT": "nixstasis",
        "ATOMIXOS_WAN_INTERFACE": "radio",
        "ATOMIXOS_VERIFICATION_SUSTAIN_DURATION": "2",
        "ATOMIXOS_VERIFICATION_CHECK_INTERVAL": "1",
    }
    if frame:
        env["ATOMIXOS_RETRY_BOOT_SEED"] = "1"
        env["ATOMIXOS_KIOSK_HEALTH_CHECK"] = str(checker)
    return subprocess.run(
        [which("bash") or "/bin/bash", "-s"],
        input=stubs + first_boot,
        cwd=tmp_path,
        env=env,
        text=True,
        capture_output=True,
        timeout=10,
        check=False,
    )


def test_frame_retries_boot_config_without_fresh_marker(tmp_path):
    """Only the frame may use an unconsumed boot seed after the first attempt."""
    (tmp_path / "seed.toml").write_text("version = 1\n")
    gateway = run_first_boot(tmp_path, frame=False)
    assert gateway.returncode == 77
    assert "import" not in gateway.stdout
    assert not (tmp_path / "sentinel").exists()

    frame = run_first_boot(tmp_path)
    assert frame.returncode == 0, frame.stderr
    assert (tmp_path / "config/config.toml").read_text() == "version = 1\n"
    assert frame.stdout.index("check-health") < frame.stdout.index("complete-initial")
    assert frame.stdout.index("complete-initial") < frame.stdout.index("status mark-good")
    assert (tmp_path / "sentinel").exists()


@pytest.fixture(params=["existing", "seed"])
def boot_source(tmp_path, request):
    """Start with a saved configuration or an unconsumed boot seed."""
    (tmp_path / "config").mkdir()
    path = "config/config.toml" if request.param == "existing" else "seed.toml"
    (tmp_path / path).write_text("version = 1\n")
    return request.param


@pytest.mark.parametrize(
    "failed", ["atomixos-apply-users.service", "quadlet-sync.service", "check-health"]
)
def test_first_boot_stops_on_activation_failure(tmp_path, boot_source, failed):
    """A healthy kiosk cannot compensate for a failed provisioning step."""
    result = run_first_boot(tmp_path, failed=failed)
    assert result.returncode != 0
    assert "complete-initial" not in result.stdout
    assert "mark-good" not in result.stdout
    assert not (tmp_path / "sentinel").exists()
    assert (tmp_path / "config.atomixos-promotion-pending").exists() == (boot_source == "seed")

    retry = run_first_boot(tmp_path)
    assert retry.returncode == 0, retry.stderr
    assert retry.stdout.count("status mark-good boot.0") == 1
    assert (tmp_path / "sentinel").exists()


@pytest.mark.usefixtures("boot_source")
def test_first_boot_rechecks_apps_after_kiosk_health(tmp_path):
    """Keep the slot unconfirmed if a required app exits while the kiosk stays healthy."""
    result = run_first_boot(tmp_path, failed="demo.service")
    assert "Sustained health check passed" in result.stderr
    assert "required provisioned services are not healthy" in result.stdout
    assert result.returncode != 0
    assert "mark-good" not in result.stdout
    assert not (tmp_path / "sentinel").exists()

    (tmp_path / "app-down").unlink()
    retry = run_first_boot(tmp_path)
    assert retry.returncode == 0, retry.stderr
    assert retry.stdout.count("status mark-good boot.0") == 1
    assert (tmp_path / "sentinel").exists()


def test_first_boot_retry_requires_stable_local_services(tmp_path):
    """Leave the slot and sentinel uncommitted until the offline kiosk recovers."""
    sentinel = tmp_path / "sentinel"
    (tmp_path / "config").mkdir()
    (tmp_path / "config/config.toml").write_text("version = 1\n")
    for failed in ("kiosk", "wpa_supplicant-radio", "systemd-networkd", "systemd-resolved", ""):
        result = run_first_boot(tmp_path, failed=f"{failed}.service")
        if failed:
            assert result.returncode != 0
            assert f"{failed}.service" in result.stderr
            assert "mark-good" not in result.stdout
            assert not sentinel.exists()
        else:
            assert result.returncode == 0, result.stderr
            assert result.stdout.count("status mark-good boot.0") == 1
            assert sentinel.exists()


def kiosk_config(attribute):
    """Evaluate one kiosk config attribute with argument recorders."""
    expression = (
        r"""
      (import ./modules/kiosk-dp105f.nix {
        config.atomixos.kiosk.enable = true;
        config.atomixos.kiosk.display.rotation = "90";
        config.atomixos.kiosk.display.output = "DSI-1";
        config.atomixos.network.wanInterface = "wan";
        lib.mkIf = enabled: settings: assert enabled; settings;
        lib.getExe = package: package;
        pkgs.cage = "cage";
        pkgs.chromium = "./chromium";
        pkgs.wlr-randr = "./wlr-randr";
        pkgs.python3Minimal = "/usr";
        pkgs.writeScript = name: script: script;
      }).config.
    """.strip()
        + attribute
    )
    command = subprocess.check_output(
        [which("nix-instantiate"), "--store", "dummy://", "--eval", "--strict", "--json", "--expr", expression],
        cwd=ROOT,
        text=True,
    )
    return json.loads(command)


def kiosk_service(attribute):
    """Evaluate one kiosk systemd service attribute."""
    return kiosk_config("systemd.services." + attribute)


@skipUnless(which("nix-instantiate"), "Seed test needs the Nix evaluator")
def test_interrupted_seed_preserves_completed_files(tmp_path):
    """Block confirmation until WiFi is present and retry partial copies."""
    script = kiosk_service("kiosk-seed.script")
    script = script.replace("/data/kiosk", "kiosk").replace("/boot", "boot")
    stubs = """
        mount() { :; }
        umount() { :; }
        sync() { :; }
        install() {
            if [[ $1 == -d ]]; then mkdir -p "$4"; else cp "$5" "$6"; fi
        }
    """
    boot = tmp_path / "boot"
    boot.mkdir()
    (boot / "dashboard.url").write_text("https://initial.invalid")
    data = tmp_path / "kiosk"
    for wifi in (None, "", "network={}"):
        if wifi is not None:
            (boot / "wpa_supplicant.conf").write_text(wifi)
        result = subprocess.run(
            [which("bash") or "/bin/bash", "-c", stubs + script],
            cwd=tmp_path,
            capture_output=True,
            text=True,
            check=False,
        )
        if wifi:
            assert result.returncode == 0, result.stderr
        else:
            assert result.returncode != 0
            assert "nonempty wpa_supplicant.conf" in result.stderr
            (data / "dashboard.url").write_text("https://edited.invalid")
            (data / "wpa_supplicant.conf.new").write_text("partial")
    assert (data / "dashboard.url").read_text() == "https://edited.invalid"
    assert (data / "wpa_supplicant.conf").read_text() == "network={}"
    assert not (data / "wpa_supplicant.conf.new").exists()


@skipUnless(which("nix-instantiate"), "Launcher test needs the Nix evaluator")
def test_dashboard_is_one_literal_argument(tmp_path):
    """Pass a valid URL to Chromium unchanged as a single argument."""
    start = kiosk_service("kiosk.serviceConfig.ExecStart")
    assert start.startswith("cage -s -- ")
    launcher = start.removeprefix("cage -s -- ").replace("/data/kiosk/dashboard.url", "dashboard.url")
    recorder = tmp_path / "chromium"
    recorder.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\n')
    recorder.chmod(0o755)
    randr = tmp_path / "wlr-randr"
    randr.write_text(
        "#!/bin/sh\n"
        'if [ "$#" -eq 0 ]; then echo \'DSI-1 "Unknown (DSI-1)"\'; '
        'else echo "$@" >> wlr-randr.args; fi\n'
    )
    randr.chmod(0o755)
    url = "https://dashboard.invalid/a%20b%2F%25?name=$USER&other=1#tab"
    for value, expected in (
        (None, "about:blank"),
        (url + "\r\n", url),
        ("--flag", "about:blank"),
        ("file:///x", "about:blank"),
        ("https://:", "about:blank"),
        ("https://example.com:bad-port", "about:blank"),
        ("https://example.com:65536", "about:blank"),
        ("https://[::1", "about:blank"),
        ("https://one.example\nhttps://two.example", "about:blank"),
        ("http://[::1]:8080/", "http://[::1]:8080/"),
    ):
        if value is not None:
            (tmp_path / "dashboard.url").write_text(value)
        args = subprocess.check_output([sys.executable, "-c", launcher], cwd=tmp_path, text=True)
        assert [arg for arg in args.splitlines() if not arg.startswith("--")] == [expected]
    # Every launch applies the portrait transform to the preferred output.
    applied = (tmp_path / "wlr-randr.args").read_text().splitlines()
    assert applied
    assert set(applied) == {"--output DSI-1 --transform 90"}


@skipUnless(which("nix-instantiate"), "Launcher test needs the Nix evaluator")
def test_rotation_discovers_output_when_preferred_is_absent(tmp_path):
    """Fall back to the sole reported output instead of assuming its name."""
    start = kiosk_service("kiosk.serviceConfig.ExecStart")
    launcher = start.removeprefix("cage -s -- ").replace("/data/kiosk/dashboard.url", "dashboard.url")
    recorder = tmp_path / "chromium"
    recorder.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\n')
    recorder.chmod(0o755)
    randr = tmp_path / "wlr-randr"
    randr.write_text(
        "#!/bin/sh\n"
        'if [ "$#" -eq 0 ]; then echo \'DP-1 "Unknown (DP-1)"\'; '
        'else echo "$@" >> wlr-randr.args; fi\n'
    )
    randr.chmod(0o755)
    subprocess.check_output([sys.executable, "-c", launcher], cwd=tmp_path, text=True)
    assert (tmp_path / "wlr-randr.args").read_text().splitlines() == [
        "--output DP-1 --transform 90"
    ]


@skipUnless(which("nix-instantiate"), "Touch mapping test needs the Nix evaluator")
def test_touch_is_mapped_to_panel_output():
    """Map the Silead touch device to the panel so Cage rotates its taps."""
    rules = kiosk_config("services.udev.extraRules")
    assert 'ATTRS{name}=="silead_ts"' in rules
    assert 'ENV{WL_OUTPUT}="DSI-1"' in rules
