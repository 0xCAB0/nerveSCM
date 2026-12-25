{
  description = "SCM Record 132 TV - offline NUM protocol research and Elixir development";

  # Generate and commit flake.lock before beginning implementation.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAllSystems = nixpkgs.lib.genAttrs systems;

      environmentFor = system:
        let
          pkgs = import nixpkgs { inherit system; };

          # Keep the Erlang runtime, Elixir compiler and rebar3 in one BEAM
          # package family. The minimal family omits wxWidgets.
          beam = pkgs.beamMinimal28Packages;
          toolchain = [ beam.erlang beam.elixir_1_19 beam.rebar3 ];
        in
        {
          inherit pkgs beam toolchain;
        };
    in
    {
      devShells = forAllSystems (system:
        let
          env = environmentFor system;
          inherit (env) pkgs beam toolchain;
        in
        {
          default = pkgs.mkShell {
            packages = toolchain ++ (with pkgs; [
              git
              jq
              ripgrep
              file
              python3
              unzip
              zstd
              gnutar
              coreutils
              poppler-utils
              gnumake
              cmake
              pkg-config
              # Sprint 2 (local Phoenix LiveView viewer): the only additional
              # Nix dependency required is a C compiler. Phoenix/LiveView and
              # Bandit are pure Elixir fetched from Hex into app/deps (ignored
              # by Git, locked in app/mix.lock); `lazy_html` (test-only LiveView
              # DOM parser) builds a small NIF via elixir_make/cc_precompiler.
              # There is deliberately no esbuild/node/tailwind: LiveView's
              # shipped JavaScript is served directly from the Hex packages.
              gcc
            ]);

            MIX_REBAR3 = "${beam.rebar3}/bin/rebar3";

            # No device discovery, network services, dependency downloads,
            # hardware initialization or permission changes on shell entry.
            shellHook = ''
              echo "SCM Record 132 TV | offline development"
              echo "Run elixir --version and read README.md / AGENTS.md."
            '';
          };
        });

      # Native, dependency-free smoke test. This is not a CNC or protocol test.
      checks = forAllSystems (system:
        let
          env = environmentFor system;
          inherit (env) pkgs toolchain;
        in
        {
          toolchain = pkgs.runCommand "scm-beam-toolchain-check" {
            nativeBuildInputs = toolchain;
          } ''
            export HOME="$TMPDIR"
            elixir --version
            mix --version

            elixir -e '
              unless System.otp_release() == "28" and
                       String.starts_with?(System.version(), "1.19.") do
                raise "Unexpected Erlang/OTP or Elixir version"
              end
              IO.puts("Expected BEAM toolchain is running")
            '

            rebar3 version
            touch "$out"
          '';
        });
    };
}
