# nix-build pkgs/stdenv/openbsd/test.nix -A hello
# Requires an x86_64-openbsd builder in addition to x86_64-linux.
{
  pkgs ?
    (import ../../top-level/release-lib.nix { supportedSystems = [ ]; }).pkgsForCross
      (import ../../../lib).systems.examples.x86_64-openbsd
      "x86_64-linux",
  bootstrapTools ? import ./make-bootstrap-tools.nix { inherit pkgs; },
}:

let
  inherit (pkgs) buildPackages;
  stdenv = import ./bootstrap.nix {
    inherit (pkgs) lib config;
    localSystem = pkgs.stdenv.hostPlatform;
    inherit bootstrapTools;
  };

  inherit (import ./runtimes.nix { inherit pkgs bootstrapTools; }) runtimes toolchain;

  # Generate the setup hook on Linux, but run OpenBSD's env in the guest.
  versionCheckHook = buildPackages.versionCheckHook.override {
    inherit (bootstrapTools) coreutils;
  };
  hello = buildPackages.hello.override { inherit stdenv versionCheckHook; };
  # Run the same programs before and after replacing the cross-built compiler.
  # Keep the executables so their closures can be inspected independently.
  runtimeChecks = {
    strictDeps = true;
    dontUnpack = true;
    dontConfigure = true;
    disallowedRequisites = with bootstrapTools; [
      libc
      compiler-rt
      libunwind
      libcxx
    ];
    buildPhase = ''
      runHook preBuild
      test "$EUID" -ne 0
      unset LD_LIBRARY_PATH
      cat > divide.c <<'SRC'
      #include <stdint.h>
      int main(void) {
        volatile unsigned __int128 top = (unsigned __int128)1 << 96;
        volatile uint64_t bottom = (uint64_t)1 << 40;
        return top / bottom != (uint64_t)1 << 56;
      }
      SRC
      "$CC" -Wall -Werror divide.c -Wl,-Map,divide.map -o divide
      grep -F '${runtimes.compiler-rt}/lib/' divide.map | grep -F udivti3.c.o
      ./divide

      cat > thread.cc <<'SRC'
      #include <stdexcept>
      #include <thread>
      thread_local int value = 1;
      int main() {
        int result = 0;
        std::thread worker([&] {
          try { throw std::runtime_error("test"); }
          catch (const std::runtime_error&) { result = ++value; }
        });
        worker.join();
        return result != 2 || value != 1;
      }
      SRC
      "$CXX" -std=c++17 -Wall -Werror thread.cc -pthread -o thread
      ./thread
      LD_TRACE_LOADED_OBJECTS=1 ./thread > loaded
      grep -F '${runtimes.libc}/libexec/ld.so' loaded
      grep -F '${runtimes.libc}/lib/libc.so.' loaded
      grep -F '${runtimes.libcxx}/lib/libc++.so' loaded
      grep -F '${runtimes.libcxx}/lib/libc++abi.so' loaded
      grep -F '${runtimes.libunwind}/lib/libunwind.so' loaded
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      mkdir -p "$out/bin"
      cp divide thread "$out/bin/"
      runHook postInstall
    '';
  };

in
{
  inherit stdenv runtimes toolchain;

  # A distinct name forces the OpenBSD fetcher to produce its own output.
  fetch = stdenv.fetchurlBoot {
    name = "openbsd-bootstrap-${hello.src.name}";
    inherit (hello.src) urls;
    hash = hello.src.outputHash;
    derivationArgs.env.SSL_CERT_FILE = "${buildPackages.cacert}/etc/ssl/certs/ca-bundle.crt";
  };

  runtimeTest = runtimes.stdenv.mkDerivation (
    runtimeChecks
    // {
      name = "openbsd-native-runtimes";
    }
  );

  toolchainTest = toolchain.stdenv.mkDerivation (
    runtimeChecks
    // {
      name = "openbsd-native-toolchain";
      postBuild = ''
        "$CC" --version
        "$LD" --version
        test "$(${toolchain.llvm.dev}/bin/llvm-config --host-target)" = "${pkgs.stdenv.hostPlatform.config}"

        # Static executables default to PIE. Both spellings of the opt-out
        # must work with the native linker.
        "$CC" -static divide.c -o static
        "$READELF" -h static | grep 'Type:.*DYN'
        if "$READELF" -l static | grep INTERP; then exit 1; fi
        ./static
        for flag in -no-pie -nopie; do
          "$CC" "$flag" divide.c -o nopie
          "$READELF" -h nopie | grep 'Type:.*EXEC'
          ./nopie
        done

        # OpenBSD libraries need no unversioned symlink.
        echo 'int answer(void) { return 42; }' > answer.c
        echo 'int answer(void); int main(void) { return answer() != 42; }' > use.c
        "$CC" -fPIC -shared answer.c -o libanswer.so.1.0
        "$CC" use.c -L. -Wl,-rpath,"$PWD" -lanswer -o use
        ./use
      '';
    }
  );

  hello = hello.overrideAttrs (old: {
    preConfigure = (old.preConfigure or "") + ''
      test "$EUID" -ne 0
      unset LD_LIBRARY_PATH
      case ":$PATH:" in
        *:/bin:*|*:/usr/bin:*|*:/usr/local/bin:*) echo "unexpected PATH: $PATH" >&2; exit 1 ;;
      esac
      test "$(command -v "$CC")" = "${stdenv.cc}/bin/clang"
      test "$(command -v "$CXX")" = "${stdenv.cc}/bin/clang++"
      "$CC" --version
      cat > seed.c <<'SRC'
      #include <stdio.h>
      int main(void) { puts("seed C"); }
      SRC
      "$CC" -Wall -Werror seed.c -o seed-c
      ./seed-c | grep -Fx 'seed C'

      cat > seed.cc <<'SRC'
      #include <iostream>
      #include <stdexcept>
      int main() {
        try { throw std::runtime_error("seed C++"); }
        catch (const std::exception& e) { std::cout << e.what() << std::endl; }
      }
      SRC
      "$CXX" -Wall -Werror seed.cc -o seed-cxx
      ./seed-cxx | grep -Fx 'seed C++'
    '';
    postInstallCheck = (old.postInstallCheck or "") + ''
      LC_ALL=C "$out/bin/hello" | grep -Fx 'Hello, world!'
    '';
  });
}
