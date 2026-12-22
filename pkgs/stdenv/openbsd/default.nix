{
  lib,
  localSystem,
  config,
  overlays,
}:
let
  # Start from the same Linux cross packages as the bootstrap jobs. Keep
  # user configuration and overlays out of the intermediate stages.
  pkgs = import ../../top-level {
    localSystem = "x86_64-linux";
    crossSystem = lib.systems.examples.x86_64-openbsd;
  };
  bootstrapTools = import ./make-bootstrap-tools.nix { inherit pkgs; };
  inherit (import ./runtimes.nix { inherit pkgs bootstrapTools; }) native;
in
[
  (_: {
    inherit config overlays;
    stdenv = native.stdenv.override {
      inherit config;
      buildPlatform = localSystem;
      hostPlatform = localSystem;
      targetPlatform = localSystem;
      overrides = final: prev: {
        # Coreutils needs XZ, which needs file and its version check.
        versionCheckHook = prev.versionCheckHook.override { inherit (native) coreutils; };

        # Building the regular curl needs Bash, whose configure hook needs
        # fetchurl. Use the native curl from the last bootstrap stage.
        fetchurl = lib.makeOverridable (import ../../build-support/fetchurl) {
          inherit lib;
          inherit (native) curl;
          inherit (final) stdenvNoCC cacert;
          inherit (config) hashedMirrors rewriteURL;
        };
      };
    };
  })
]
