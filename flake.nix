{
  description = "Geckium - Chrome-style theme for Firefox, packaged as a wrapped Firefox";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      mkGeckium =
        pkgs:
        pkgs.stdenvNoCC.mkDerivation rec {
          pname = "geckium";
          version = "0.20.22.0";

          src = pkgs.fetchzip {
            url = "https://github.com/Neo-Kitchenfox/Geckium/releases/download/b${version}/Geckium_Public_Beta_1.5.0.zip";
            hash = "sha256-8h2T32Jz80nvlgH+d0sN/9B/EicxdweGMHeUryPQtWA=";
            stripRoot = false;
          };

          dontBuild = true;
          installPhase = ''
            mkdir -p $out
            cp -r "Profile Folder/chrome" "Profile Folder/chrThemes" $out/
            cp "Firefox Folder/config.js" $out/config.js
          '';

          meta = {
            description = "Firefox CSS/JS mod that recreates Chromium 1-58 UIs";
            homepage = "https://github.com/Neo-Kitchenfox/Geckium";
            license = pkgs.lib.licenses.mit;
          };
        };

      mkAero =
        pkgs:
        pkgs.stdenvNoCC.mkDerivation rec {
          pname = "aero-userchrome";
          version = "2025.04.12";

          src = pkgs.fetchzip {
            url = "https://gitgud.io/souris/aero-userchrome/-/archive/${version}/aero-userchrome-${version}.zip";
            hash = "sha256-cerINUXi0sMNnKAZd4CP9nsm3IerdDJMjdZiXOHyc+s=";
          };

          nativeBuildInputs = [ pkgs.dart-sass ];

          # The repo only ships SCSS; compile each top-level theme entry point
          # (Geckium.scss, Default.scss, ...) next to its sources.
          buildPhase = ''
            runHook preBuild
            cd chrome/Aero
            for f in *.scss; do
              sass --quiet --no-source-map "$f" "''${f%.scss}.css"
            done
            cd ../..
            runHook postBuild
          '';

          installPhase = ''
            mkdir -p $out
            cp -r chrome GTK $out/
          '';

          meta = {
            description = "Windows 7/Vista Aero window frame for Firefox on KDE";
            homepage = "https://gitgud.io/souris/aero-userchrome";
            license = pkgs.lib.licenses.mpl20;
          };
        };

      # The Geckium-enabled wrapped Firefox (a regular wrapFirefox result, so
      # Home Manager's programs.firefox can layer policies on top of it).
      mkWrappedFirefox =
        pkgs:
        {
          withAero ? false,
          # "7" (default) or "vista"
          aeroStyle ? "7",
        }:
        let
          geckium = mkGeckium pkgs;
        in
        assert pkgs.lib.assertOneOf "aeroStyle" aeroStyle [
          "7"
          "vista"
        ];
        pkgs.wrapFirefox pkgs.firefox-unwrapped {
          # Geckium's install-dir config.js is fx-autoconfig; nixpkgs already
          # sets up autoconfig (mozilla.cfg), so append it there.
          extraPrefsFiles = [ "${geckium}/config.js" ];
          extraAutoConfig = ''
            pref("general.config.sandbox_enabled", false);
          '';
          extraPrefs = pkgs.lib.optionalString withAero ''
            defaultPref("toolkit.legacyUserProfileCustomizations.stylesheets", true);
            defaultPref("widget.gtk.rounded-bottom-corners.enabled", true);
            defaultPref("aero-userchrome.alternative", ${if aeroStyle == "vista" then "true" else "false"});
          '';
        };

      # Aero is opt-in: `withAero = false` (default) gives plain Geckium.
      # `firefox` can be any wrapped Firefox built with mkWrappedFirefox, e.g.
      # Home Manager's `programs.firefox.finalPackage`.
      mkFirefox =
        pkgs:
        {
          withAero ? false,
          aeroStyle ? "7",
          firefox ? mkWrappedFirefox pkgs { inherit withAero aeroStyle; },
          # Ship the desktop entry as `firefox.desktop` (with high priority) so it
          # replaces the stock Firefox entry instead of adding a second one.
          replaceFirefoxEntry ? false,
        }:
        let
          geckium = mkGeckium pkgs;
          aero = mkAero pkgs;
          variant = if withAero then "${geckium.version}+aero-${aero.version}" else geckium.version;
          importLine = ''@import url("Aero/Geckium.css"); /* geckium-nix:aero */'';
          launcher = pkgs.writeShellScriptBin "geckium-firefox" ''
            set -eu
            profile="''${GECKIUM_PROFILE:-''${XDG_DATA_HOME:-$HOME/.local/share}/geckium/profile}"
            stamp="$profile/.geckium-nix-version"

            mkdir -p "$profile"
            [ -d "$profile/chrThemes" ] || cp -r --no-preserve=mode ${geckium}/chrThemes "$profile/"

            # New Geckium/Aero version or variant: rebuild the chrome folder and
            # clear the startup cache.
            if [ "$(cat "$stamp" 2>/dev/null || true)" != "${variant}" ]; then
              rm -rf "$profile/chrome"
              cp -r --no-preserve=mode ${geckium}/chrome "$profile/"
              ${pkgs.lib.optionalString withAero ''
                cp -r --no-preserve=mode ${aero}/chrome/. "$profile/chrome/"
                printf '\n%s\n' '${importLine}' >> "$profile/chrome/userChrome.css"
              ''}
              rm -rf "$profile/startupCache"
              echo "${variant}" > "$stamp"
            fi

            exec ${firefox}/bin/firefox --name geckium-firefox --profile "$profile" "$@"
          '';
        in
        (if replaceFirefoxEntry then pkgs.lib.hiPrio else pkgs.lib.id) (
          pkgs.symlinkJoin {
            name = "geckium-firefox";
            paths = [ launcher ];
            # Reuse the stock Firefox desktop entry (name included); only the launcher,
            # window class and icon change.
            postBuild = ''
              mkdir -p $out/share/applications
              sed -e 's/^Exec=firefox --name firefox/Exec=geckium-firefox/' \
                  -e 's/^Exec=firefox/Exec=geckium-firefox/' \
                  -e 's/^StartupWMClass=.*/StartupWMClass=geckium-firefox/' \
                  -e 's/^Icon=.*/Icon=geckium-firefox/' \
                  ${firefox}/share/applications/firefox.desktop \
                  > $out/share/applications/${
                    if replaceFirefoxEntry then "firefox" else "geckium-firefox"
                  }.desktop
              # Geckium ships the 2009-era Firefox logo; use it as the icon.
              install -Dm444 "${geckium}/chrome/windows/gsettings/imgs/browsers/firefox-2009.png" \
                $out/share/icons/hicolor/512x512/apps/geckium-firefox.png
            '';
            meta.mainProgram = "geckium-firefox";
          }
        );
    in
    {
      packages = forAllSystems (pkgs: {
        geckium = mkGeckium pkgs;
        aero-userchrome = mkAero pkgs;
        default = mkFirefox pkgs { };
        geckium-aero = mkFirefox pkgs { withAero = true; };
      });

      # For consumers: inputs.geckium.lib.mkGeckiumFirefox pkgs { withAero = true; aeroStyle = "vista"; }
      lib.mkGeckiumFirefox = mkFirefox;
      lib.mkWrappedGeckiumFirefox = mkWrappedFirefox;

      homeManagerModules.default = self.homeManagerModules.geckium;
      homeManagerModules.geckium =
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          cfg = config.programs.geckium;
        in
        {
          options.programs.geckium = {
            enable = lib.mkEnableOption "Geckium-themed Firefox (installs `geckium-firefox`)";

            withAero = lib.mkEnableOption "the Aero UserChrome window frame (needs the KDE Aero Glass Blur effect)";

            aeroStyle = lib.mkOption {
              type = lib.types.enum [
                "7"
                "vista"
              ];
              default = "7";
              description = "Aero window style.";
            };

            gtkShadow = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = ''
                Add Aero UserChrome's `shadow.css` to `~/.config/gtk-3.0/gtk.css`
                (through `xdg.configFile`, or `gtk.gtk3.extraCss` when `gtk.enable` is set). Only used when `withAero` is set.
                Note this applies to every GTK3 client-side-decorated window.
              '';
            };
          };

          config = lib.mkIf cfg.enable {
            # If programs.firefox is enabled, use Geckium's wrapped Firefox as its
            # package so its policies, extensions, etc. also apply to Geckium.
            programs.firefox.package = lib.mkIf config.programs.firefox.enable (
              lib.mkDefault (mkWrappedFirefox pkgs { inherit (cfg) withAero aeroStyle; })
            );

            home.packages = [
              (mkFirefox pkgs {
                inherit (cfg) withAero aeroStyle;
                # One menu entry: Geckium takes over Firefox's own desktop file.
                replaceFirefoxEntry = config.programs.firefox.enable;
                firefox =
                  if config.programs.firefox.enable then
                    config.programs.firefox.finalPackage
                  else
                    mkWrappedFirefox pkgs { inherit (cfg) withAero aeroStyle; };
              })
            ];

            # Written through xdg.configFile rather than gtk.gtk3.extraCss: that is
            # ignored unless gtk.enable is set, and enabling it would also make
            # Home Manager take over (and replace) KDE's gtk-3.0/settings.ini.
            xdg.configFile."gtk-3.0/gtk.css" = lib.mkIf (cfg.withAero && cfg.gtkShadow && !config.gtk.enable) {
              # Keep KDE's generated colours (colors.css, from kde-gtk-config), since
              # this file replaces the gtk.css KDE would write.
              text = "@import 'colors.css';\n" + builtins.readFile "${mkAero pkgs}/GTK/shadow.css";
            };
            gtk.gtk3.extraCss = lib.mkIf (cfg.withAero && cfg.gtkShadow && config.gtk.enable) (
              builtins.readFile "${mkAero pkgs}/GTK/shadow.css"
            );
          };
        };

      apps = forAllSystems (pkgs: {
        default = {
          type = "app";
          program = "${mkFirefox pkgs { }}/bin/geckium-firefox";
        };
      });

      overlays.default = final: _prev: {
        geckium = mkGeckium final;
        aero-userchrome = mkAero final;
        geckium-firefox = mkFirefox final { };
        geckium-firefox-aero = mkFirefox final { withAero = true; };
      };

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = with pkgs; [
            curl
            unzip
            jq
          ];
        };
      });
    };
}
