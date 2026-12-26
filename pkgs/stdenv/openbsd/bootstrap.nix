# Wrap the cross-built compiler for use on OpenBSD. Each stage supplies
# the runtimes it has built so far.
{
  lib,
  config,
  localSystem,
  bootstrapTools,
}:

let
  inherit (bootstrapTools)
    clang
    compiler-rt
    libunwind
    libcxx
    ;
  genericStdenv = import ../generic { defaultConfig = config; };
  common = {
    buildPlatform = localSystem;
    hostPlatform = localSystem;
    targetPlatform = localSystem;
    shell = lib.getExe' bootstrapTools.bashNonInteractive "bash";
    initialPath = import ../generic/common-path.nix { pkgs = bootstrapTools; };
    extraNativeBuildInputs = [ bootstrapTools.patchelf ];
    fetchurlBoot = import ../../build-support/fetchurl {
      inherit lib stdenvNoCC;
      inherit (bootstrapTools) curl;
      inherit (config) hashedMirrors rewriteURL;
    };
    preHook = ''
      export NIX_ENFORCE_PURITY=1
      export NIX_ENFORCE_NO_NATIVE=1

      # Map the per-build directory in __FILE__ and debug information.
      # Append after setup.sh exports the derivation's structured env.
      if [[ -n "''${NIX_BUILD_TOP:-}" ]]; then
        preHooks+=('export NIX_CFLAGS_COMPILE+=" -ffile-prefix-map=$NIX_BUILD_TOP=/build"')
      fi
    '';
  };

  stdenvNoCC = genericStdenv (
    common
    // {
      name = "stdenv-openbsd-bootstrap-nocc";
      cc = null;
    }
  );
  wrapperArgs = {
    inherit lib stdenvNoCC;
    inherit (bootstrapTools)
      libc
      coreutils
      gnugrep
      expand-response-params
      ;
    runtimeShell = common.shell;
    nativeTools = false;
    nativeLibc = false;
    propagateDoc = false;
  };
  bintools = lib.makeOverridable (import ../../build-support/bintools-wrapper) (
    wrapperArgs // { inherit (bootstrapTools) bintools; }
  );
  cc = lib.makeOverridable (import ../../build-support/cc-wrapper) (
    wrapperArgs
    // {
      inherit bintools;
      cc = clang;
      inherit libcxx;
      isClang = true;
      extraPackages = [ compiler-rt ] ++ lib.optional (libunwind != null) libunwind;

      # Match clangUseLLVM without pulling in the Linux compiler wrapper.
      nixSupport.cc-cflags = [
        "-rtlib=compiler-rt"
        "-Wno-unused-command-line-argument"
        "-B${lib.getLib compiler-rt}/lib"
      ]
      ++ lib.optional (libcxx == null) "-nostdlib++"
      ++ (
        if libunwind == null then
          [ "--unwindlib=none" ]
        else
          [
            "--unwindlib=libunwind"
            "-lunwind"
          ]
      );
      nixSupport.cc-ldflags = [
        "-L${lib.getLib compiler-rt}/lib"
      ]
      ++ lib.optional (libunwind != null) "-L${lib.getLib libunwind}/lib";
      extraBuildCommands = ''
        rsrc="$out/resource-root"
        mkdir "$rsrc"
        ln -s "${lib.getLib clang}/lib/clang/${lib.versions.major clang.version}/include" "$rsrc/include"
        ln -s "${lib.getLib compiler-rt}/lib" "$rsrc/lib"
        ln -s "${lib.getLib compiler-rt}/share" "$rsrc/share"
        echo "-resource-dir=$rsrc" >> "$out/nix-support/cc-cflags"
      '';
    }
  );
in
assert localSystem.system == "x86_64-openbsd";
genericStdenv (
  common
  // {
    name = "stdenv-openbsd-bootstrap";
    inherit cc;
  }
)
