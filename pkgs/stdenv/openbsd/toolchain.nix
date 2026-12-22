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
      ncurses = prev.ncurses.overrideAttrs (old: {
        # Match the versioned --host so configure recognizes a native build.
        configurePlatforms = [ ];
        configureFlags = old.configureFlags ++ [
          "--build=${final.stdenv.buildPlatform.config}${final.stdenv.cc.libc.version}"
        ];
      });
      libffi = prev.libffi.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ./libffi-openbsd-closures.patch ];
      });
      # Expect's package scope uses tcl-8_6 directly, bypassing the tcl alias.
      tcl-8_6 = prev.tcl-8_6.overrideAttrs (old: {
        postPatch = (old.postPatch or "") + ''
          # Patch the macros: autoreconf regenerates configure. LLD needs unversioned names.
          substituteInPlace unix/tcl.m4 \
            --replace-fail "SHARED_LIB_SUFFIX='\''${TCL_TRIM_DOTS}.so\''${SHLIB_VERSION}'" \
              "SHARED_LIB_SUFFIX='\''${VERSION}.so'" \
            --replace-fail 'TCL_LIB_VERSIONS_OK=nodots' 'TCL_LIB_VERSIONS_OK=ok' \
            --replace-fail "UNSHARED_LIB_SUFFIX='\''${TCL_TRIM_DOTS}.a'" \
              "UNSHARED_LIB_SUFFIX='\''${VERSION}.a'"
        '';
      });
      expect = prev.expect.overrideAttrs (old: {
        postPatch = (old.postPatch or "") + ''
          # OpenBSD declares ioctl in sys/ioctl.h and openpty in util.h.
          substituteInPlace exp_win.c \
            --replace-fail 'defined(__APPLE__) ||' 'defined(__APPLE__) || defined(__OpenBSD__) ||'
          substituteInPlace pty_termios.c \
            --replace-fail '#if defined(__APPLE__)' '#if defined(__APPLE__) || defined(__OpenBSD__)'
          # As with Tcl, LLD needs an unversioned name for -lexpect.
          substituteInPlace tclconfig/tcl.m4 \
            --replace-fail '.so.''${SHLIB_VERSION}' '.so'
        '';
      });
      dejagnu = prev.dejagnu.overrideAttrs (old: {
        postConfigure = (old.postConfigure or "") + ''
          # The native environment has uname, but no base-system arch command.
          substituteInPlace ../config.guess \
            --replace-fail "arch | sed 's/OpenBSD.//'" 'uname -m'
        '';
      });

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
                meta = old.meta // {
                  platforms = old.meta.platforms ++ [ "x86_64-openbsd" ];
                };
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
            ];
          }
        )).overrideAttrs
          (old: {
            patches = old.patches ++ [
              ./llvm-interpreter-roundeven.patch
              ./llvm-openbsd-orc-ibt.patch
              ./llvm-openbsd-wait-timeout.patch
            ];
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
