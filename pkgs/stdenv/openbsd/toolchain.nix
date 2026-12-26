# Build the compiler and its libraries against the native OpenBSD runtimes.
{
  pkgs,
  mkPackages,
  buildTools,
  tools,
  previous,
}:
let
  inherit (pkgs) lib;
  native = mkPackages tools (
    final: prev: {
      inherit (tools) bashNonInteractive coreutils;
      inherit (previous)
        perl
        autoconf
        automake
        autoreconfHook
        ;
      fetchurl = final.stdenv.fetchurlBoot;

      # LLVM's lit runner needs psutil. Build wheels and ctypes with the same
      # interpreter, without pulling in the full Python package set.
      python3 =
        let
          python =
            (prev.python3Minimal.override {
              self = python;
              packageOverrides = _: previous: {
                # Run psutil's tests without optional pytest UI/worker plugins.
                psutil =
                  (previous.psutil.override {
                    pytest-instafail = null;
                    pytest-xdist = null;
                  }).overrideAttrs
                    (old: {
                      patches = (old.patches or [ ]) ++ [ ./psutil-openbsd-no-swap.patch ];
                      postPatch = old.postPatch + ''
                        substituteInPlace pyproject.toml \
                          --replace-fail '    "--instafail",' "" \
                          --replace-fail '    "-p instafail",' "" \
                          --replace-fail '    "-p xdist",' ""
                      '';
                    });
              };
              __splices = {
                pythonOnBuildForBuild = python;
                pythonOnBuildForHost = python;
                pythonOnBuildForTarget = python;
                pythonOnHostForHost = python;
                pythonOnTargetForTarget = python;
              };
            }).overrideAttrs
              (old: {
                buildInputs = old.buildInputs ++ [
                  final.zlib
                  final.libffi
                ];
                allowedReferences = old.allowedReferences ++ [
                  final.zlib
                  final.libffi
                  tools.libunwind
                ];
              });
        in
        python;
    }
  );

  # Use sources filtered on the build machine, just as for the runtimes.
  source = package: {
    monorepoSrc = null;
    inherit (package) src;
  };
  cross = pkgs.llvmPackages;
  clangPatch =
    rev: hash:
    pkgs.buildPackages.fetchpatch2 {
      url = "https://github.com/llvm/llvm-project/commit/${rev}.patch";
      stripLen = 1;
      inherit hash;
    };
  packages = (native.llvmPackages.override buildTools).overrideScope (
    final: prev: {
      buildLlvmPackages = final;
      tblgen = prev.tblgen.override (
        source cross.tblgen
        // {
          devExtraCmakeFlags = [ (lib.cmakeFeature "LLVM_HOST_TRIPLE" native.stdenv.hostPlatform.config) ];
        }
      );
      libllvm =
        (prev.libllvm.override (
          source (cross.libllvm.override { enablePolly = false; })
          // {
            python3 = native.python3;
            enablePolly = false;
            devExtraCmakeFlags = [
              "-DLLVM_TARGETS_TO_BUILD=X86"
              "-DLLVM_PARALLEL_LINK_JOBS=1"
              # An absolute build RPATH affects the build ID even after installation.
              "-DCMAKE_BUILD_RPATH_USE_ORIGIN=ON"
            ];
          }
        )).overrideAttrs
          (old: {
            patches = old.patches ++ [
              ./llvm-interpreter-roundeven.patch
              ./llvm-openbsd-orc-ibt.patch
              ./llvm-openbsd-wait-timeout.patch
            ];
            # llvm-config needs the real source and object roots during check-all.
            # Let ninja install rebuild it with stable paths after the tests.
            preInstall = (old.preInstall or "") + ''
              substituteInPlace tools/llvm-config/BuildVariables.inc \
                --replace-fail "''${NIX_BUILD_TOP:?}/" /build/
            '';
          });
      libclang = prev.libclang.override (
        source (cross.libclang.override { enableClangToolsExtra = false; })
        // {
          python3 = native.python3;
          extraPatches = [
            # Backport the OpenBSD static PIE and -no-pie driver fixes.
            (clangPatch "118efe7680bdc010ab984f8ae4505699f53bbca6" "sha256-xAtp+n1WHxDFysPRfbWR6PDqS6Do0uhCLlTJ0hvc8Mw=")
            (clangPatch "a2171756dd5d690faf30bafe63810d1dc6cdb342" "sha256-vA1QF10Ik4w5/O9r5AX3yR+Gv75Y2inmcwYyGlVwoDU=")
            ./clang-openbsd-lld-emulation.patch
          ];
          enableClangToolsExtra = false;
          devExtraCmakeFlags = [
            "-DLLVM_PARALLEL_LINK_JOBS=1"
            "-DCLANG_DEFAULT_LINKER=lld"
            "-DCMAKE_BUILD_RPATH_USE_ORIGIN=ON"
          ];
        }
      );
      lld = (prev.lld.override (source cross.lld)).overrideAttrs (old: {
        patches = old.patches ++ [ ./lld-openbsd-library-search.patch ];
      });
    }
  );
  inherit (packages) llvm lld;
  clang = packages.clang-unwrapped;
  bintools = packages.bintools-unwrapped;
in
{
  compilerLibraries = map lib.getLib (
    with native;
    [
      libffi
      libiconv
      libxml2
      zlib
    ]
  );
  toolchain = {
    inherit
      llvm
      clang
      lld
      bintools
      ;
    stdenv = import ./bootstrap.nix {
      inherit lib;
      inherit (native) config;
      localSystem = native.stdenv.hostPlatform;
      bootstrapTools = tools // {
        inherit clang bintools;
      };
    };
  };
}
