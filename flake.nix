{
  description = "Spell and grammar checking of Typst documents with LanguageTool";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    crane.url = "github:ipetkov/crane";
    flake-utils.url = "github:numtide/flake-utils";
    advisory-db = {
      url = "github:rustsec/advisory-db";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      crane,
      flake-utils,
      advisory-db,
      ...
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        lib = pkgs.lib;
        craneLib = crane.mkLib pkgs;

        src = craneLib.cleanCargoSource (pkgs.fetchFromGitHub {
          owner = "antonWetzel";
          repo = "typst-languagetool";
          rev = "be2a800e64edc2e57387bd1c886a82fd5176c95b";
          hash = "sha256-7NXW7n+GDoIr/3E5itqdZaQEWBbdBnYNnGJE4InZvqg=";
        });

        # Build inputs that do not depend on overridable parameters
        baseInputs = {
          buildInputs = [ pkgs.openssl ] ++ lib.optionals pkgs.stdenv.isDarwin [ pkgs.libiconv ];
        };

        mkTypstLanguagetool =
          {
            jdk ? pkgs.jdk,
            languagetool ? pkgs.languagetool,
          }:
          let
            commonArgs = baseInputs // {
              inherit src;
              strictDeps = true;
              nativeBuildInputs = [
                pkgs.pkg-config
                jdk
                pkgs.makeWrapper
              ];
            };

            # Build all workspace deps with the jar feature enabled;
            # no -p restriction so crane can substitute dummy sources correctly
            cargoArtifacts = craneLib.buildDepsOnly (
              commonArgs
              // {
                cargoExtraArgs = "--features jar";
              }
            );
          in
          craneLib.buildPackage (
            commonArgs
            // {
              inherit cargoArtifacts;
              cargoExtraArgs = "--features jar -p cli -p lsp";

              postInstall = ''
                wrapProgram $out/bin/typst-languagetool \
                  --set JAVA_HOME "${jdk}" \
                  --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath [ jdk ]}" \
                  --add-flags "--jar-location ${languagetool}/share/languagetool.jar"

                wrapProgram $out/bin/typst-languagetool-lsp \
                  --set JAVA_HOME "${jdk}" \
                  --set LANGUAGETOOL_JAR "${languagetool}/share/languagetool.jar" \
                  --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath [ jdk ]}"
              '';

              passthru = {
                inherit languagetool;
                languagetoolJar = "${languagetool}/share/languagetool.jar";
                tests = self.checks.${system};
              };

              meta = {
                description = "Spell and grammar checking of Typst documents with LanguageTool";
                homepage = "https://github.com/antonWetzel/typst-languagetool";
                license = lib.licenses.mit;
                maintainers = [ ];
                mainProgram = "typst-languagetool";
                platforms = lib.platforms.linux ++ lib.platforms.darwin;
              };
            }
          );

        typst-languagetool = lib.makeOverridable mkTypstLanguagetool { };

        # Checks use the default jdk; Nix deduplicates cargoArtifacts
        # derivations with identical inputs so these share the deps build
        # with the default package.
        defaultArgs = baseInputs // {
          inherit src;
          strictDeps = true;
          nativeBuildInputs = [
            pkgs.pkg-config
            pkgs.jdk
            pkgs.makeWrapper
          ];
        };
        cargoArtifacts = craneLib.buildDepsOnly (
          defaultArgs // { cargoExtraArgs = "--features jar"; }
        );
      in
      {
        packages = {
          default = typst-languagetool;
          cli = typst-languagetool;
          lsp = typst-languagetool;
        };

        apps = {
          default = flake-utils.lib.mkApp {
            drv = typst-languagetool;
            name = "typst-languagetool";
          };
          lsp = flake-utils.lib.mkApp {
            drv = typst-languagetool;
            name = "typst-languagetool-lsp";
          };
        };

        checks = {
          inherit typst-languagetool;

          clippy = craneLib.cargoClippy (
            defaultArgs
            // {
              inherit cargoArtifacts;
              cargoExtraArgs = "--features jar";
            }
          );

          fmt = craneLib.cargoFmt { inherit src; };

          # Vulnerabilities are in typst's transitive deps (bytes, tar, thin-vec,
          # time, rand) — not actionable from this project. Tracked upstream.
          audit = craneLib.cargoAudit {
            inherit src advisory-db;
            cargoAuditExtraArgs = lib.concatStringsSep " " (
              map (id: "--ignore ${id}") [
                "RUSTSEC-2026-0007" # bytes: integer overflow (typst dep)
                "RUSTSEC-2026-0067" # tar: symlink chmod (typst dep)
                "RUSTSEC-2026-0068" # tar: PAX size headers (typst dep)
                "RUSTSEC-2026-0103" # thin-vec: use-after-free (typst dep)
                "RUSTSEC-2026-0009" # time: stack exhaustion (typst dep)
                "RUSTSEC-2026-0097" # rand: unsound with custom logger (typst dep)
              ]
            );
          };
        };

        devShells.default = craneLib.devShell {
          checks = self.checks.${system};

          packages = with pkgs; [
            jdk
            maven
            pkg-config
            openssl
          ];

          env = {
            LANGUAGETOOL_JAR = "${pkgs.languagetool}/share/languagetool.jar";
            JAVA_HOME = "${pkgs.jdk}";
          };
        };
      }
    );
}
