# First native stage. The compiler and tools run on OpenBSD, but were
# built on Linux. Sources for this stage are fetched by the Linux builder.
{
  lib,
  config,
  localSystem,
  bootstrapTools,
}:

let
  inherit (bootstrapTools) clang compiler-rt libunwind;
  genericStdenv = import ../generic { defaultConfig = config; };
  common = {
    buildPlatform = localSystem;
    hostPlatform = localSystem;
    targetPlatform = localSystem;
    shell = lib.getExe' bootstrapTools.bashNonInteractive "bash";
    initialPath = import ../generic/common-path.nix { pkgs = bootstrapTools; };
    extraNativeBuildInputs = [ bootstrapTools.patchelf ];
    fetchurlBoot = throw "The first OpenBSD stage requires prefetched sources";
    preHook = ''
      export NIX_ENFORCE_PURITY=1
      export NIX_ENFORCE_NO_NATIVE=1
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
      inherit (bootstrapTools) libcxx;
      isClang = true;
      extraPackages = [
        compiler-rt
        libunwind
      ];

      # Match clangUseLLVM without pulling in the Linux compiler wrapper.
      nixSupport.cc-cflags = [
        "-rtlib=compiler-rt"
        "-Wno-unused-command-line-argument"
        "-B${lib.getLib compiler-rt}/lib"
        "--unwindlib=libunwind"
        "-lunwind"
      ];
      nixSupport.cc-ldflags = [
        "-L${lib.getLib compiler-rt}/lib"
        "-L${lib.getLib libunwind}/lib"
      ];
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
