#!/usr/bin/env python3
"""Find what to build, and record what was built.

This script runs on the CI host (not in Alpine). It uses only the Python
standard library and git.

Commands:
  upstream     Write the DAHDI source versions as shell variables.
  plan         Compare the current inputs with the published state. Write
               the build matrix and the new state for GitHub Actions.
  merge-state  Make the state to publish: the new inputs of the targets
               that built, and the old inputs of the targets that did not.

The "inputs" of a build are:
  - the upstream DAHDI commits (dahdi-linux and dahdi-tools),
  - the kernel version of each flavor on each Alpine branch and arch,
  - the packaging files in this repository.
A target (one Alpine branch on one arch) is built again when one of its
inputs is different from the published state.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import io
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MIRROR = os.environ.get("ALPINE_MIRROR", "https://dl-cdn.alpinelinux.org/alpine")
RELEASES_URL = "https://alpinelinux.org/releases.json"

# The architectures and kernel flavors that this repository builds.
ARCHES = ("x86_64", "x86", "aarch64")
FLAVORS = ("lts", "virt")

# The GitHub Actions runner and the Docker platform for each architecture.
# x86 (32-bit) runs natively on the x86_64 runner.
RUNNERS = {"x86_64": "ubuntu-24.04", "x86": "ubuntu-24.04", "aarch64": "ubuntu-24.04-arm"}
PLATFORMS = {"x86_64": "linux/amd64", "x86": "linux/386", "aarch64": "linux/arm64"}

# The files that change the packages. A change to one of them rebuilds all.
PACKAGING_PATHS = ("packages", "scripts")

# The packages to build when a package directory changes. A pull request
# that changes only these directories builds only these packages. The
# module packages also need dahdi-tools, for the boot test. The boot test
# also builds the VPMADT032 loader from dahdi-linux files, so a change to
# dahdi-linux builds the modules too.
_KMODS = ["dahdi-tools"] + [f"dahdi-linux-{f}" for f in FLAVORS]
PACKAGE_DIRS = {
    "packages/dahdi-linux/": ["dahdi-linux"] + _KMODS,
    "packages/dahdi-tools/": ["dahdi-tools"],
    "packages/dahdi-linux-kmod/": _KMODS,
}


def fetch(url: str) -> bytes:
    """Download a URL.

    url: the HTTPS address.
    Returns the response body.
    """
    req = urllib.request.Request(url, headers={"User-Agent": "dahdi-alpine-ci"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        return resp.read()


def git(*args: str, cwd: Path | None = None) -> str:
    """Run git and return its standard output without the last newline.

    args: the git arguments.
    cwd:  the work directory, or None for the current directory.
    """
    out = subprocess.run(("git",) + args, cwd=cwd, check=True,
                         capture_output=True, text=True)
    return out.stdout.strip()


# ---------------------------------------------------------------------------
# Upstream DAHDI sources
# ---------------------------------------------------------------------------

@dataclass
class UpstreamSource:
    """One upstream git repository and the commit to package.

    name: the package base name, for example "dahdi-linux".
    url:  the git URL.
    ref:  the branch, tag or commit to use.
    """

    name: str
    url: str
    ref: str = "master"
    commit: str = ""
    date: str = ""
    version: str = ""

    @property
    def env_prefix(self) -> str:
        """The shell variable prefix, for example DAHDI_LINUX."""
        return self.name.upper().replace("-", "_")

    def resolve(self) -> "UpstreamSource":
        """Find the commit, its date and the Alpine package version.

        The version is the highest tag in the history. If the commit is not the tagged
        commit, "_git<date>" is added, for example 3.4.0_git20260304.
        Returns self.
        """
        with tempfile.TemporaryDirectory() as tmp:
            # A blobless clone has the full history but downloads no files.
            git("clone", "--quiet", "--filter=blob:none", "--no-checkout",
                self.url, tmp)
            self.commit = git("rev-parse", f"{self.ref}^{{commit}}", cwd=Path(tmp))
            self.date = git("log", "-1", "--format=%cd", "--date=format:%Y%m%d",
                            self.commit, cwd=Path(tmp))
            # The highest release tag in the history of the commit. A
            # release candidate sorts before its release.
            tag = git("-c", "versionsort.suffix=-rc", "tag", "--merged", self.commit,
                      "--sort=-v:refname", "--list", "v*", cwd=Path(tmp)).splitlines()[0]
            tagged = git("rev-list", "-n1", tag, cwd=Path(tmp)) == self.commit
        self.version = self.alpine_version(tag, None if tagged else self.date)
        return self

    @staticmethod
    def alpine_version(tag: str, snapshot: str | None) -> str:
        """Convert an upstream tag to an Alpine version string.

        tag:      the upstream tag, for example v3.4.0 or v3.4.0-rc1.
        snapshot: the commit date for an untagged commit, or None.
        """
        ver = re.sub(r"^v", "", tag)
        ver = re.sub(r"-rc(\d+)$", r"_rc\1", ver)
        return f"{ver}_git{snapshot}" if snapshot else ver

    def shell_vars(self) -> dict[str, str]:
        """The variables that the APKBUILD files read."""
        p = self.env_prefix
        return {f"{p}_COMMIT": self.commit, f"{p}_VER": self.version,
                f"{p}_SNAP": self.date}


def upstream_sources() -> list[UpstreamSource]:
    """The two DAHDI sources, with refs from the environment if set."""
    return [
        UpstreamSource("dahdi-linux", "https://github.com/asterisk/dahdi-linux",
                       os.environ.get("DAHDI_LINUX_REF") or "master"),
        UpstreamSource("dahdi-tools", "https://github.com/asterisk/dahdi-tools",
                       os.environ.get("DAHDI_TOOLS_REF") or "master"),
    ]


# ---------------------------------------------------------------------------
# Alpine releases and kernels
# ---------------------------------------------------------------------------

def supported_branches(today: dt.date | None = None) -> list[str]:
    """The Alpine branches that are not at end of life, and edge.

    Set ALPINE_BRANCHES (for example "v3.23 edge") to use a fixed list.
    today: the date to compare with, or None for the current date.
    Returns branch names such as "v3.23", newest first, then "edge".
    """
    if os.environ.get("ALPINE_BRANCHES"):
        return os.environ["ALPINE_BRANCHES"].split()
    today = today or dt.date.today()
    data = json.loads(fetch(RELEASES_URL))
    branches = []
    for rel in data["release_branches"]:
        name, eol = rel["rel_branch"], rel.get("eol_date")
        if name == "edge":
            continue
        if eol and dt.date.fromisoformat(eol) >= today:
            branches.append(name)
    return branches + ["edge"]


def kernel_versions(branch: str, arch: str) -> dict[str, str]:
    """Read the kernel package versions from an Alpine package index.

    branch: for example "v3.23" or "edge".
    arch:   for example "x86_64".
    Returns {flavor: "version-rN"} for each flavor in FLAVORS.
    """
    url = f"{MIRROR}/{branch}/main/{arch}/APKINDEX.tar.gz"
    with tarfile.open(fileobj=io.BytesIO(fetch(url))) as tar:
        index = tar.extractfile("APKINDEX").read().decode()
    wanted = {f"linux-{f}": f for f in FLAVORS}
    found: dict[str, str] = {}
    # Each record is a block of "K:value" lines with an empty line between.
    for record in index.split("\n\n"):
        fields = dict(line.split(":", 1) for line in record.splitlines() if ":" in line)
        flavor = wanted.get(fields.get("P", ""))
        if flavor:
            found[flavor] = fields["V"]
    return found


def docker_image(branch: str) -> str:
    """The Docker image for an Alpine branch, for example alpine:3.23."""
    return "alpine:edge" if branch == "edge" else f"alpine:{branch.lstrip('v')}"


# ---------------------------------------------------------------------------
# Build plan
# ---------------------------------------------------------------------------

def packaging_hash() -> str:
    """A hash of the packaging files, so that a change rebuilds all targets."""
    h = hashlib.sha256()
    for top in PACKAGING_PATHS:
        for path in sorted((ROOT / top).rglob("*")):
            if path.is_file() and "__pycache__" not in path.parts:
                h.update(str(path.relative_to(ROOT)).encode())
                h.update(path.read_bytes())
    return h.hexdigest()[:16]


@dataclass
class Target:
    """One Alpine branch on one architecture.

    kernels: {flavor: kernel package version}.
    """

    branch: str
    arch: str
    kernels: dict[str, str] = field(default_factory=dict)

    @property
    def key(self) -> str:
        """The state key, for example "v3.23/x86_64"."""
        return f"{self.branch}/{self.arch}"

    def inputs(self, sources: list[UpstreamSource], packaging: str) -> dict[str, str]:
        """All the inputs of this target. A change to one rebuilds it.

        sources:   the resolved upstream sources.
        packaging: the hash of the packaging files.
        """
        values = {f"linux-{f}": v for f, v in self.kernels.items()}
        values.update({s.name: s.commit for s in sources})
        values["packaging"] = packaging
        return values

    def matrix_entry(self) -> dict[str, str]:
        """The GitHub Actions matrix entry for this target."""
        return {"branch": self.branch, "arch": self.arch,
                "runner": RUNNERS[self.arch], "platform": PLATFORMS[self.arch],
                "image": docker_image(self.branch)}


def current_state(sources: list[UpstreamSource]) -> tuple[dict, list[Target]]:
    """Find the inputs of every target now.

    sources: the resolved upstream sources.
    Returns the state document {"targets": {key: inputs}} and the targets.
    """
    targets = []
    for branch in supported_branches():
        for arch in ARCHES:
            kernels = kernel_versions(branch, arch)
            if set(kernels) == set(FLAVORS):
                targets.append(Target(branch, arch, kernels))
            else:
                print(f"skip {branch}/{arch}: no kernel for "
                      f"{sorted(set(FLAVORS) - set(kernels))}", file=sys.stderr)
    packaging = packaging_hash()
    state = {"targets": {t.key: t.inputs(sources, packaging) for t in targets}}
    return state, targets


def changed_targets(old: dict, new: dict, targets: list[Target]) -> list[Target]:
    """Select the targets whose inputs changed.

    old:     the published state, or {} when there is none.
    new:     the current state.
    targets: all current targets.
    """
    old_targets = old.get("targets", {})
    return [t for t in targets if old_targets.get(t.key) != new["targets"][t.key]]


def packages_for_changes(files: list[str]) -> list[str]:
    """Select the packages to build for a list of changed files.

    files: paths from the repository root.
    Returns the package names, or [] to build all packages. A change
    outside the package directories (scripts, workflows) builds all.
    """
    selected: list[str] = []
    for name in files:
        prefix = next((p for p in PACKAGE_DIRS if name.startswith(p)), None)
        if prefix is None:
            return []
        selected += [p for p in PACKAGE_DIRS[prefix] if p not in selected]
    return selected


def load_state(location: str | None) -> dict:
    """Read the published state from a file path or an HTTPS URL.

    location: the path or URL, or None.
    Returns {} if there is no published state.
    """
    if not location:
        return {}
    try:
        if location.startswith("https://"):
            return json.loads(fetch(location))
        return json.loads(Path(location).read_text())
    except (OSError, ValueError) as err:
        print(f"no published state at {location}: {err}", file=sys.stderr)
        return {}


def write_outputs(values: dict[str, str]) -> None:
    """Write step outputs for GitHub Actions, or print them locally."""
    out = os.environ.get("GITHUB_OUTPUT")
    lines = []
    for key, value in values.items():
        lines.append(f"{key}<<__EOF__\n{value}\n__EOF__")
    text = "\n".join(lines) + "\n"
    if out:
        with open(out, "a") as fh:
            fh.write(text)
    else:
        sys.stdout.write(text)


def built_targets(out_dir: Path) -> set[str]:
    """The targets that have packages in a build output directory.

    out_dir: the directory with <branch>/dahdi/<arch>/*.apk.
    Returns state keys such as "v3.23/x86_64".
    """
    return {f"{apk.parts[-4]}/{apk.parts[-2]}"
            for apk in out_dir.glob("*/dahdi/*/*.apk")}


def merge_state(old: dict, new: dict, built: set[str]) -> dict:
    """Combine the published state and the planned state.

    A target that built gets its new inputs. A target that did not build
    keeps its old inputs (or has none), so that the next run builds it
    again. A target that is no longer supported is dropped.
    old:   the published state, or {}.
    new:   the state that the plan wrote.
    built: the keys of the targets that built.
    """
    old_targets = old.get("targets", {})
    merged = {}
    for key, inputs in new["targets"].items():
        if key in built:
            merged[key] = inputs
        elif key in old_targets:
            merged[key] = old_targets[key]
    return {"targets": merged}


def cmd_merge_state(args: argparse.Namespace) -> None:
    """Write the state to publish, from the plan and the build output."""
    built = built_targets(Path(args.out))
    if not built:
        sys.exit("no packages were built")
    merged = merge_state(load_state(args.old), load_state(args.new), built)
    Path(args.write).write_text(json.dumps(merged, indent=2, sort_keys=True) + "\n")
    print("published targets: " + ", ".join(sorted(built)))


def cmd_upstream(args: argparse.Namespace) -> None:
    """Print the upstream versions as shell variable assignments."""
    for src in upstream_sources():
        for key, value in src.resolve().shell_vars().items():
            print(f"{key}={value}")


def cmd_plan(args: argparse.Namespace) -> None:
    """Write the build matrix, the versions and the new state."""
    sources = [s.resolve() for s in upstream_sources()]
    new, targets = current_state(sources)
    selected = targets if args.all else changed_targets(load_state(args.state), new, targets)

    env = {}
    for src in sources:
        env.update(src.shell_vars())
    packages = []
    if args.changed_files:
        packages = packages_for_changes(Path(args.changed_files).read_text().split())
    Path(args.state_out).write_text(json.dumps(new, indent=2, sort_keys=True) + "\n")
    write_outputs({
        "packages": " ".join(packages),
        "matrix": json.dumps({"include": [t.matrix_entry() for t in selected]}),
        "count": str(len(selected)),
        "upstream_env": "\n".join(f"{k}={v}" for k, v in env.items()),
        "summary": "\n".join(
            [f"- {s.name} {s.version} ({s.commit[:10]})" for s in sources]
            + [f"- {t.key}: " + ", ".join(f"linux-{f} {v}" for f, v in t.kernels.items())
               for t in selected]),
    })


def main() -> None:
    """Parse the command line and run a command."""
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("upstream", help="print upstream versions").set_defaults(func=cmd_upstream)
    plan = sub.add_parser("plan", help="write the build matrix")
    plan.add_argument("--state", help="path or URL of the published state.json")
    plan.add_argument("--state-out", default="state.json", help="where to write the new state")
    plan.add_argument("--all", action="store_true", help="build every target")
    plan.add_argument("--changed-files",
                      help="a file that lists the changed paths: build only their packages")
    plan.set_defaults(func=cmd_plan)
    merge = sub.add_parser("merge-state", help="write the state to publish")
    merge.add_argument("--old", help="the published state.json")
    merge.add_argument("--new", required=True, help="the state.json of the plan")
    merge.add_argument("--out", required=True, help="the build output directory")
    merge.add_argument("--write", required=True, help="where to write the result")
    merge.set_defaults(func=cmd_merge_state)
    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
