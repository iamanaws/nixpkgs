# Keep the cross packages as ordinary dependencies so each can be substituted
# independently or built on Linux when it is missing from the cache.
{ pkgs }:
{
  inherit (pkgs)
    bashNonInteractive
    coreutils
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
  inherit (pkgs.openbsd) libc;
  inherit (pkgs.llvmPackages) libcxx compiler-rt libunwind;
  curl = pkgs.curlMinimal.override {
    gssSupport = false;
    scpSupport = false;
  };
  clang = pkgs.llvmPackages.clang-unwrapped;
  bintools = pkgs.llvmPackages.bintools-unwrapped;
}
