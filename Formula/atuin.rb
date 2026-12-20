# Patched for macOS 13 (Ventura) / Apple Clang 15 compatibility.
#
# atuin 18.29.0 depends on the smolqlite crate (C++, built by cc-rs), which
# asks for `-std=c++23` and uses std::format. Apple Clang 15 fails on both:
#
#   - It rejects `-std=c++23`; it spells the mode `-std=c++2b`.
#   - The CLT macOS 13 SDK libc++ hides <format>. Xcode 15.2's macOS 14.2 SDK
#     ships it as experimental: available with -fexperimental-library, gated
#     only on std::to_chars, which needs a macOS 13.3 deployment target. The
#     format_error vtable lives in the static libc++experimental.a.
#   - Three C++23 language features Clang implements only from 16/17:
#     static_assert(false) in a discarded `if constexpr` branch (P2593),
#     aggregate CTAD for `Overloaded{...}` (P1816), and parenthesized
#     aggregate init via optional::emplace (P0960).
#
# Fix: build with Apple Clang against the Xcode SDK, target 13.3, add
# -fexperimental-library, and build a patched copy of smolqlite through
# [patch.crates-io]. A syntax-only sweep of every smolqlite source with these
# flags leaves no errors. Homebrew LLVM is not an option without more work:
# superenv still passes the CLT 13 SDK, and smolqlite's own LLVM detection
# looks only in the Apple Silicon prefix and only when CXX is unset.
#
# Not Ventura-specific: any macOS with clang_build_version <= 1699 and no
# atuin bottle (Intel macOS) hits the same failure.
#
# Remove this formula once homebrew-core atuin builds with Apple Clang 15.
# Re-copy the core formula on every bump and re-check the smolqlite version
# in Cargo.lock.
class Atuin < Formula
  desc "Improved shell history for zsh, bash, fish and nushell"
  homepage "https://atuin.sh/"
  url "https://github.com/atuinsh/atuin/releases/download/v18.29.0/source.tar.gz"
  sha256 "c0d24bf2d9a6885be33b57a3c7ec878d82d697eabfb2eea9d2c2385cbcf8e938"
  license "MIT"
  head "https://github.com/atuinsh/atuin.git", branch: "main"

  depends_on "pkgconf" => :build
  depends_on "protobuf" => :build
  depends_on "rust" => :build

  on_macos do
    # Xcode's macOS 14.2 SDK carries the experimental <format>; the CLT 13 SDK does not.
    depends_on xcode: :build
  end

  on_linux do
    depends_on "openssl@4"
  end

  # Must match the smolqlite version and checksum in atuin's Cargo.lock.
  resource "smolqlite" do
    url "https://static.crates.io/crates/smolqlite/smolqlite-0.1.2.crate"
    sha256 "c8e327d0cd7b09889edd62fe8e6110ad80c6963a8b24ccd2dca70474620d90ff"
  end

  deny_network_access!

  def fetch
    system "cargo", "fetch", *std_cargo_fetch_args
  end

  def install
    # smolqlite's std::format needs std::to_chars, available from macOS 13.3,
    # and cc-rs can fall back to an 11.0 deployment target.
    if OS.mac?
      ENV["MACOSX_DEPLOYMENT_TARGET"] = if MacOS.version < "13.3"
        "13.3"
      else
        MacOS.version.to_s
      end
      ENV.append "CXXFLAGS", "-fexperimental-library"
    end

    smol = buildpath/"vendor/smolqlite"
    smol.install resource("smolqlite")
    # Apple Clang 15 knows C++23 as c++2b.
    inreplace smol/"rust/build.rs", 'build.std("c++23");', 'build.std("c++2b");'
    # std::format_error's vtable lives in libc++experimental.a; rustc runs the
    # final link and never sees -fexperimental-library, so name the library.
    if OS.mac?
      inreplace smol/"rust/build.rs", "        .compile(\"smolqlite\");\n",
                "        .compile(\"smolqlite\");\n    println!(\"cargo:rustc-link-lib=c++experimental\");\n"
    end
    # P2593: make the fallback static_asserts dependent on T.
    inreplace [smol/"lib/json.hpp", smol/"sqlextpp/include/sql3/value.hpp", smol/"sqlextpp/include/sql3/query.hpp"],
              "static_assert(false, ", "static_assert(sizeof(T) == 0, "
    # P1816: aggregate CTAD needs an explicit deduction guide.
    inreplace smol/"lib/algos.hpp", "  using Ts::operator()...;\n};\n",
              "  using Ts::operator()...;\n};\n\ntemplate <typename... Ts>\nOverloaded(Ts...) -> Overloaded<Ts...>;\n"
    # P0960: construct the aggregate explicitly instead of via emplace(args...).
    inreplace smol/"lib/chunk_cache.cpp", "recent_.emplace(GroupKey::Of(group), chunkId);",
              "recent_.emplace(RecentChunk{GroupKey::Of(group), chunkId});"

    # Use the patched copy; point the lock entry at it without re-resolving anything else.
    inreplace "Cargo.toml", "[patch.crates-io]\n",
              "[patch.crates-io]\nsmolqlite = { path = \"vendor/smolqlite\" }\n"
    inreplace "Cargo.lock", <<~EOS, "name = \"smolqlite\"\nversion = \"0.1.2\"\n"
      name = "smolqlite"
      version = "0.1.2"
      source = "registry+https://github.com/rust-lang/crates.io-index"
      checksum = "c8e327d0cd7b09889edd62fe8e6110ad80c6963a8b24ccd2dca70474620d90ff"
    EOS

    system "cargo", "install", *std_cargo_args(path: "crates/atuin")

    generate_completions_from_executable(bin/"atuin", "gen-completion", "--shell",
                                                      shells: [:bash, :zsh, :fish, :pwsh])
  end

  service do
    run [opt_bin/"atuin", "daemon", "start"]
    keep_alive true
    log_path var/"log/atuin.log"
    error_log_path var/"log/atuin.log"
  end

  test do
    # or `atuin init zsh` to setup the `ATUIN_SESSION`
    ENV["ATUIN_SESSION"] = "random"
    assert_match "autoload -U add-zsh-hook", shell_output("#{bin}/atuin init zsh")
    assert shell_output("#{bin}/atuin history list").blank?
  end
end
