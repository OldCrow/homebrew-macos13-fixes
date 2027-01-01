# Patched for macOS 13 (Ventura) / Apple Clang 15 compatibility.
#
# atuin depends on the smolqlite crate (C++, built by cc-rs), which asks for
# `-std=c++23`. As of atuin 18.30.1 / smolqlite 0.1.3, Apple Clang 15 fails on:
#
#   - The flag itself: it spells the mode `-std=c++2b`.
#   - C++23 library features missing from the CLT 13 SDK libc++
#     (std::views::split, string_view <=>); Xcode 15.2's 14.2 SDK has them.
#   - Four language gaps: static_assert(false) in a discarded `if constexpr`
#     branch (P2593), aggregate CTAD for `Overloaded{...}` (P1816),
#     parenthesized aggregate init via optional::emplace (P0960), and a
#     leading requires-clause on a lambda, which Clang 15 misparses.
#
# Fix: build with Apple Clang against the Xcode SDK, target 13.3, and build a
# patched copy of smolqlite through [patch.crates-io]. A syntax-only sweep of
# every smolqlite source with these flags leaves no errors. (smolqlite 0.1.2
# also used std::format; 0.1.3 vendors fmt, so -fexperimental-library and
# libc++experimental are no longer needed.)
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
  url "https://github.com/atuinsh/atuin/releases/download/v18.30.1/source.tar.gz"
  sha256 "3d619744434ff009709b778b330b09fe3ac0535131871a517f1b301f79432120"
  license "MIT"
  head "https://github.com/atuinsh/atuin.git", branch: "main"

  depends_on "pkgconf" => :build
  depends_on "protobuf" => :build
  depends_on "rust" => :build

  on_macos do
    # The CLT 13 SDK's libc++ lacks std::views::split and others; Xcode's 14.2 SDK has them.
    depends_on xcode: :build
  end

  on_linux do
    depends_on "openssl@4"
  end

  # Must match the smolqlite version and checksum in atuin's Cargo.lock.
  resource "smolqlite" do
    url "https://static.crates.io/crates/smolqlite/smolqlite-0.1.3.crate"
    sha256 "b5edda9830c3171e0a0605ead595207f3302794fdb91333631154860eda032dc"
  end

  deny_network_access!

  def fetch
    system "cargo", "fetch", *std_cargo_fetch_args
  end

  def install
    # smolqlite needs std::to_chars, available from macOS 13.3, and cc-rs can
    # fall back to an 11.0 deployment target.
    if OS.mac?
      ENV["MACOSX_DEPLOYMENT_TARGET"] = if MacOS.version < "13.3"
        "13.3"
      else
        MacOS.version.to_s
      end
    end

    smol = buildpath/"vendor/smolqlite"
    smol.install resource("smolqlite")
    # Apple Clang 15 knows C++23 as c++2b.
    inreplace smol/"rust/build.rs", 'build.std("c++23");', 'build.std("c++2b");'
    # P2593: make the fallback static_asserts dependent on T.
    inreplace [smol/"lib/json.hpp", smol/"sqlextpp/include/sql3/value.hpp", smol/"sqlextpp/include/sql3/query.hpp"],
              "static_assert(false, ", "static_assert(sizeof(T) == 0, "
    # P1816: aggregate CTAD needs an explicit deduction guide.
    inreplace smol/"lib/algos.hpp", "  using Ts::operator()...;\n};\n",
              "  using Ts::operator()...;\n};\n\ntemplate <typename... Ts>\nOverloaded(Ts...) -> Overloaded<Ts...>;\n"
    inreplace smol/"lib/chunk_cache.cpp" do |s|
      # P0960: construct the aggregate explicitly instead of via emplace(args...).
      s.gsub! "recent_.emplace(GroupKey{group}, chunkId);",
              "recent_.emplace(RecentChunk{GroupKey{group}, chunkId});"
      # Clang 15 parses the lambda's parameter list as part of a leading
      # requires-clause; a trailing one is equivalent.
      s.gsub! "<typename T>\n        requires std::is_arithmetic_v<T>\n      (T number) -> auto {",
              "<typename T>(T number) -> auto\n        requires std::is_arithmetic_v<T>\n      {"
    end

    # Use the patched copy; point the lock entry at it without re-resolving anything else.
    inreplace "Cargo.toml", "[patch.crates-io]\n",
              "[patch.crates-io]\nsmolqlite = { path = \"vendor/smolqlite\" }\n"
    inreplace "Cargo.lock", <<~EOS, "name = \"smolqlite\"\nversion = \"0.1.3\"\n"
      name = "smolqlite"
      version = "0.1.3"
      source = "registry+https://github.com/rust-lang/crates.io-index"
      checksum = "b5edda9830c3171e0a0605ead595207f3302794fdb91333631154860eda032dc"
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
