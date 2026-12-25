#!/usr/bin/env python3
"""Write the notices of the third-party code compiled into MoonSwift.

Location: scripts/generate-third-party-notices.py
Role: Collects the license texts that must accompany the released archives
      (issue 36). Nothing is listed by hand except what a package forgets to
      ship, so a new dependency shows up here without further work.

Where the texts come from:
  - Rust crates: `cargo metadata`, limited to the crates linked into the shim
    on macOS. Build scripts and procedural macros run at build time only, so
    they are left out.
  - Rust standard library: the notices that come with the toolchain.
  - Swift packages: the checkouts in .build/checkouts, for every package in
    Package.resolved.
  - Code copied into this repository, or nested inside a dependency without a
    license file of its own: the VENDORED and NESTED tables below.
  - Packages that ship no license text: scripts/third-party-licenses/.

The script fails when a component has no license text. That is deliberate: a
release must not go out with an incomplete file.

Usage:
  scripts/generate-third-party-notices.py --scope {shim,all} --output FILE

  shim  the Rust code alone, for CRatatuiFFI.xcframework.zip
  all   everything in the mswift program (needs a resolved Swift package)
"""

import argparse
import html
import json
import pathlib
import re
import subprocess
import sys
from dataclasses import dataclass, field

ROOT = pathlib.Path(__file__).resolve().parent.parent
SHIM = ROOT / "rust" / "ratatui-ffi"
CHECKOUTS = ROOT / ".build" / "checkouts"
SUPPLIED = ROOT / "scripts" / "third-party-licenses"

RUST_TARGETS = ("aarch64-apple-darwin", "x86_64-apple-darwin")
LICENSE_FILE = re.compile(r"^(un)?licen[cs]e|^copying|^copyright|^notice", re.IGNORECASE)

# Code copied into this repository: name, source, file that holds the license.
VENDORED = (
    ("luacheck", "https://github.com/lunarmodules/luacheck",
     "Sources/MoonSwiftCore/Vendor/luacheck/NOTICE"),
    ("MessagePack.swift", "https://github.com/a2/MessagePack.swift",
     "Sources/MoonSwiftCore/Vendor/MessagePackValue/NOTICE"),
    ("tree-sitter-toml", "https://github.com/ikatyang/tree-sitter-toml",
     "Sources/CTreeSitterTOML/LICENSE"),
    ("tree-sitter-yaml", "https://github.com/ikatyang/tree-sitter-yaml",
     "Sources/CTreeSitterYAML/LICENSE"),
)

# Code nested inside a Swift package that the package's own license file does
# not cover: name, source, file, and the pattern of the notice in that file
# (None when the whole file is the license).
NESTED = (
    ("Lua", "https://www.lua.org",
     CHECKOUTS / "LuaSwift/Sources/CLua/include/lua.h",
     r"/\*{20,}\n(\* Copyright \(C\).*?)\n\*{20,}/"),
    ("toml++", "https://github.com/marzer/tomlplusplus",
     CHECKOUTS / "TOMLKit/Sources/CTOML/Sources/toml.hpp",
     r"\n(// MIT License\n.*?)\n//-{20,}"),
    ("ICU headers (in tree-sitter)", "https://icu.unicode.org",
     CHECKOUTS / "tree-sitter/lib/src/unicode/LICENSE", None),
    ("LibYAML (in Yams)", "https://github.com/yaml/libyaml",
     SUPPLIED / "libyaml.txt", None),
)

# License texts the notices of the Rust standard library refer to.
RUST_STD_TEXTS = ("Apache-2.0", "MIT", "Unicode-3.0", "LLVM-exception", "BSD-2-Clause")


@dataclass
class Component:
    name: str
    version: str
    source: str
    texts: list = field(default_factory=list)

    @property
    def label(self):
        return f"{self.name} {self.version}".strip()


def run(*command, cwd=ROOT):
    return subprocess.run(command, cwd=cwd, check=True, capture_output=True, text=True).stdout


def read(path):
    return path.read_text(encoding="utf-8")


def license_texts(folder, name):
    """The license files at the top of `folder`, or the text we supply instead."""
    files = sorted(p for p in folder.iterdir() if p.is_file() and LICENSE_FILE.match(p.name))
    if not files and (SUPPLIED / f"{name}.txt").is_file():
        files = [SUPPLIED / f"{name}.txt"]
    return [read(p) for p in files]


def linked_crates():
    """The crates linked into the shim, for both architectures."""
    found = {}
    for target in RUST_TARGETS:
        metadata = json.loads(run(
            "cargo", "metadata", "--locked", "--format-version", "1",
            "--features", "swift_ffi", "--filter-platform", target, cwd=SHIM))
        packages = {p["id"]: p for p in metadata["packages"]}
        nodes = {n["id"]: n for n in metadata["resolve"]["nodes"]}
        pending = [metadata["resolve"]["root"]]
        seen = set()
        while pending:
            identifier = pending.pop()
            package = packages[identifier]
            is_macro = any("proc-macro" in t["kind"] for t in package["targets"])
            if identifier in seen or is_macro:
                continue
            seen.add(identifier)
            found[identifier] = package
            pending += [
                d["pkg"] for d in nodes[identifier]["deps"]
                if any(k["kind"] is None for k in d["dep_kinds"])]
    return [
        Component(
            p["name"], p["version"], p["repository"] or "",
            license_texts(pathlib.Path(p["manifest_path"]).parent, p["name"]))
        for p in found.values()]


def rust_standard_library():
    docs = pathlib.Path(run("rustc", "--print", "sysroot", cwd=SHIM).strip()) / "share" / "doc"
    notices = next(iter(sorted(docs.glob("*/COPYRIGHT-library.html"))), None)
    if notices is None:
        sys.exit(f"error: no COPYRIGHT-library.html under {docs}")
    body = re.sub(r"<(head|style)\b.*?</\1>", "", read(notices), flags=re.DOTALL)
    lines = (line.strip() for line in html.unescape(re.sub(r"<[^>]+>", "", body)).splitlines())
    text = re.sub(r"\n{3,}", "\n\n", "\n".join(lines))
    licenses = [read(notices.parent / "licenses" / f"{n}.txt") for n in RUST_STD_TEXTS]
    version = run("rustc", "--version", cwd=SHIM).split()[1]
    return Component("Rust standard library", version, "https://www.rust-lang.org",
                     [text] + licenses)


def swift_packages():
    result = []
    for pin in json.loads(read(ROOT / "Package.resolved"))["pins"]:
        name = pin["location"].rstrip("/").split("/")[-1].removesuffix(".git")
        folder = CHECKOUTS / name
        if not folder.is_dir():
            sys.exit(f"error: {folder} is missing: run `swift package resolve` first")
        state = pin["state"]
        result.append(Component(
            name, state.get("version") or state["revision"][:12], pin["location"],
            license_texts(folder, name)))
    return result


def nested_code():
    result = []
    for name, source, path, pattern in NESTED:
        text = read(path)
        if pattern:
            match = re.search(pattern, text, re.DOTALL)
            if not match:
                sys.exit(f"error: no license notice found in {path}")
            text = re.sub(r"(?m)^(//|\*) ?", "", match.group(1))
        result.append(Component(name, "", source, [text]))
    return result


def vendored_code():
    result = []
    for name, source, path in VENDORED:
        text = read(ROOT / path)
        # Our own NOTICE files describe the copy first; the license follows.
        text = text.split("\n## License\n", 1)[-1]
        result.append(Component(name, "", source, [text]))
    return result


def render(components):
    """The list of components, then each distinct text once with its users."""
    components = sorted(components, key=lambda c: (c.name.lower(), c.version))
    users = {}
    for component in components:
        for text in component.texts:
            text = "\n".join(line.rstrip() for line in text.strip("\n").splitlines())
            labels = users.setdefault(" ".join(text.split()), (text, []))[1]
            if component.label not in labels:
                labels.append(component.label)
    out = ["THIRD-PARTY NOTICES", "",
           "MoonSwift itself is licensed under the Apache License 2.0; see LICENSE.",
           "This archive also contains the third-party code listed here. Where a",
           "component offers a choice of licenses, all the texts it ships are given.", ""]
    out += [f"  {c.label}" + (f" - {c.source}" if c.source else "") for c in components]
    for text, labels in users.values():
        out += ["", "=" * 78, "Applies to: " + ", ".join(labels), "=" * 78, "", text]
    return "\n".join(out) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--scope", choices=("shim", "all"), required=True)
    parser.add_argument("--output", type=pathlib.Path, required=True)
    arguments = parser.parse_args()

    components = linked_crates() + [rust_standard_library()]
    if arguments.scope == "all":
        components += swift_packages() + nested_code() + vendored_code()

    missing = [c.label for c in components if not any(t.strip() for t in c.texts)]
    if missing:
        sys.exit("error: no license text for " + ", ".join(missing)
                 + f"\nAdd it as {SUPPLIED.relative_to(ROOT)}/<name>.txt")
    arguments.output.write_text(render(components), encoding="utf-8")
    print(f"{arguments.output}: {len(components)} components")


if __name__ == "__main__":
    main()
