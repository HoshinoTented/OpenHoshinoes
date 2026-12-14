{
  inputs = {
    utils.url = "github:numtide/flake-utils";
  };
  outputs =
    {
      self,
      nixpkgs,
      utils,
    }:
    utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs { inherit system; config.allowUnfree = true; };
        vsc = with pkgs; (vscode-with-extensions.override {
          # vscode = vscodium;
          vscodeExtensions = with vscode-extensions; [
            k--kato.intellij-idea-keybindings
            jnoortheen.nix-ide
            mads-hartmann.bash-ide-vscode
            mkhl.direnv
            sumneko.lua
          ];
        });
      in
      {
        devShell = pkgs.mkShell {
          buildInputs = with pkgs; [
            vsc
            lua
          ];
        };
      }
    );
}
