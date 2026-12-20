{
  description = "Taiichi development environment";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    { nixpkgs, ... }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      devShells = forAllSystems (
        pkgs:
        let
          beamPackages = pkgs.beam.packages.erlang_29;
        in
        {
          default = pkgs.mkShell {
            packages = [
              beamPackages.erlang
              beamPackages.elixir_1_20
              pkgs.sqlite
              pkgs.git
              pkgs.gh
            ]
            # Phoenix's live reload watches files with inotify on Linux.
            ++ pkgs.lib.optionals pkgs.stdenv.isLinux [ pkgs.inotify-tools ];

            shellHook = ''
              # Keep Mix and Hex state inside the project, not the user's home.
              export MIX_HOME="$PWD/.nix-mix"
              export HEX_HOME="$PWD/.nix-hex"
              export PATH="$MIX_HOME/bin:$MIX_HOME/escripts:$HEX_HOME/bin:$PATH"
              export ERL_AFLAGS="-kernel shell_history enabled"
              export LANG="''${LANG:-C.UTF-8}"
            '';
          };
        }
      );
    };
}
