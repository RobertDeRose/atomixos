"""Exercise the kiosk launcher and slot confirmation with local doubles."""

import os
import subprocess
import sys
from pathlib import Path
from shutil import which

import pytest


BASH = which("bash") or "/bin/bash"
KIOSK_SERVICES = (
    "chronyd.service kiosk.service systemd-networkd.service systemd-resolved.service wpa_supplicant-radio.service"
)
GATEWAY_SERVICES = "chronyd.service dnsmasq.service"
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
sleep() { :; }
first-boot-provision() {
    [[ $1 == check-health && ($FAILED != demo.service || ${ELAPSED:-0} != 1) ]]
}
"""


def verify(tmp_path, *, services=KIOSK_SERVICES, lan=False, failed="", link="offline", setup="configuring"):
    """Runs two sustained samples on a simulated boot slot.

    Args:
        tmp_path: Directory for the test configuration and kernel command line.
        services: Space-separated units supplied by the verification module.
        lan: Whether to require a wired gateway and its address.
        failed: Unit that becomes unhealthy during verification.
        link: Simulated address history.
        setup: WAN setup state returned by networkctl.

    Returns:
        Completed verification process including both log streams.
    """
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
    env["ATOMIXOS_VERIFY_SERVICES"] = services
    env["ATOMIXOS_REQUIRE_MANAGED_WAN"] = "0" if lan else "1"
    if lan:
        env["ATOMIXOS_LAN_APPLY_UNIT"] = "lan-gateway-apply.service"
    env["ATOMIXOS_CONFIG_ROOT"] = str(tmp_path)
    (tmp_path / "cmdline").write_text("rauc.slot=boot.1\n")
    script = VERIFY.replace("/proc/cmdline", "cmdline")
    return subprocess.run(
        [BASH, "-s"],
        input=STUBS + script,
        env=env,
        cwd=tmp_path,
        text=True,
        capture_output=True,
        check=False,
    )


def test_empty_service_list_keeps_application_checks(tmp_path):
    """The script checks only the supplied units and still requires healthy applications."""
    result = verify(tmp_path, services="")
    assert result.returncode == 0, result.stderr
    assert "chronyd.service" not in result.stdout
    failed = verify(tmp_path, services="", failed="demo.service")
    assert failed.returncode != 0
    assert "confirmed" not in failed.stdout


def test_kiosk_without_lan_or_lease(tmp_path):
    """An offline kiosk can confirm once."""
    result = verify(tmp_path)
    assert result.returncode == 0, result.stderr
    assert result.stdout.count("confirmed") == 1
    assert "dnsmasq" not in result.stdout
    assert "lan-gateway" not in result.stdout


def test_kiosk_remains_healthy_across_lease_loss_and_recovery(tmp_path):
    """Losing a lease alone does not block confirmation."""
    result = verify(tmp_path, link="reconnect")
    assert result.returncode == 0, result.stderr
    assert result.stderr.count("WAN address: 192.0.2.2") == 2
    assert result.stderr.count("has no WAN address") == 1


@pytest.mark.parametrize("unit", [*KIOSK_SERVICES.split(), "demo.service"])
def test_local_service_regression_blocks_confirmation(tmp_path, unit):
    """A service failure between samples prevents confirmation."""
    result = verify(tmp_path, failed=unit)
    assert result.returncode != 0
    assert "regressed during sustained check" in result.stderr
    assert "confirmed" not in result.stdout


@pytest.mark.parametrize("setup", ["failed", "missing", "unmanaged", ""])
def test_broken_uplink_blocks_confirmation(tmp_path, setup):
    """Missing or unmanaged WiFi prevents confirmation."""
    result = verify(tmp_path, setup=setup)
    assert result.returncode != 0
    assert "confirmed" not in result.stdout


def test_gateway_still_requires_lan_and_gateway_services(tmp_path):
    """The gateway still checks its LAN address and local services."""
    result = verify(tmp_path, services=GATEWAY_SERVICES, lan=True, link="gateway")
    assert result.returncode == 0, result.stderr
    assert "confirmed" in result.stdout
    assert "dnsmasq.service" in result.stdout
    assert "lan-gateway-apply.service" in result.stdout
    assert "kiosk.service" not in result.stdout
    assert "confirmed" not in verify(tmp_path, services=GATEWAY_SERVICES, lan=True).stdout


def run_first_boot(tmp_path, *, failed="", frame=True, setup="configuring", watchdog=False):
    """Runs first boot with simulated services.

    Args:
        tmp_path: Directory containing the seed or saved configuration.
        failed: Command or unit that fails.
        frame: Whether to run sustained first-boot verification.
        setup: WAN setup state.
        watchdog: Require a watchdog on a test host without one.

    Returns:
        Completed first-boot process with captured output.
    """
    checker = tmp_path / "verify"
    checker.write_text("#!/usr/bin/env bash\n" + STUBS + VERIFY)
    checker.chmod(0o755)
    config = tmp_path / "config"
    config.mkdir(exist_ok=True)
    (config / "health-required.json").write_text('["demo.service"]')
    first_boot = (ROOT / "scripts/first-boot.sh").read_text()
    stubs = r"""
        command() {
            if [[ "$*" == "-v systemctl" && $FAILED == mkdir ]]; then return 1; fi
            builtin command "$@"
        }
        systemctl() { [[ $1 != cat && $2 != "$FAILED" ]]; }
        mountpoint() { return 0; }
        sleep() { exit 77; }  # Reached the console wait loop.
        first-boot-provision() {
            echo "$1"
            [[ $1 != "$FAILED" ]] || return 1
            case "$1" in
                import) cp "$2" "$3/config.toml" && touch "$3.atomixos-promotion-pending" ;;
                validate) test -s "$2" ;;
                check-health|sync-quadlet) return 0 ;;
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
        "ATOMIXOS_APPLY_USERS_SCRIPT": "true",
        "ATOMIXOS_QUADLET_ACTIVE_DIR": str(tmp_path / "quadlets"),
        "ATOMIXOS_REQUIRE_WATCHDOG": "1" if watchdog else "0",
        "SETUP": setup,
        "LINK": "offline",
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
        env["ATOMIXOS_REQUIRE_MANAGED_WAN"] = "1"
        env["ATOMIXOS_VERIFY_SERVICES"] = KIOSK_SERVICES
        env["ATOMIXOS_FIRST_BOOT_VERIFY"] = str(checker)
    return subprocess.run(
        [BASH, "-s"],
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
    """Sets up the initial provisioning source.

    Returns:
        The selected source name.
    """
    (tmp_path / "config").mkdir()
    path = "config/config.toml" if request.param == "existing" else "seed.toml"
    (tmp_path / path).write_text("version = 1\n")
    return request.param


@pytest.mark.parametrize("failed", ["atomixos-apply-users.service", "quadlet-sync.service", "check-health"])
def test_first_boot_stops_on_activation_failure(tmp_path, boot_source, failed):
    """A healthy kiosk cannot compensate for a failed provisioning step."""
    result = run_first_boot(tmp_path, failed=failed)
    assert result.returncode != 0
    assert "complete-initial" not in result.stdout
    assert "mark-good" not in result.stdout
    assert not (tmp_path / "sentinel").exists()
    marker = tmp_path / "config.atomixos-promotion-pending"
    assert marker.exists() == (boot_source == "seed")

    # Boot recovery retains an imported initial root and clears its pending marker.
    marker.unlink(missing_ok=True)
    (tmp_path / "seed.toml").write_text("version = 2\n")
    retry = run_first_boot(tmp_path)
    assert retry.returncode == 0, retry.stderr
    assert "import" not in retry.stdout
    assert (tmp_path / "config/config.toml").read_text() == "version = 1\n"
    assert retry.stdout.count("status mark-good boot.0") == 1
    assert (tmp_path / "sentinel").exists()


def test_quadlet_directory_failure_blocks_confirmation(tmp_path):
    """Direct activation stops before synchronization when its directory cannot be created."""
    (tmp_path / "seed.toml").write_text("version = 1\n")
    (tmp_path / "quadlets").touch()
    result = run_first_boot(tmp_path, failed="mkdir")
    assert result.returncode != 0
    assert "mkdir" in result.stderr
    assert "sync-quadlet" not in result.stdout
    assert "complete-initial" not in result.stdout
    assert "mark-good" not in result.stdout
    assert not (tmp_path / "sentinel").exists()


@pytest.mark.parametrize("failed", ["import", "complete-initial"])
def test_seed_failure_blocks_confirmation(tmp_path, failed):
    """A failed import or promotion never confirms the active slot."""
    (tmp_path / "seed.toml").write_text("version = 1\n")
    result = run_first_boot(tmp_path, failed=failed)
    assert result.returncode != 0
    assert "mark-good" not in result.stdout
    assert not (tmp_path / "sentinel").exists()


@pytest.mark.usefixtures("boot_source")
def test_first_boot_samples_apps_during_verification(tmp_path):
    """A required app failure blocks confirmation even when the kiosk stays healthy."""
    result = run_first_boot(tmp_path, failed="demo.service")
    assert "regressed during sustained check" in result.stderr
    assert result.returncode != 0
    assert "mark-good" not in result.stdout
    assert not (tmp_path / "sentinel").exists()

    retry = run_first_boot(tmp_path)
    assert retry.returncode == 0, retry.stderr
    assert retry.stdout.count("status mark-good boot.0") == 1
    assert (tmp_path / "sentinel").exists()


def test_first_boot_retry_requires_stable_local_services(tmp_path):
    """The slot and sentinel remain uncommitted until the offline kiosk recovers."""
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


@pytest.mark.usefixtures("boot_source")
@pytest.mark.parametrize("failure", ["unmanaged", "watchdog"])
def test_first_boot_requires_wan_setup_and_watchdog(tmp_path, failure):
    """Neither a broken uplink nor a missing required watchdog can confirm a slot."""
    result = run_first_boot(
        tmp_path, setup="unmanaged" if failure == "unmanaged" else "configured", watchdog=failure == "watchdog"
    )
    assert result.returncode != 0
    assert failure in result.stderr
    assert "mark-good" not in result.stdout
    assert not (tmp_path / "sentinel").exists()


WIFI_SEED = ("wifi/wpa_supplicant.conf", "wpa_supplicant", "required")
DASHBOARD_SEED = ("kiosk/dashboard.url", "kiosk", "optional")


def run_boot_seed(tmp_path, seed, *, failure=""):
    """Imports one setting from a simulated boot mount.

    Args:
        tmp_path: Directory containing the boot and data directories.
        seed: Destination, group and presence policy passed by the unit.
        failure: Command to fail during the import.

    Returns:
        Completed seed process with its exit status and diagnostics.
    """
    script = (ROOT / "scripts/import-boot-seed.sh").read_text().replace("/boot", "boot")
    stubs = """
        mount() { [[ $FAIL != mount ]]; }
        umount() { echo "$1" >> unmounted; [[ $FAIL != umount ]]; }
        mv() { [[ $FAIL != mv ]] && command mv "$2" "$3"; }
        sync() { [[ $FAIL != sync ]]; }
        install() {
            if [[ $1 == -d ]]; then
                mkdir -p "$4"
            else
                [[ $FAIL != install && $4 == "$EXPECTED_GROUP" ]] && command install -m "$2" "$5" "$6"
            fi
        }
    """
    return subprocess.run(
        [BASH, "-c", stubs + script, "seed", *seed],
        env={**os.environ, "EXPECTED_GROUP": seed[1], "FAIL": failure},
        cwd=tmp_path,
        capture_output=True,
        text=True,
        check=False,
    )


@pytest.mark.parametrize("failure", ["mount", "install", "mv", "sync", "umount"])
def test_seed_failure_releases_owned_mount(tmp_path, failure):
    """An import failure blocks activation and releases only a successful mount."""
    (tmp_path / "boot").mkdir()
    (tmp_path / "boot/wpa_supplicant.conf").write_text("network={}")
    result = run_boot_seed(tmp_path, WIFI_SEED, failure=failure)
    assert result.returncode != 0
    if failure == "mount":
        assert not (tmp_path / "unmounted").exists()
    else:
        assert (tmp_path / "unmounted").read_text().splitlines() == ["boot"]
    if failure in {"mount", "install", "mv"}:
        assert not (tmp_path / WIFI_SEED[0]).exists()


@pytest.mark.parametrize("empty", [False, True])
def test_only_wifi_requires_a_nonempty_seed(tmp_path, empty):
    """A missing or empty dashboard is optional even when WiFi is absent."""
    boot = tmp_path / "boot"
    boot.mkdir()
    if empty:
        (boot / "wpa_supplicant.conf").touch()
        (boot / "dashboard.url").touch()
    assert run_boot_seed(tmp_path, DASHBOARD_SEED).returncode == 0
    assert not (tmp_path / DASHBOARD_SEED[0]).exists()
    result = run_boot_seed(tmp_path, WIFI_SEED)
    assert result.returncode != 0
    assert "nonempty wpa_supplicant.conf" in result.stderr
    assert (tmp_path / "unmounted").read_text().splitlines() == ["boot", "boot"]


@pytest.mark.parametrize("seed", [WIFI_SEED, DASHBOARD_SEED])
def test_seed_retries_only_incomplete_imports(tmp_path, seed):
    """Each unit retries an interrupted copy and preserves a saved setting independently."""
    boot = tmp_path / "boot"
    boot.mkdir()
    target = tmp_path / seed[0]
    (boot / target.name).write_text("initial")
    result = run_boot_seed(tmp_path, seed, failure="mv")
    assert result.returncode != 0
    partial = target.with_name(target.name + ".new")
    assert partial.exists()
    partial.write_text("partial")
    result = run_boot_seed(tmp_path, seed)
    assert result.returncode == 0, result.stderr
    assert target.read_text() == "initial"
    assert target.stat().st_mode & 0o777 == 0o640
    assert not partial.exists()

    target.write_text("edited")
    assert run_boot_seed(tmp_path, seed, failure="mount").returncode == 0
    assert target.read_text() == "edited"
    assert (tmp_path / "unmounted").read_text().splitlines() == ["boot", "boot"]


def launcher(tmp_path, output):
    """Creates a launcher command with display and browser recorders.

    Args:
        tmp_path: Working directory for the test.
        output: Name advertised by the compositor.

    Returns:
        Argument list for the production launcher.
    """
    recorder = tmp_path / "chromium"
    recorder.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\n')
    recorder.chmod(0o755)
    randr = tmp_path / "wlr-randr"
    randr.write_text(
        "#!/bin/sh\n"
        'if [ "$#" -eq 0 ]; then echo \'@OUTPUT@ "Unknown"\'; '
        'else echo "$@" >> wlr-randr.args; fi\n'.replace("@OUTPUT@", output)
    )
    randr.chmod(0o755)
    return [
        sys.executable,
        str(ROOT / "scripts/kiosk-launcher.py"),
        "90",
        "DSI-1",
        str(randr),
        str(recorder),
        "dashboard.url",
    ]


def test_dashboard_is_one_literal_argument(tmp_path):
    """Chromium receives a valid URL unchanged as a single argument."""
    command = launcher(tmp_path, "DSI-1")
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
        args = subprocess.check_output(command, cwd=tmp_path, text=True)
        assert [arg for arg in args.splitlines() if not arg.startswith("--")] == [expected]
    # Every launch applies the portrait transform to the preferred output.
    applied = (tmp_path / "wlr-randr.args").read_text().splitlines()
    assert applied
    assert set(applied) == {"--output DSI-1 --transform 90"}


def test_rotation_discovers_output_when_preferred_is_absent(tmp_path):
    """Fallback rotates the discovered display and reports a touch mapping mismatch."""
    result = subprocess.run(launcher(tmp_path, "eDP-1"), cwd=tmp_path, text=True, capture_output=True, check=True)
    assert "touch mapped to DSI-1, detected eDP-1" in result.stderr
    assert (tmp_path / "wlr-randr.args").read_text().splitlines() == ["--output eDP-1 --transform 90"]
