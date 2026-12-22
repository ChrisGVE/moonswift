#!/usr/bin/env bash
# Install the programs that MoonSwift's integration tests drive for real:
# neovim and lua-language-server. Without them those tests are skipped, silently.
#
# Uses each project's own release, pinned by version and SHA-256. Homebrew is not
# an option: it has no Intel binaries any more and compiles neovim from source,
# which takes over an hour and then fails.
#
# Usage: ci-install-test-tools.sh <install-dir>
# On GitHub Actions the two programs are added to PATH for the following steps.
set -euo pipefail

dest="${1:?usage: $0 <install-dir>}"

nvim_version=0.13.0
luals_version=3.19.4

case "$(uname -m)" in
  arm64)
    nvim_arch=arm64
    nvim_sha=e7370c530d093f0e3091fb49a0251f541bfa2dcadc09f39acc78521e0f011c47
    luals_arch=arm64
    luals_sha=989887857042ee424e0685f2c75cf0081e4e939a56ffcbac4b4a393988066993
    ;;
  x86_64)
    nvim_arch=x86_64
    nvim_sha=3762e9267659514fd361f3bed754be47ac28b416c4fa83098c88ff2a286eee79
    luals_arch=x64
    luals_sha=3072a274b6b912a3b5c683d908f54d25be24b09df89a2f4eef39376766087bd4
    ;;
  *)
    echo "unsupported architecture: $(uname -m)" >&2
    exit 1
    ;;
esac

# fetch <url> <sha256> <directory>: download, verify, unpack.
fetch() {
  local archive="$dest/$(basename "$1")"
  mkdir -p "$3"
  curl --fail --silent --show-error --location --retry 3 --output "$archive" "$1"
  echo "$2  $archive" | shasum -a 256 --check
  tar -xzf "$archive" -C "$3"
  rm "$archive"
}

mkdir -p "$dest"
fetch "https://github.com/neovim/neovim/releases/download/v$nvim_version/nvim-macos-$nvim_arch.tar.gz" \
  "$nvim_sha" "$dest/nvim"
fetch "https://github.com/LuaLS/lua-language-server/releases/download/$luals_version/lua-language-server-$luals_version-darwin-$luals_arch.tar.gz" \
  "$luals_sha" "$dest/luals"

nvim_bin="$dest/nvim/nvim-macos-$nvim_arch/bin"
luals_bin="$dest/luals/bin"
"$nvim_bin/nvim" --version | head -1
"$luals_bin/lua-language-server" --version

if [ -n "${GITHUB_PATH:-}" ]; then
  printf '%s\n' "$nvim_bin" "$luals_bin" >> "$GITHUB_PATH"
fi
