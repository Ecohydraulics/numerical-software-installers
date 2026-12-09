"""Pinned official VisIt binaries; ParaView is installed through signed apt repos.

The callback interface keeps networking, logging and execution in the installer.
No package is selected from an unversioned ``latest`` endpoint.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
import re
import secrets
import shutil
import tempfile
from typing import Callable, Mapping

VISIT_VERSION = "3.5.0"
VISIT_BASE_URL = "https://github.com/visit-dav/visit/releases/download/v3.5.0"
VISIT_INSTALLER = "visit-install3_5_0"
VISIT_INSTALLER_SHA256 = (
    "65b5ad7facc0f7281026c78c2adeff07a31965136da150e3d9d00341907367da"
)
# Verified against the official v3.5.0 release asset digests, 2026-10-05.
VISIT_SHA256 = {
    "debian12": "c0b3602d93134eaf14aa347d4e57db5f72392cd78f9867840a7df30802b9e891",
    "ubuntu22": "ffd3e61731244f96395bf765a0dee4ee31386ac700771de349f6ad758cb86b92",
    "ubuntu24": "037bac788b0f6f11eb6b138a20db6afcebaf914b768a03323003a2bec89697fd",
}
#: Libraries a build takes from the system and a newer release no longer has, each with
#: the package of the build's base that has it: (address, SHA-256, the file in it).
#: Ubuntu 26.04 and Debian testing replaced libxml2.so.2 by libxml2.so.16, and VisIt's
#: own MPI library, which mdserver and engine_ser load at their start, needs the first:
#: without it VisIt opens no file, and ``visit -cli -nowin`` waits forever instead of
#: failing. The ICU this libxml2.so.2 needs (74 on Ubuntu 24.04, 72 on Debian 12) is
#: part of the VisIt build already. Each package is the latest security build of the
#: base when it was pinned, from an address that keeps every build (Launchpad's
#: librarian, snapshot.debian.org), after the distribution's mirror, which is faster
#: but drops a build once it is superseded; its SHA256 equals the one in the signed
#: package index of its release. Move the pins when the base publishes a fix.
#: Entries: (addresses in the order they are tried, SHA256, the file in the package).
SYSTEM_LIBRARIES = {
    "debian12": {
        "libxml2.so.2": (  # bookworm, 2.9.14+dfsg-1.3~deb12u6 (2026-06-09)
            ("https://deb.debian.org/debian/pool/main/libx/libxml2/"
             "libxml2_2.9.14+dfsg-1.3~deb12u6_amd64.deb",
             "https://snapshot.debian.org/archive/debian/20260609T203938Z/pool/main/libx/"
             "libxml2/libxml2_2.9.14%2Bdfsg-1.3~deb12u6_amd64.deb"),
            "4460e39dda10a815881374217cde08474747cfa018358cd8612c14b390eff53b",
            "usr/lib/x86_64-linux-gnu/libxml2.so.2.9.14",
        ),
    },
    "ubuntu24": {
        "libxml2.so.2": (  # noble-security, 2.9.14+dfsg-1.3ubuntu3.10 (2026-10-06)
            ("https://archive.ubuntu.com/ubuntu/pool/main/libx/libxml2/"
             "libxml2_2.9.14+dfsg-1.3ubuntu3.10_amd64.deb",
             "https://launchpadlibrarian.net/879954005/"
             "libxml2_2.9.14+dfsg-1.3ubuntu3.10_amd64.deb"),
            "c5a065f85c1e6f605741e365e40cad71c3ceb0e85e2791400bd35b8896e12ad1",
            "usr/lib/x86_64-linux-gnu/libxml2.so.2.9.14",
        ),
    },
}
#: The programs of VisIt that read and render every file.
_PROGRAMS = ("mdserver", "engine_ser")
_NOT_FOUND = re.compile(r"^\s*(\S+)\s+=>\s+not found", re.MULTILINE)
_MARKER = ".sediment-installer-visit.json"
_WORK_MARKER = ".sediment-installer-visit-workdir"


#: A release newer than the newest build of its family gets that build: Debian 13 and
#: later the build for Debian 12, Ubuntu 24.10 to 26.04 and Linux Mint 23 the build for
#: Ubuntu 24.04. The installer says so, because such a release was checked against its
#: package lists and not by a full installation. Older releases still fail.
_DEBIAN_BASES = (((12,), "debian12"),)
_UBUNTU_BASES = (((22, 4), "ubuntu22"), ((24, 4), "ubuntu24"))
_UBUNTU_CODENAMES = {"jammy": "ubuntu22", "noble": "ubuntu24"}
#: The Debian release of a codename, for Debian testing (no VERSION_ID) and for Linux
#: Mint Debian Edition (DEBIAN_CODENAME).
_DEBIAN_CODENAMES = {"jessie": 8, "stretch": 9, "buster": 10, "bullseye": 11, "bookworm": 12,
                     "trixie": 13, "forky": 14, "duke": 15}
#: Linux Mint 22 is the first release on Ubuntu 24.04; a later Mint is built on a later
#: Ubuntu, whose codename cannot be known here yet.
_MINT_ON_UBUNTU24 = 22


def _numbers(version: str) -> tuple[int, ...]:
    """``"24.04"`` -> ``(24, 4)``, ``"13"`` -> ``(13,)``; ``()`` for anything else."""
    try:
        return tuple(int(part) for part in version.strip().split("."))
    except ValueError:
        return ()


def _newest_at_most(release: tuple[int, ...], bases) -> tuple[str, bool]:
    """The newest base not newer than *release*, and whether *release* is newer."""
    found, newer = "", False
    for number, base in bases:
        if release >= number:
            found, newer = base, release != number
    return found, newer


def _debian(version: str, codename: str, *, testing: bool) -> tuple[str, bool]:
    """The base of a Debian release, given by its number or else by its codename.

    *testing*: an unknown codename is Debian testing or unstable (sid), which name no
    version and are newer than every stable release. That holds for Debian itself
    only: an unknown codename in Linux Mint Debian Edition may be older than Debian 12.
    """
    number = _numbers(version)[:1]
    if not number:
        known = _DEBIAN_CODENAMES.get(codename)
        if known is None:
            return (_DEBIAN_BASES[-1][1], True) if codename and testing else ("", False)
        number = (known,)
    return _newest_at_most(number, _DEBIAN_BASES)


def platform_choice(os_release: Mapping[str, str]) -> tuple[str, bool]:
    """Return a supported binary's *base* OS and whether this OS is newer than it.

    ID_LIKE alone is deliberately insufficient: Ubuntu itself says Debian-like.
    Mint exposes its Ubuntu base as UBUNTU_CODENAME, Linux Mint Debian Edition its
    Debian base as DEBIAN_CODENAME. Other derivatives can use the installer's
    explicit platform override after verifying their base OS.
    """
    distro = os_release.get("ID", "").lower()
    version = os_release.get("VERSION_ID", "")
    found: tuple[str, bool] = ("", False)
    if distro == "debian":
        found = _debian(version, os_release.get("VERSION_CODENAME", "").lower(), testing=True)
    elif distro == "ubuntu":
        number = _numbers(version)
        if len(number) >= 2:
            found = _newest_at_most(number[:2], _UBUNTU_BASES)
    elif distro == "linuxmint":
        ubuntu = os_release.get("UBUNTU_CODENAME", "").lower()
        debian = os_release.get("DEBIAN_CODENAME", "").lower()
        number = _numbers(version)
        if ubuntu in _UBUNTU_CODENAMES:
            found = (_UBUNTU_CODENAMES[ubuntu], False)
        elif debian:
            found = _debian("", debian, testing=False)
        elif ubuntu and number and number[0] >= _MINT_ON_UBUNTU24:
            found = (_UBUNTU_BASES[-1][1], True)
    if not found[0]:
        raise ValueError(
            "No verified VisIt binary for this OS. Select debian12, ubuntu22 or "
            "ubuntu24 explicitly only after verifying the derivative's base release."
        )
    return found


def platform_tag(os_release: Mapping[str, str]) -> str:
    """Return a supported binary's *base* OS, or fail without guessing."""
    return platform_choice(os_release)[0]


def visit_manifest(tag: str) -> dict[str, str]:
    """Exact reproducible upstream artifact names and SHA256 values."""
    if tag not in VISIT_SHA256:
        raise ValueError(f"Unsupported VisIt platform: {tag!r}")
    archive = f"visit3_5_0.linux-x86_64-{tag}.tar.gz"
    return {
        "version": VISIT_VERSION,
        "platform": tag,
        "archive": archive,
        "archive_sha256": VISIT_SHA256[tag],
        "installer_sha256": VISIT_INSTALLER_SHA256,
    }


def install_visit(
    prefix: Path,
    platform_tag: str,
    download: Callable,
    run: Callable,
) -> Path:
    """Install once into an owned folder and return its launcher.

    download(url, sha256, cache_path) -> Path
    run(argv, cwd=None, log=None, env=None) -> None

    A present unmarked directory, symlink, changed marker, or partial install is
    never overwritten. The caller should expose an explicit recovery action for
    failed installs, rather than silently deleting user files.
    """
    manifest = visit_manifest(platform_tag)
    prefix = Path(prefix).resolve()
    cache = prefix / "cache"
    apps = prefix / "apps"
    for directory in (cache, apps):
        if directory.is_symlink():
            raise RuntimeError(f"Refusing a symlinked installation directory: {directory}")
        directory.mkdir(parents=True, exist_ok=True)
    destination = apps / f"visit-{VISIT_VERSION}-{platform_tag}"
    launcher = destination / "bin" / "visit"
    marker = destination / _MARKER
    if destination.is_symlink():
        raise RuntimeError(f"Refusing a symlinked VisIt destination: {destination}")
    if destination.exists():
        if not marker.is_file() or marker.is_symlink():
            raise RuntimeError(f"Refusing to replace an unowned VisIt directory: {destination}")
        try:
            previous = json.loads(marker.read_text(encoding="utf-8"))
        except (OSError, ValueError) as error:
            raise RuntimeError(f"Unreadable VisIt ownership marker: {marker}") from error
        if previous != manifest:
            raise RuntimeError(f"VisIt ownership/version mismatch: {destination}")
        if not launcher.is_file() or not os.access(launcher, os.X_OK):
            raise RuntimeError(
                f"Incomplete previous VisIt install: {destination}. Inspect its log "
                "and move the owned directory aside before retrying."
            )
        return launcher

    archive_name = manifest["archive"]
    archive = Path(download(
        f"{VISIT_BASE_URL}/{archive_name}",
        manifest["archive_sha256"],
        cache / archive_name,
    ))
    installer = Path(download(
        f"{VISIT_BASE_URL}/{VISIT_INSTALLER}",
        VISIT_INSTALLER_SHA256,
        cache / VISIT_INSTALLER,
    ))
    if archive.resolve().parent != cache or archive.name != archive_name:
        raise RuntimeError("VisIt downloader returned an unexpected archive path")
    if installer.resolve().parent != cache or installer.name != VISIT_INSTALLER:
        raise RuntimeError("VisIt downloader returned an unexpected installer path")

    # The upstream script unconditionally removes cwd/distribution. Never run
    # it in the persistent cache or any directory containing user work.
    workdir = Path(tempfile.mkdtemp(prefix=".visit-work-", dir=apps))
    owned_workdir = workdir.resolve()
    work_token = secrets.token_hex(24)
    work_marker = workdir / _WORK_MARKER
    work_marker.write_text(work_token, encoding="ascii")
    try:
        for cached_file in (archive, installer):
            staged_file = workdir / cached_file.name
            try:
                os.link(cached_file, staged_file)
            except OSError:
                shutil.copy2(cached_file, staged_file)
        destination.mkdir()
        # Establish ownership before the upstream installer starts writing there.
        marker.write_text(json.dumps(manifest, sort_keys=True) + "\n", encoding="utf-8")
        run(
            ["bash", str(workdir / installer.name), "-c", "none", VISIT_VERSION,
             f"linux-x86_64-{platform_tag}", str(destination)],
            cwd=workdir,
            log=prefix / "logs" / "visit-install.log",
        )
    finally:
        # Validate the exact fresh directory and marker before recursive cleanup.
        # If ownership changed, leave it untouched instead of following links.
        if (workdir.is_symlink() or workdir.resolve() != owned_workdir
                or owned_workdir.parent != apps.resolve()
                or not owned_workdir.name.startswith(".visit-work-")
                or work_marker.is_symlink() or not work_marker.is_file()
                or work_marker.read_text(encoding="ascii") != work_token):
            raise RuntimeError(f"Refusing cleanup of changed VisIt work directory: {workdir}")
        shutil.rmtree(owned_workdir)
    if not launcher.is_file() or not os.access(launcher, os.X_OK):
        raise RuntimeError(f"VisIt installer did not produce an executable launcher: {launcher}")
    return launcher


def add_system_libraries(
    launcher: Path,
    platform_tag: str,
    download: Callable,
    run: Callable,
    ldd: Callable,
) -> list[str]:
    """Add to VisIt's own lib folder what its build needs and this system lacks.

    download(url, sha256, cache_path) -> Path
    run(argv, cwd=None, log=None, env=None) -> None
    ldd(program, library_folder) -> the output of ``ldd program`` with
    library_folder first on the library path, as VisIt's launcher puts it

    The library comes from the release pocket of the build's base, checked against
    its SHA256 and unpacked with ``dpkg-deb -x``: the operating system is not
    touched. Returns what the loader still misses afterwards, including what an
    added library needs itself, or nothing where SYSTEM_LIBRARIES has no entry.
    """
    wanted = SYSTEM_LIBRARIES.get(platform_tag, {})
    destination = Path(launcher).resolve().parent.parent
    lib = destination / VISIT_VERSION / "linux-x86_64" / "lib"
    if not wanted or not lib.is_dir():
        return []

    def unresolved() -> list[str]:
        found: list[str] = []
        for program in _PROGRAMS:
            path = lib.parent / "bin" / program
            if path.is_file():
                for name in _NOT_FOUND.findall(ldd(path, lib)):
                    if name not in found:
                        found.append(name)
        return found

    missing = unresolved()
    if not any(name in wanted for name in missing):
        return missing
    cache = destination.parent.parent / "cache"
    for name in [name for name in missing if name in wanted]:
        urls, sha256, member = wanted[name]
        package = None
        for number, url in enumerate(urls, 1):
            try:
                package = Path(download(url, sha256, cache / urls[0].rsplit("/", 1)[-1]))
                break
            except Exception as error:  # the next address may serve it; the last error counts
                if number == len(urls):
                    raise
                print(f"Download of {name} from {url} failed ({error}); trying the next address")
        with tempfile.TemporaryDirectory(prefix=".visit-lib-", dir=destination.parent) as work:
            run(["dpkg-deb", "-x", str(package), work],
                log=destination.parent.parent / "logs" / "visit-libraries.log")
            source = Path(work) / member
            if not source.is_file() or source.is_symlink():
                raise RuntimeError(f"{package.name} does not contain {member}")
            partial = lib / (name + ".part")
            shutil.copy2(source, partial)
            os.replace(partial, lib / name)
    return unresolved()
