# Patched for macOS 13 (Ventura) SDK compatibility.
#
# Boost 1.93.0's Fiber enables its macOS futex when
#   __MAC_OS_X_VERSION_MIN_REQUIRED >= MAC_OS_VERSION_14_4
# The macOS 13 SDK does not define MAC_OS_VERSION_14_4, so the preprocessor
# reads it as 0, the test is always true, and every Fiber source stops at
# "'os/os_sync_wait_on_address.h' file not found" (macOS 14.4 SDK header).
# b2 keeps building past the error, so the failure is far from the end of the
# log. The "No best alternative for boost_graph_parallel" line is harmless: it
# follows from --without-libraries=mpi.
#
# Fix: backport the upstream commit, which compares with the number 140400.
# Not Ventura-specific: any SDK older than 14.4 fails the same way.
#
# Remove this formula once homebrew-core ships a Boost release that contains
# boostorg/fiber@a9186d0546 (after 1.93.0) or adds the same backport.
class Boost < Formula
  desc "Collection of portable C++ source libraries"
  homepage "https://www.boost.org/"
  url "https://github.com/boostorg/boost/releases/download/boost-1.93.0/boost-1.93.0-b2-nodocs.tar.xz"
  sha256 "1baff5ff15cf3a36b09711761b2487bab4ad8a32b752419e60ea0c99ee04320f"
  license "BSL-1.0"
  compatibility_version 3
  head "https://github.com/boostorg/boost.git", branch: "master"

  livecheck do
    url "https://www.boost.org/users/download/"
    regex(/href=.*?boost[._-]v?(\d+(?:[._]\d+)+)\.t/i)
    strategy :page_match do |page, regex|
      page.scan(regex).map { |match| match.first.tr("_", ".") }
    end
  end

  depends_on "icu4c@79"
  depends_on "xz"
  depends_on "zstd"

  uses_from_macos "bzip2"

  on_linux do
    depends_on "zlib-ng-compat"
  end

  # Fiber: compare the deployment target with 140400 instead of
  # MAC_OS_VERSION_14_4, which SDKs older than 14.4 do not define.
  # -p2 maps the module's include/boost/... onto the release tarball's boost/...
  patch :p2 do
    url "https://github.com/boostorg/fiber/commit/a9186d0546274d44594de1b32bb4960cfae68756.patch?full_index=1"
    sha256 "e219fe88ee4321656a9ae058c3942d3f47c95fe2ff06f0868a8579ce51a7470c"
    type :backport
    resolves "https://github.com/boostorg/fiber/pull/366"
  end

  deny_network_access!

  def install
    # Force boost to compile with the desired compiler
    open("user-config.jam", "a") do |file|
      if OS.mac?
        file.write "using darwin : : #{ENV.cxx} ;\n"
      else
        file.write "using gcc : : #{ENV.cxx} ;\n"
      end
    end

    # libdir should be set by --prefix but isn't
    icu4c_prefix = dep("icu4c").opt_prefix
    bootstrap_args = %W[
      --prefix=#{prefix}
      --libdir=#{lib}
      --with-icu=#{icu4c_prefix}
    ]

    # Handle libraries that will not be built.
    without_libraries = ["python", "mpi"]

    # Boost.Log cannot be built using Apple GCC at the moment. Disabled
    # on such systems.
    without_libraries << "log" if ENV.compiler == :gcc

    bootstrap_args << "--without-libraries=#{without_libraries.join(",")}"

    # layout should be synchronized with boost-python and boost-mpi
    args = %W[
      --prefix=#{prefix}
      --libdir=#{lib}
      -d2
      -j#{ENV.make_jobs}
      --layout=system
      --user-config=user-config.jam
      install
      threading=multi
      link=shared,static
    ]

    # Boost is using "clang++ -x c" to select C compiler which breaks C++
    # handling in superenv. Using "cxxflags" and "linkflags" still works.
    # C++17 is due to `icu4c`.
    args << "cxxflags=-std=c++17"
    args << "cxxflags=-stdlib=libc++" << "linkflags=-stdlib=libc++" if ENV.compiler == :clang

    system "./bootstrap.sh", *bootstrap_args
    system "./b2", "headers"
    system "./b2", *args
  end

  test do
    (testpath/"test.cpp").write <<~CPP
      #include <boost/algorithm/string.hpp>
      #include <boost/iostreams/device/array.hpp>
      #include <boost/iostreams/device/back_inserter.hpp>
      #include <boost/iostreams/filter/zstd.hpp>
      #include <boost/iostreams/filtering_stream.hpp>
      #include <boost/iostreams/stream.hpp>

      #include <string>
      #include <iostream>
      #include <vector>
      #include <assert.h>

      using namespace boost::algorithm;
      using namespace boost::iostreams;
      using namespace std;

      int main()
      {
        string str("a,b");
        vector<string> strVec;
        split(strVec, str, is_any_of(","));
        assert(strVec.size()==2);
        assert(strVec[0]=="a");
        assert(strVec[1]=="b");

        // Test boost::iostreams::zstd_compressor() linking
        std::vector<char> v;
        back_insert_device<std::vector<char>> snk{v};
        filtering_ostream os;
        os.push(zstd_compressor());
        os.push(snk);
        os << "Boost" << std::flush;
        os.pop();

        array_source src{v.data(), v.size()};
        filtering_istream is;
        is.push(zstd_decompressor());
        is.push(src);
        std::string s;
        is >> s;

        assert(s == "Boost");

        return 0;
      }
    CPP
    system ENV.cxx, "test.cpp", "-std=c++17", "-o", "test", "-L#{lib}", "-lboost_iostreams",
                    "-L#{formula_opt_lib("zstd")}", "-lzstd"
    system "./test"
  end
end
