# Build the OpenBSD runtime libraries with the cross-built compiler.
{ pkgs, bootstrapTools }:
let
  inherit (pkgs) lib buildPackages;
  mkStdenv =
    libraries:
    import ./bootstrap.nix {
      inherit lib;
      inherit (native) config;
      localSystem = pkgs.stdenv.hostPlatform;
      bootstrapTools = bootstrapTools // libraries;
    };

  # Filtering the BSD source trees only requires rsync on the build machine.
  # Keep those inputs out of the native bootstrap until rsync can be built.
  sourceTools = { inherit (buildPackages) runCommand rsync; };
  # libxcrypt itself needs Perl.
  bootstrapPerl =
    perl5:
    let
      perl = perl5.override {
        enableCrypt = false;
        self = perl;
      };
    in
    perl;
  overrides = final: prev: {
    inherit (bootstrapTools) bashNonInteractive coreutils;
    fetchurl = final.stdenv.fetchurlBoot;
    perl = bootstrapPerl prev.perl5;
    python3Minimal = prev.python3Minimal.overrideAttrs (old: {
      allowedReferences = old.allowedReferences ++ [ (lib.getLib bootstrapTools.libunwind) ];
      meta = old.meta // {
        platforms = old.meta.platforms ++ [ "x86_64-openbsd" ];
      };
    });
    # CMake's bundled libarchive needs iconv.
    cmakeMinimal = prev.cmakeMinimal.overrideAttrs (old: {
      buildInputs = old.buildInputs ++ [ final.libiconv ];
    });
    openbsd = prev.openbsd.overrideScope (
      _: old: {
        inherit (pkgs.openbsd) source;
        mkDerivation = old.mkDerivation.override sourceTools;
      }
    );
    netbsd = prev.netbsd.overrideScope (
      _: old: {
        inherit (pkgs.netbsd) source;
        mkDerivation = old.mkDerivation.override sourceTools;
        # OpenBSD already provides fts in libc.
        install = old.install.override { fts = null; };
      }
    );
    stdenvNoLibc =
      (final.mkStdenvNoLibs (mkStdenv {
        compiler-rt = builtinsRt;
        libcxx = null;
        libunwind = null;
      })).override
        (old: {
          cc = old.cc.override { extraPackages = [ builtinsRt ]; };
        });
  };

  mkPackages =
    tools: overrides:
    import ../../.. {
      localSystem = pkgs.stdenv.hostPlatform.system;
      config.configurePlatformsByDefault = true;
      stdenvStages =
        {
          config,
          localSystem,
          overlays,
          ...
        }:
        let
          seed = import ./bootstrap.nix {
            inherit lib config localSystem;
            bootstrapTools = tools;
          };
        in
        [
          (_: {
            inherit config overlays;
            stdenv = seed.override {
              inherit overrides;
              extraNativeBuildInputs = [
                tools.patchelf
                ./fix-libtool.sh
              ];
            };
          })
        ];
    };

  native = mkPackages bootstrapTools overrides;
  buildTools = {
    cmake = native.cmakeMinimal;
    python3 = native.python3Minimal;
    ninja = native.ninja.override {
      python3 = native.python3Minimal;
      buildDocs = false;
      re2c = native.re2c.override { python3 = native.python3Minimal; };
    };
  };

  mkRuntime =
    name: args:
    native.llvmPackages.${name}.override (
      buildTools
      // {
        # Reuse the filtered LLVM sources already prepared for the cross build.
        monorepoSrc = null;
        src = pkgs.llvmPackages.${name}.src;
      }
      // args
    );

  # libc needs compiler builtins. Rebuild them with libc for C++ TLS.
  compilerRt =
    extra:
    mkRuntime "compiler-rt-no-libc" (
      {
        inherit (bootstrapTools) libcxx;
        withAtomics = false;
      }
      // extra
    );
  builtinsRt = compilerRt { stdenv = native.mkStdenvNoLibs native.stdenv; };
  inherit (native.openbsd) libc;
  compiler-rt = compilerRt {
    stdenv = mkStdenv {
      inherit libc;
      compiler-rt = builtinsRt;
      libunwind = null;
      libcxx = null;
    };
    devExtraCmakeFlags = map (name: lib.cmakeBool "COMPILER_RT_BUILD_${name}" false) [
      "SANITIZERS"
      "PROFILE"
      "CTX_PROFILE"
    ];
  };
  # config.guess would look for arch in the base system.
  target = lib.cmakeFeature "LLVM_DEFAULT_TARGET_TRIPLE" native.stdenv.hostPlatform.config;
  libunwind =
    (mkRuntime "libunwind" {
      stdenv = mkStdenv {
        inherit libc compiler-rt;
        libcxx = null;
        libunwind = null;
      };
      devExtraCmakeFlags = [
        target
        "-DLIBUNWIND_INSTALL_INCLUDE_DIR=include"
      ];
    }).overrideAttrs
      (old: {
        sourceRoot = old.src.name;
        patchFlags = [ "-p0" ];
        patches = (old.patches or [ ]) ++ [
          # Match OpenBSD ports devel/llvm/21 for IBT landing pads.
          ./libunwind-openbsd-cet.patch
          ./libunwind-resume-test.patch
        ];
        postPatch = (old.postPatch or "") + ''
          cd runtimes
        '';
        doCheck = true;
        checkTarget = "check-unwind";
        preConfigure = (old.preConfigure or "") + ''
          cmakeFlagsArray+=("-DLLVM_LIT_ARGS=-sv -j$NIX_BUILD_CORES")
        '';
      });
  libcxx = mkRuntime "libcxx" {
    inherit libunwind;
    stdenv = mkStdenv {
      inherit libc compiler-rt libunwind;
      libcxx = null;
    };
    devExtraCmakeFlags = [ target ];
  };
  libraries = {
    inherit
      libc
      compiler-rt
      libunwind
      libcxx
      ;
  };
  inherit
    (import ./toolchain.nix {
      inherit pkgs mkPackages buildTools;
      tools = bootstrapTools // libraries;
      previous = native;
    })
    toolchain
    compilerLibraries
    ;
in
{
  runtimes = libraries // {
    inherit builtinsRt;
    stdenv = mkStdenv libraries;
  };
  inherit toolchain;
  native = import ./native.nix {
    inherit
      pkgs
      bootstrapTools
      mkPackages
      bootstrapPerl
      builtinsRt
      compilerLibraries
      ;
    tools = bootstrapTools // libraries // { inherit (toolchain) clang bintools; };
    previous = native;
  };
}
