{
  description = "Vehicoule dev environment (Rust core + Desktop + Android)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, rust-overlay, ... }:
    let
      system = "aarch64-darwin";
      pkgs = import nixpkgs {
        inherit system;
        overlays = [ rust-overlay.overlays.default ];
        config = {
          allowUnfree = true; # Android SDK / NDK
          android_sdk.accept_license = true;
        };
      };

      # Android Gradle build JDK (not used for desktop runtime).
      jdk = pkgs.temurin-bin-25;

      # Rust toolchain: host + Wasm plugins + Android native targets (pinned via flake.lock).
      rust = pkgs.rust-bin.stable."1.100.0".minimal.override {
        extensions = [ "clippy" "rustfmt" "rust-src" ];
        targets = [
          "wasm32-unknown-unknown"
          "aarch64-linux-android"
          "x86_64-linux-android"
          "armv7-linux-androideabi"
        ];
      };

      androidSdkFor = withEmulator: (pkgs.androidenv.composeAndroidPackages {
        platformVersions = [ "37.1" ];
        buildToolsVersions = [ "37.0.0" ];
        includeNDK = true;
        includeEmulator = withEmulator;
        includeSystemImages = withEmulator;
        systemImageTypes = [ "google_apis" ];
        abiVersions = [ "arm64-v8a" ];
      }).androidsdk;

      # Trimmed LGPLv2.1+ / permissive media stack for Vehicoule desktop:
      # - No GPL / LGPLv3 / nonfree code
      # - Native macOS CoreText (libass without fontconfig) and SecureTransport (FFmpeg without GnuTLS/OpenSSL)
      # - No Swift Cocoa view or Vulkan/MoltenVK
      harfbuzz-minimal = (pkgs.harfbuzz.override {
        withIntrospection = false;
        withGraphite2 = false;
      }).overrideAttrs (old: {
        pname = "harfbuzz-minimal";
        mesonFlags = old.mesonFlags ++ [
          (pkgs.lib.mesonEnable "glib" false)
          (pkgs.lib.mesonEnable "gobject" false)
        ];
        buildInputs = [ pkgs.freetype ];
        doCheck = false;
      });

      libass-lgpl = pkgs.libass.override {
        harfbuzz = harfbuzz-minimal;
        fontconfigSupport = false;
      };

      libplacebo-lgpl = (pkgs.libplacebo.override {
        vulkanSupport = false;
      }).overrideAttrs (old: {
        pname = "libplacebo-lgpl";
        buildInputs = builtins.filter (p: (p.pname or "") != "shaderc") old.buildInputs;
        mesonFlags = old.mesonFlags ++ [
          (pkgs.lib.mesonEnable "vulkan" false)
          (pkgs.lib.mesonEnable "shaderc" false)
        ];
      });

      ffmpeg-lgpl = (pkgs.ffmpeg-headless.override {
        withGPL = false;
        withVersion3 = false;
        withGPLv3 = false;
        withUnfree = false;
        withAom = false;
        withAss = false;
        withBluray = false;
        withFontconfig = false;
        withFreetype = false;
        withFribidi = false;
        withGnutls = false;
        withHarfbuzz = false;
        withMp3lame = false;
        withOpenapv = false;
        withOpencl = false;
        withOpenjpeg = false;
        withOpenmpt = false;
        withRist = false;
        withSpeex = false;
        withSrt = false;
        withSsh = false;
        withSvtav1 = false;
        withTheora = false;
        withVorbis = false;
        withVpx = false;
        withWebp = false;
        withXml2 = false;
        withZvbi = false;
        buildFfmpeg = false;
        buildFfprobe = false;
        withHtmlDoc = false;
        withManPages = false;
        withPodDoc = false;
        withTxtDoc = false;
      }).overrideAttrs (old: {
        pname = "ffmpeg-lgpl";
        configureFlags = old.configureFlags ++ [
          "--enable-securetransport"
        ];
        postConfigure = (old.postConfigure or "") + "\n" + ''
          sed -i -E 's|/nix/store/[a-z0-9]{32}-|<nix>/|g' config.h
        '';
      });

      libmpv-lgpl = (pkgs.mpv-unwrapped.override {
        ffmpeg = ffmpeg-lgpl;
        libass = libass-lgpl;
        libplacebo = libplacebo-lgpl;
        archiveSupport = false;
        bluraySupport = false;
        cacaSupport = false;
        cddaSupport = false;
        curlSupport = false;
        dvdnavSupport = false;
        javascriptSupport = false;
        openalSupport = false;
        rubberbandSupport = false;
        cmsSupport = true;
        vulkanSupport = false;
        zimgSupport = true;
      }).overrideAttrs (old: {
        pname = "libmpv-lgpl";
        outputs = [ "out" "dev" ];
        patches = (old.patches or [ ]) ++ [
          ./nix/patches/mpv-0.42-cocoa-without-swift.patch
        ];
        buildInputs = builtins.filter (p:
          let name = p.pname or p.name or "";
          in !(pkgs.lib.hasPrefix "bash" name
            || pkgs.lib.hasPrefix "lua" name
            || pkgs.lib.hasPrefix "python3" name
            || pkgs.lib.hasPrefix "shaderc" name)
        ) old.buildInputs;
        nativeBuildInputs = (builtins.filter (p:
          let name = p.pname or p.name or "";
          in !(pkgs.lib.hasPrefix "swift" name
            || pkgs.lib.hasPrefix "docutils" name
            || pkgs.lib.hasPrefix "make-binary-wrapper" name)
        ) old.nativeBuildInputs) ++ [ pkgs.python3 ];
        mesonFlags = [
          (pkgs.lib.mesonOption "default_library" "shared")
          (pkgs.lib.mesonOption "sysconfdir" "/etc")
          (pkgs.lib.mesonBool "gpl" false)
          (pkgs.lib.mesonBool "libmpv" true)
          (pkgs.lib.mesonBool "cplayer" false)
          (pkgs.lib.mesonEnable "lua" false)
          (pkgs.lib.mesonEnable "javascript" false)
          (pkgs.lib.mesonEnable "manpage-build" false)
          (pkgs.lib.mesonEnable "libcurl" false)
          (pkgs.lib.mesonEnable "cdda" false)
          (pkgs.lib.mesonEnable "dvbin" false)
          (pkgs.lib.mesonEnable "dvdnav" false)
          (pkgs.lib.mesonEnable "openal" false)
          (pkgs.lib.mesonEnable "sdl2-audio" false)
          (pkgs.lib.mesonEnable "sdl2-gamepad" false)
          (pkgs.lib.mesonEnable "sdl2-video" false)
          (pkgs.lib.mesonEnable "swift-build" false)
          (pkgs.lib.mesonEnable "vulkan" false)
          (pkgs.lib.mesonEnable "shaderc" false)
          (pkgs.lib.mesonEnable "cocoa" true)
          (pkgs.lib.mesonEnable "gl-cocoa" true)
          (pkgs.lib.mesonEnable "videotoolbox-gl" true)
        ];
        postBuild = "";
        postInstall = ''
          if nm -m $out/lib/libmpv.2.dylib | grep "dynamically looked up"; then
            echo "libmpv has unresolved symbols" >&2; exit 1
          fi
        '';
        doInstallCheck = false;
        meta = old.meta // {
          description = "LGPLv2.1+ build of libmpv (no cplayer, no GPL/nonfree codecs or filters, minimal macOS closure)";
          license = pkgs.lib.licenses.lgpl21Plus;
        };
      });

      desktopNativeLibs = [
        { name = "libmpv"; pkg = libmpv-lgpl; dylibs = [ "libmpv.2.dylib" ]; license = "LGPL-2.1-or-later"; licenseFiles = [ "LICENSE.LGPL" "Copyright" ]; }
        { name = "ffmpeg"; pkg = ffmpeg-lgpl.lib; src = ffmpeg-lgpl.src;
          dylibs = [ "libavcodec.63.dylib" "libavdevice.63.dylib" "libavfilter.12.dylib" "libavformat.63.dylib" "libavutil.61.dylib" "libswresample.7.dylib" "libswscale.10.dylib" ];
          license = "LGPL-2.1-or-later"; licenseFiles = [ "COPYING.LGPLv2.1" "LICENSE.md" ]; }
        { name = "libplacebo"; pkg = libplacebo-lgpl; dylibs = [ "libplacebo.387.dylib" ]; license = "LGPL-2.1-or-later"; licenseFiles = [ "LICENSE" ]; }
        { name = "libass"; pkg = libass-lgpl; dylibs = [ "libass.9.dylib" ]; license = "ISC"; licenseFiles = [ "COPYING" ]; }
        { name = "libiconv"; pkg = pkgs.libiconv; dylibs = [ "libiconv.2.dylib" "libcharset.1.dylib" ];
          license = "BSD-2-Clause AND BSD-3-Clause AND APSL-1.0"; licenseFiles = [ "libiconv.txt" "libiconv.plist" ]; }
        { name = "harfbuzz"; pkg = harfbuzz-minimal; dylibs = [ "libharfbuzz.0.dylib" ]; license = "MIT-Modern-Variant"; licenseFiles = [ "COPYING" ]; }
        { name = "freetype"; pkg = pkgs.freetype; dylibs = [ "libfreetype.6.dylib" ]; license = "FTL"; licenseFiles = [ "LICENSE.TXT" "docs/FTL.TXT" ]; }
        { name = "fribidi"; pkg = pkgs.fribidi; dylibs = [ "libfribidi.0.dylib" ]; license = "LGPL-2.1-or-later"; licenseFiles = [ "COPYING" ]; }
        { name = "libpng"; pkg = pkgs.libpng; dylibs = [ "libpng16.16.dylib" ]; license = "libpng-2.0"; licenseFiles = [ "LICENSE" ]; }
        { name = "bzip2"; pkg = pkgs.bzip2.out; dylibs = [ "libbz2.1.dylib" ]; license = "bzip2-1.0.6"; licenseFiles = [ "LICENSE" ]; }
        { name = "zlib"; pkg = pkgs.zlib; dylibs = [ "libz.dylib" ]; license = "Zlib"; licenseFiles = [ "LICENSE" ]; }
        { name = "brotli"; pkg = pkgs.brotli.lib; dylibs = [ "libbrotlicommon.1.dylib" "libbrotlidec.1.dylib" ]; license = "MIT"; licenseFiles = [ "LICENSE" ]; }
        { name = "dav1d"; pkg = pkgs.dav1d; dylibs = [ "libdav1d.7.dylib" ]; license = "BSD-2-Clause"; licenseFiles = [ "COPYING" "doc/PATENTS" ]; }
        { name = "opus"; pkg = pkgs.libopus; dylibs = [ "libopus.0.dylib" ]; license = "BSD-3-Clause"; licenseFiles = [ "COPYING" ]; }
        { name = "soxr"; pkg = pkgs.soxr; dylibs = [ "libsoxr.0.dylib" ]; license = "LGPL-2.1-or-later"; licenseFiles = [ "LICENCE" "COPYING.LGPL" ]; }
        { name = "lcms2"; pkg = pkgs.lcms2.out; dylibs = [ "liblcms2.2.dylib" ]; license = "MIT"; licenseFiles = [ "LICENSE" ]; }
        { name = "libdovi"; pkg = pkgs.libdovi; dylibs = [ "libdovi.3.dylib" ]; license = "MIT"; licenseFiles = [ "LICENSE" ]; }
        { name = "uchardet"; pkg = pkgs.libuchardet.out; dylibs = [ "libuchardet.0.dylib" ]; license = "MPL-1.1"; licenseFiles = [ "COPYING" ]; }
        { name = "zimg"; pkg = pkgs.zimg; dylibs = [ "libzimg.2.dylib" ]; license = "WTFPL"; licenseFiles = [ "COPYING" ]; }
        { name = "xz"; pkg = pkgs.xz.out; src = pkgs.xz.src; dylibs = [ "liblzma.5.dylib" ]; license = "0BSD"; licenseFiles = [ "COPYING" "COPYING.0BSD" ]; }
      ];
      libSrc = l: l.src or l.pkg.src;
      noGpl = builtins.all (l: builtins.match "(.*[^L])?GPL.*" l.license == null) desktopNativeLibs
        || throw "desktopNativeLibs: a bundled library is GPL-licensed";

      desktop-native-licenses = assert noGpl; pkgs.runCommand "vehicoule-desktop-native-licenses" {
        nativeBuildInputs = [ pkgs.xz pkgs.gzip pkgs.bzip2 pkgs.gnutar ];
        notices = ''
          Vehicoule desktop: third-party native libraries
          ===============================================

          Shipped in Vehicoule.app/Contents/Frameworks/, dynamically loaded by the Rust desktop
          binary (libmpv LGPLv2.1+). License texts are in the directory named after each library.
          LGPL libraries: see LGPL-SOURCE-OFFER.md for corresponding source and replacement steps.

          Portions of this software are copyright (C) The FreeType Project (www.freetype.org).
          All rights reserved.

        '' + pkgs.lib.concatMapStrings (l: ''
          ${l.name} ${l.pkg.version}
            License:      ${l.license}
            Upstream:     ${l.pkg.meta.homepage or "n/a"}
            Source:       ${(libSrc l).url or (builtins.head ((libSrc l).urls or [ "n/a" ]))}
            Source hash:  ${(libSrc l).outputHash}
            Files:        ${builtins.concatStringsSep " " l.dylibs}

        '') desktopNativeLibs;
        allowlist = pkgs.lib.concatMapStrings (l:
          pkgs.lib.concatMapStrings (d: "${d}\t${l.pkg}/lib\t${l.name}\n") l.dylibs) desktopNativeLibs;
        passAsFile = [ "notices" "allowlist" ];
      } (''
        mkdir -p $out/licenses
        cp $noticesPath $out/licenses/THIRD-PARTY-NOTICES.txt
        cp $allowlistPath $out/allowlist.tsv
      '' + pkgs.lib.concatMapStrings (l: ''
        mkdir -p src-${l.name} $out/licenses/${l.name}
        (cd src-${l.name} && unpackFile ${libSrc l})
        root=$(echo src-${l.name}/*)
        ${pkgs.lib.concatMapStrings (f: ''
          cp "$root/${f}" $out/licenses/${l.name}/
        '') l.licenseFiles}
      '') desktopNativeLibs);

      desktop-native-sources = pkgs.linkFarm "vehicoule-desktop-native-sources" (pkgs.lib.concatMap (l:
        [ { name = "${l.name}/${(libSrc l).name}"; path = libSrc l; } ]
        ++ pkgs.lib.imap0 (i: p: { name = "${l.name}/patches/${toString i}-${builtins.unsafeDiscardStringContext (baseNameOf (toString p))}"; path = p; })
          (l.pkg.patches or (libSrc l).patches or [ ])
      ) desktopNativeLibs);

      mkVehicouleShell = { androidSdk, extraPackages ? [] }: pkgs.mkShell {
        # Link macOS desktop builds against SDK 27.0 (while keeping minos 14.0) so macOS 26/27
        # renders modern native window chrome, traffic lights, and concentric corner radii.
        buildInputs = [
          pkgs.apple-sdk_27
          pkgs.zlib # GraalVM native-image links libzip against zlib.
        ];

        packages = extraPackages ++ [
          rust
          pkgs.cargo-ndk
          pkgs.binaryen
          libmpv-lgpl
          pkgs.ffmpeg
          jdk
          (pkgs.gradle_9.override { java = jdk; })
          androidSdk
          pkgs.git
          pkgs.bun
          pkgs.shellcheck
          pkgs.actionlint
          (pkgs.python3.withPackages (ps: [ ps.pyyaml ]))
          pkgs.ktfmt
        ];

        JAVA_HOME = jdk.home;
        GRAALVM_HOME = pkgs.graalvmPackages.graalvm-ce.home;
        ANDROID_HOME = "${androidSdk}/libexec/android-sdk";
        ANDROID_SDK_ROOT = "${androidSdk}/libexec/android-sdk";
        LIBMPV_LGPL_DIR = "${libmpv-lgpl}/lib";
        VEHICOULE_NATIVE_LICENSES = "${desktop-native-licenses}";

        shellHook = ''
          if [ -n "''${SSL_CERT_FILE:-}" ] && [ -z "''${CARGO_HTTP_CAINFO:-}" ]; then
            export CARGO_HTTP_CAINFO="$SSL_CERT_FILE"
          fi
        '';
      };
    in
    {
      packages.${system} = {
        inherit harfbuzz-minimal libass-lgpl libplacebo-lgpl ffmpeg-lgpl libmpv-lgpl
          desktop-native-licenses desktop-native-sources;
      };

      devShells.${system} = {
        ci = mkVehicouleShell { androidSdk = androidSdkFor false; };
        default = mkVehicouleShell { androidSdk = androidSdkFor true; };
        flutter = mkVehicouleShell { androidSdk = androidSdkFor true; extraPackages = [ pkgs.flutter ]; };
      };
    };
}
