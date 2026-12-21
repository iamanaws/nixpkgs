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

  # Generate the setup hook on Linux, but run OpenBSD's env in the guest.
  versionCheckHook = buildPackages.versionCheckHook.override {
    inherit (bootstrapTools) coreutils;
  };
  hello = buildPackages.hello.override { inherit stdenv versionCheckHook; };
in
{
  inherit stdenv;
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
