"""Applies the compositor transform and opens the frame dashboard.

Usage: kiosk-launcher.py <rotation> <output> <wlr-randr> <chromium> <dashboard-file>
"""

import os
import re
import subprocess
import sys
import time
from pathlib import Path
from urllib.parse import urlsplit


DISPLAY_ATTEMPTS = 20
DISPLAY_RETRY_SECONDS = 0.25


def apply_rotation(rotation: str, preferred_output: str, wlr_randr: str) -> None:
    """Rotates the panel before the browser opens, logging compositor failures.

    Args:
        rotation: Wayland output transform.
        preferred_output: Connector configured for the touchscreen.
        wlr_randr: Path to the output management tool.
    """
    last_error = "no outputs reported"
    for _ in range(DISPLAY_ATTEMPTS):
        try:
            listing = subprocess.run([wlr_randr], capture_output=True, text=True, timeout=5)
            outputs = re.findall(r'^(\S+)\s+"', listing.stdout, re.MULTILINE)
            if outputs:
                output = preferred_output if preferred_output in outputs else outputs[0]
                if output != preferred_output:
                    print(
                        f"kiosk: touch mapped to {preferred_output}, detected {output}. "
                        "Check atomixos.kiosk.display.output.",
                        file=sys.stderr,
                    )
                result = subprocess.run(
                    [wlr_randr, "--output", output, "--transform", rotation],
                    capture_output=True,
                    text=True,
                    timeout=5,
                )
                if result.returncode == 0:
                    print(
                        f"kiosk: output {output} transform {rotation}",
                        file=sys.stderr,
                    )
                    return
                last_error = result.stderr.strip() or "wlr-randr failed"
            elif listing.stderr.strip():
                last_error = listing.stderr.strip()
        except (OSError, subprocess.TimeoutExpired) as error:
            last_error = str(error)
        time.sleep(DISPLAY_RETRY_SECONDS)
    print(
        f"kiosk: could not apply transform {rotation}: {last_error}",
        file=sys.stderr,
    )


def dashboard_url(path: Path) -> str:
    """Returns the configured HTTP(S) URL or a blank page.

    Args:
        path: File containing a single dashboard URL.

    Returns:
        A printable URL with a host and valid port, or about:blank.
    """
    try:
        candidate = path.read_text(encoding="utf-8").removesuffix("\n")
        parts = urlsplit(candidate)
        if (
            parts.scheme in ("http", "https")
            and parts.hostname
            and parts.port != 0
            and candidate.isprintable()
            and not any(char.isspace() for char in candidate)
        ):
            return candidate
    except (OSError, ValueError):
        pass
    return "about:blank"


def main() -> None:
    """Applies the requested transform and starts Chromium with the supplied dashboard file."""
    rotation, output, randr, chromium, dashboard = sys.argv[1:]
    apply_rotation(rotation, output, randr)
    # Keep the URL a single literal argument even when it contains shell metacharacters.
    os.execv(  # noqa: S606 - the executable is the Chromium store path supplied by Nix.
        chromium,
        [
            chromium,
            "--ozone-platform=wayland",
            "--kiosk",
            "--no-first-run",
            "--noerrdialogs",
            "--disable-infobars",
            "--disable-session-crashed-bubble",
            "--start-fullscreen",
            dashboard_url(Path(dashboard)),
        ],
    )


if __name__ == "__main__":
    main()
