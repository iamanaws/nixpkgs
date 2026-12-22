# Rebuild the shell and basic utilities before installing scripts that use them.
{
  pkgs,
  bootstrapTools,
  mkPackages,
  bootstrapPerl,
  builtinsRt,
  compilerLibraries,
  tools,
  previous,
}:
let
  inherit (pkgs) lib;
  common = final: {
    inherit (previous)
      perl
      autoconf
      automake
      autoreconfHook
      ;
    fetchurl = final.stdenv.fetchurlBoot;
  };
  # These two native build inputs run on OpenBSD. Pass the seed's bin path
  # explicitly so dependency splicing cannot select the Linux unpacker.
  seedXZ.bin = tools.xz.bin.outPath;
  compiler = mkPackages tools (
    final: prev:
    common final
    // {
      inherit (tools) bashNonInteractive coreutils;
      bashNative = prev.bashNonInteractive;
      coreutilsNative = prev.coreutils.override { xz = seedXZ; };
    }
  );
  shell = tools // {
    bashNonInteractive = compiler.bashNative;
    coreutils = compiler.coreutilsNative;
  };
  utilities = mkPackages shell (
    final: prev:
    common final
    // {
      inherit (shell) bashNonInteractive coreutils;
      perlNative = bootstrapPerl prev.perl5;
      # The XZ tests compare anonymous pipes. Build diff first using the seed XZ.
      diffutils = (prev.diffutils.override { xz = seedXZ; }).overrideAttrs (old: {
        patches = old.patches ++ [ ./diffutils-openbsd-pipes.patch ];
      });
      xz = prev.xz.overrideAttrs (old: {
        nativeCheckInputs = (old.nativeCheckInputs or [ ]) ++ [ final.diffutils ];
      });
      gnugrep = prev.gnugrep.overrideAttrs (old: {
        # Keep the regex and DFA case mappings consistent on OpenBSD.
        patches = old.patches ++ [ ./gnulib-openbsd-case-mapping.patch ];
      });
      gnutar = prev.gnutar.overrideAttrs (old: {
        patches = old.patches ++ [ ./gnutar-openbsd-fseeko.patch ];
      });
      gnumake = prev.gnumake.overrideAttrs (old: {
        # Without Perl, make check silently skips the regression suite.
        nativeCheckInputs = (old.nativeCheckInputs or [ ]) ++ [ final.perl ];
        patches = old.patches ++ [ ./gnumake-tests-shell.patch ];
      });
    }
  );
  nativeTools = shell // {
    inherit (utilities)
      diffutils
      findutils
      gnugrep
      gnused
      gawk
      gnumake
      gnutar
      gzip
      bzip2
      xz
      patch
      patchelf
      file
      expand-response-params
      ;
    perl = utilities.perlNative;
    curl = utilities.curlMinimal.override {
      gssSupport = false;
      scpSupport = false;
    };
  };
  base = import ./bootstrap.nix {
    inherit lib;
    inherit (previous) config;
    localSystem = pkgs.stdenv.hostPlatform;
    bootstrapTools = nativeTools;
  };
  libcParts = with previous.openbsd; [
    libcMinimal
    libm
    librthread
    librpcsvc
    libutil
    libexecinfo
    libkvm
    rtld
  ];
  builtWith =
    expected:
    lib.all (
      pkg:
      lib.assertMsg (
        pkg.stdenv.cc.cc.outPath == expected.clang.outPath
      ) "OpenBSD bootstrap: unexpected compiler for ${pkg.name}"
      && lib.assertMsg (
        pkg.stdenv.cc.bintools.bintools.outPath == expected.bintools.outPath
      ) "OpenBSD bootstrap: unexpected binutils for ${pkg.name}"
    );

  # A negative reference check must not introduce dependencies on the seed.
  disallowedRequisites = lib.unique (
    lib.concatMap (
      pkg: map (output: builtins.unsafeDiscardStringContext pkg.${output}.outPath) pkg.outputs
    ) (builtins.attrValues bootstrapTools)
  );

  # Keep the stages distinct even for libraries built more than once.
  allowedRequisites =
    base.initialPath
    ++ (with nativeTools; [
      bzip2.out
      xz.out
      expand-response-params
      base.cc.bintools
      bintools
      bintools.llvm
      bintools.llvm.lib
      bintools.lld
      clang
      clang.lib
      libc
      libc.dev
      previous.openbsd.libcMinimal.dev
      compiler-rt
      compiler-rt.dev
      libunwind
      libunwind.dev
      libcxx
      libcxx.dev
    ])
    ++ libcParts
    ++ compilerLibraries
    ++ map lib.getLib [
      compiler.gmp
      utilities.libiconv
      utilities.zlib
      utilities.gnugrep.pcre2
    ]
    ++ [ utilities.ed ];
  stdenv = base.override {
    name = "stdenv-openbsd-native";
    inherit allowedRequisites disallowedRequisites;
    extraNativeBuildInputs = [
      nativeTools.patchelf
      ./fix-libtool.sh
    ];
  };
in
# libc and bintools are joins. Check the packages that actually compile their contents.
assert builtWith bootstrapTools (
  libcParts
  ++ [ builtinsRt ]
  ++ (with tools; [
    compiler-rt
    libunwind
    libcxx
    clang
    bintools.llvm
    bintools.lld
  ])
);
assert builtWith tools (
  base.initialPath
  ++ (with nativeTools; [
    curl
    perl
    patchelf
    expand-response-params
  ])
);
nativeTools
// {
  inherit stdenv;
  hello = utilities.hello.override {
    inherit stdenv;
    fetchurl = stdenv.fetchurlBoot;
  };
}
