#!/usr/bin/env python3
"""Materialize managed users from /data/config/users.json.

Reads the persisted user state written by first-boot-provision and ensures
corresponding local accounts exist with the correct group memberships.
Users present in the previous state but absent from the current config are
locked so they cannot authenticate.

This script is designed to run on every boot (the overlay root starts with
only image-declared users) and after config re-apply.
"""
import grp
import json
import os
import pwd
import re
import subprocess
import sys
import tempfile
from contextlib import suppress
from pathlib import Path


USERS_JSON = Path(os.environ.get("ATOMIXOS_USERS_JSON", "/data/config/users.json"))
MANAGED_STATE = Path(os.environ.get("ATOMIXOS_MANAGED_STATE", "/data/config/managed-users.json"))
SSH_KEYS_DIR = Path(os.environ.get("ATOMIXOS_SSH_KEYS_DIR", "/data/config/ssh-authorized-keys"))
ADMIN_SHELL = os.environ["ATOMIXOS_ADMIN_SHELL"]
SYSTEM_SHELL = os.environ["ATOMIXOS_SYSTEM_SHELL"]
WORKER_ACTIVE = "ATOMIXOS_PROVISION_WORKER_ACTIVE"
SHELLS = {
    "bash": "/run/current-system/sw/bin/bash",
    "sh": "/run/current-system/sw/bin/sh",
    "zsh": "/run/current-system/sw/bin/zsh",
}

# Users that must never be created, modified, or locked by this script.
# These service accounts must also appear in atomixos_provision.config.RESERVED_USERNAMES.
PROTECTED_USERS = {"root", "appsvc", "kiosk"}


def log(msg: str) -> None:
    """Writes a user provisioning diagnostic.

    Args:
        msg: Message to log.
    """
    print(f"[apply-users] {msg}", file=sys.stderr)


USERNAME_RE = re.compile(r"[a-z_][a-z0-9_-]{0,31}")


def valid_username(name: str) -> bool:
    """Checks the account name and excludes protected users.

    Args:
        name: Proposed login name.

    Returns:
        True for a syntactically valid, unprotected name.
    """
    return bool(USERNAME_RE.fullmatch(name)) and name not in PROTECTED_USERS


def user_exists(name: str) -> bool:
    """Checks the system user database.

    Args:
        name: Name to look up.

    Returns:
        True if the user exists.
    """
    try:
        pwd.getpwnam(name)
        return True
    except KeyError:
        return False


def group_exists(name: str) -> bool:
    """Checks the system group database.

    Args:
        name: Name to look up.

    Returns:
        True if the group exists.
    """
    try:
        grp.getgrnam(name)
        return True
    except KeyError:
        return False


def run(cmd: list[str]) -> None:
    """Runs an account management command.

    Args:
        cmd: Executable and arguments.

    Raises:
        SystemExit: The command returned a failure status.
    """
    log(f"  exec: {' '.join(cmd)}")
    result = subprocess.run(cmd, capture_output=True, text=True)
    if result.returncode != 0:
        stderr = result.stderr.strip()
        detail = f": {stderr}" if stderr else ""
        log(f"  command failed ({result.returncode}){detail}")
        raise SystemExit(1)


def user_shell(user: dict, is_admin: bool) -> str:
    """Selects a login shell for a new account.

    Args:
        user: Provisioned account settings.
        is_admin: Whether to default to the administrator shell.

    Returns:
        The configured executable path.

    Raises:
        SystemExit: The requested shell is unknown.
    """
    shell = user.get("shell")
    if shell is None:
        return ADMIN_SHELL if is_admin else SYSTEM_SHELL
    if shell not in SHELLS:
        log(f"  invalid shell for user: {shell!r}")
        raise SystemExit(1)
    return SHELLS[shell]


def ensure_user(name: str, user: dict, previous: set[str]) -> None:
    """Creates or updates a validated managed account.

    Args:
        name: Validated login name.
        user: Provisioned account settings.
        previous: Names managed by the last successful apply.

    Raises:
        SystemExit: The account is unmanaged or an account operation fails.
    """
    is_admin = user.get("isAdmin", False)

    if user_exists(name):
        if name not in previous:
            log(f"  refusing to modify unmanaged existing user: {name}")
            raise SystemExit(1)
        # Clear expiry in case the account was disabled; keep password locked.
        # Do not override shell — only set at creation time.
        run(["usermod", "--expiredate=", "--lock", name])
    else:
        # Non-admin users are system accounts (no home, system UID range).
        # Account type cannot change after creation on the ephemeral overlay,
        # which resets every boot anyway.
        cmd = [
            "useradd",
            "--system" if not is_admin else "--create-home",
            "--shell", user_shell(user, is_admin),
            name,
        ]
        run(cmd)
        # Lock password after creation so the hash never appears in /proc.
        run(["usermod", "--lock", name])

    # Manage admin group membership.
    if is_admin:
        admin_groups = [group for group in ["wheel", "podman"] if group_exists(group)]
        if admin_groups:
            run(["usermod", "--append", "--groups", ",".join(admin_groups), name])
    else:
        for group_name in ["wheel", "podman"]:
            try:
                group = grp.getgrnam(group_name)
                if name in group.gr_mem:
                    run(["gpasswd", "--delete", name, group_name])
            except KeyError:
                pass


def ensure_authorized_keys_owner(name: str) -> None:
    """Assigns an existing key file to its provisioned user.

    Args:
        name: Login name that owns the file.

    Raises:
        SystemExit: The path is a symlink or a worker is required.
    """
    key_path = SSH_KEYS_DIR / name
    try:
        key_path.lstat()
    except FileNotFoundError:
        return
    if not user_exists(name):
        return
    if key_path.is_symlink():
        log(f"  refusing symlinked authorized_keys path: {key_path}")
        raise SystemExit(1)
    resolved_key = key_path.resolve(strict=False)
    data_config = Path("/data/config")
    if (
        (resolved_key == data_config or data_config in resolved_key.parents)
        and not os.environ.get(WORKER_ACTIVE)
    ):
        log("refusing to update /data/config outside worker context")
        raise SystemExit(1)
    user = pwd.getpwnam(name)
    os.chown(key_path, user.pw_uid, user.pw_gid, follow_symlinks=False)
    key_path.chmod(0o600)


def lock_user(name: str) -> None:
    """Disables login for an account removed from the configuration.

    Args:
        name: Previously managed login name.

    Raises:
        SystemExit: The account could not be locked.
    """
    if name in PROTECTED_USERS:
        return
    if not user_exists(name):
        return
    log(f"  locking removed user: {name}")
    run(["usermod", "--lock", "--expiredate=1", "--shell=/sbin/nologin", name])


def load_previous_managed() -> set[str]:
    """Reads the previous account inventory.

    Returns:
        Managed names, or an empty set when no readable inventory exists.
    """
    if not MANAGED_STATE.exists():
        return set()
    try:
        data = json.loads(MANAGED_STATE.read_text())
        if isinstance(data, list):
            return {name for name in data if isinstance(name, str)}
    except (json.JSONDecodeError, OSError):
        pass
    return set()


def save_managed_state(names: set[str]) -> None:
    """Atomically replaces the managed account inventory.

    Args:
        names: Login names managed by this apply.

    Raises:
        OSError: The state could not be written or published.
    """
    content = json.dumps(sorted(names), indent=2) + "\n"
    fd, tmp_path = tempfile.mkstemp(dir=str(MANAGED_STATE.parent), prefix=".managed-users-")
    closed = False
    try:
        os.write(fd, content.encode())
        os.fchmod(fd, 0o600)
        os.fsync(fd)
        os.close(fd)
        closed = True
        Path(tmp_path).rename(MANAGED_STATE)
    except BaseException:
        if not closed:
            with suppress(OSError):
                os.close(fd)
        Path(tmp_path).unlink(missing_ok=True)
        raise


def require_worker_for_data_config_mutation() -> None:
    """Checks worker ownership before changing persistent state.

    Raises:
        SystemExit: A path touches /data/config outside a provisioning worker.
    """
    data_config = Path("/data/config")
    paths = [
        USERS_JSON.resolve(strict=False),
        MANAGED_STATE.resolve(strict=False),
        SSH_KEYS_DIR.resolve(strict=False),
    ]
    touches_data_config = any(path == data_config or data_config in path.parents for path in paths)
    if touches_data_config and not os.environ.get(WORKER_ACTIVE):
        log("refusing to update /data/config outside worker context")
        raise SystemExit(1)


def main() -> None:
    """Reconciles local accounts and keys with the provisioned user inventory.

    Raises:
        SystemExit: The inventory is invalid or an account operation fails.
    """
    require_worker_for_data_config_mutation()
    if not USERS_JSON.exists():
        log(f"no users state at {USERS_JSON}; skipping")
        return

    try:
        users = json.loads(USERS_JSON.read_text())
    except (json.JSONDecodeError, OSError) as exc:
        log(f"failed to read {USERS_JSON}: {exc}")
        raise SystemExit(1) from exc

    if not isinstance(users, dict):
        log(f"invalid users state in {USERS_JSON}")
        raise SystemExit(1)

    previous = load_previous_managed()
    current: set[str] = set()

    # Create or update declared users.
    for username, user in users.items():
        if not valid_username(username):
            log(f"  skipping invalid or protected username: {username!r}")
            continue
        is_admin = user.get("isAdmin", False)
        log(f"ensuring user: {username} (admin={is_admin})")
        ensure_user(username, user, previous)
        ensure_authorized_keys_owner(username)
        current.add(username)

    # Lock users that were managed before but are no longer declared.
    removed = previous - current
    for name in sorted(removed):
        lock_user(name)

    # Persist the current managed set for next comparison.
    save_managed_state(current)

    log("user apply complete")


if __name__ == "__main__":
    main()
