# Build and packaging

Run `python3 scripts/build.py --help` and `python3 scripts/package.py --help` for current flags.

## Prerequisites

For Nix installation, see [nix.md](nix.md).

- **Hardware / OS:** Apple Silicon (`arm64`), macOS 15.6+ with full Xcode 26 (`xcode-select`) and
  the Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`). App deployment target is
  macOS 15.0 (lock-screen extension activates on macOS 26+).
- **Homebrew renderer deps:** `brew install quickjs-ng libpng brotli lz4 nlohmann-json argparse`
- **Build tools:** `brew install rustup python cmake ninja pkg-config xcodegen` (Python 3.11+,
  Rust toolchain pinned by `Renderer/rust-toolchain.toml`).
- **Optional:** `brew install ccache`. When it is installed, the scripts reuse compiled C++ engine
  objects between build variants and worktrees. Build trees configured before it was installed need
  one clean configure to pick it up; `CCACHE_DISABLE=1` turns it off.

Quick start:

```sh
python3 scripts/build.py --configuration Release
python3 scripts/package.py --configuration Release --install
```

### Build output

Xcode normally puts derived data and the built app in `build/`. On macOS, checkouts on a
different volume from your home directory use a private subdirectory under
`~/Library/Caches/WallpaperMachine/DerivedData/`. This keeps the test host and its live
result bundle on the home volume. Finished test bundles return to `artifacts/tests/`.

Set `WALLPAPER_MACHINE_BUILD_DIR` to choose a **parent** for these private directories.
Each checkout gets a separate subdirectory so cleanup or packaging in one checkout
cannot pick up another checkout's app. Use the same setting for building, testing,
packaging and cleanup. The renderer always builds into `Renderer/target/` so Xcode and
the Swift bindings use the same library.

### Release signing

Published releases are signed with Developer ID (`DT6YQU64FF`), hardened runtime, secure
timestamp, and notarized/stapled on both the `.app` and `.dmg`. The designated requirement pins
team ID `DT6YQU64FF` (not a specific leaf certificate) so macOS preserves Keychain, System Audio,
and Apple Events permissions across updates.
