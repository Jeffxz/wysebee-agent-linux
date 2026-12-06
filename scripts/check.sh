#!/usr/bin/env bash
# Everything must pass, every time: the tests, clippy with no warning, and 100% of
# agent-core's lines covered. Run it before every commit.
#
#   ./scripts/check.sh            here (Linux; a Mac runs the same tests)
#   ./scripts/check.sh --docker   in a Linux container, from a Mac
#   ./scripts/check.sh --armv7    every test on 32-bit ARM: cross-built with cargo-zigbuild
#                                 (scripts/build_linux.sh says what it needs), run in an
#                                 emulated armv7 Linux container (Docker with QEMU)
#
# Nothing is excluded from the coverage rule: cover new code with a real test, never with an
# exclusion. agent-cli (the command line) is built, linted and its own tests run, but not
# measured: it is the real Options, systemd and printing, over the core.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:$PATH"   # a Mac's Homebrew rustup is keg-only
cd "$REPO_ROOT"

if [[ "${1:-}" == "--docker" ]]; then
  # As an ordinary account, as on a real machine and in CI: root may delete what the tests
  # lock against the agent.
  exec docker run --rm -v "$REPO_ROOT":/src -w /src -v wysebee-agent-cargo-check:/cargo rust:1 bash -c '
    set -e
    rustup component add clippy llvm-tools-preview >/dev/null 2>&1
    useradd -m tester && mkdir -p /cargo && chown tester /cargo
    su tester -c "export PATH=/usr/local/cargo/bin:\$PATH CARGO_HOME=/cargo RUSTUP_HOME=/usr/local/rustup CARGO_TARGET_DIR=/cargo/target CARGO_BUILD_JOBS=2
      (cargo llvm-cov --version >/dev/null 2>&1 || cargo install cargo-llvm-cov --locked >/dev/null) && ./scripts/check.sh"'
fi

if [[ "${1:-}" == "--armv7" ]]; then
  # The tests, built for 32-bit ARM, run where they would on a real one: in a Debian armv7
  # container, as an ordinary account (root may delete what the tests lock against the
  # agent), with ps (the tests check a killed program is gone).
  target=armv7-unknown-linux-musleabihf
  cargo zigbuild --help >/dev/null 2>&1 || { echo "--armv7 needs cargo-zigbuild and Zig (see scripts/build_linux.sh)." >&2; exit 1; }
  echo "== tests, built for $target"
  # Where the list of test binaries goes: on a fresh checkout the build has not made it yet.
  mkdir -p "target/$target"
  cargo zigbuild --tests --locked --workspace --target "$target" --message-format=json \
    | python3 -c 'import json, sys
for line in sys.stdin:
    try: m = json.loads(line)
    except ValueError: continue
    if m.get("reason") == "compiler-artifact" and m.get("executable") and m["profile"]["test"]: print(m["executable"])' \
    > "target/$target/tests.txt"
  echo "== tests, run on armv7 ($(wc -l < "target/$target/tests.txt" | tr -d ' ') binaries)"
  exec docker run --rm --platform linux/arm/v7 -v "$REPO_ROOT":"$REPO_ROOT" -w "$REPO_ROOT" debian:bookworm-slim bash -c '
    apt-get update -qq >/dev/null && apt-get install -qq -y procps >/dev/null 2>&1
    uname -m
    exec setpriv --reuid=1000 --regid=1000 --clear-groups env HOME=/tmp bash -c "
      fail=0
      while read -r t; do
        \"\$t\" -q || fail=1
      done < target/'"$target"'/tests.txt
      [ \$fail = 0 ] && echo \"All green on armv7.\"
      exit \$fail"'
fi

if ! cargo llvm-cov --version >/dev/null 2>&1; then
  echo "cargo-llvm-cov is needed: cargo install cargo-llvm-cov" >&2
  exit 1
fi

echo "== clippy"
cargo clippy --workspace --all-targets -- -D warnings

echo "== tests"
cargo test --workspace

echo "== coverage (agent-core, 100% of lines)"
cargo llvm-cov -p agent-core --show-missing-lines --fail-uncovered-lines 0
# (--fail-uncovered-lines, not --fail-under-lines: the TOTAL row counts each test binary's
# own copy of a function, so it stays under 100% even when every line is run.)

echo "== the installer (sh -n)"
sh -n scripts/install.sh

echo "All green."
