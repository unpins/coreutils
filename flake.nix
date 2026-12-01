{
  description = "coreutils as a single self-contained binary";

  nixConfig = {
    extra-substituters = [ "https://unpins.cachix.org" ];
    extra-trusted-public-keys = [ "unpins.cachix.org-1:DDaShjbZ8VvcqxeTcAU3kV9vxZQBlyb7V/uLBHfTynI=" ];
  };

  inputs.unpins-lib.url = "github:unpins/nix-lib";

  # Windows goes through Cosmopolitan, not mingw: mingw cross fails in gnulib
  # (waitpid/fork POSIX assumptions in lib/savewd.c — same family as bash/git).
  outputs = { self, unpins-lib }:
    let
      # Applet names harvested from upstream's single-binary symlinks, single
      # source of truth for both multicall modules below. Cosmo lacks gethostid,
      # so `hostid` is appended to the native (Linux/macOS) list only.
      applets = [
        "[" "b2sum" "base32" "base64" "basename" "basenc" "cat" "chcon"
        "chgrp" "chmod" "chown" "chroot" "cksum" "comm" "cp" "csplit" "cut"
        "date" "dd" "df" "dir" "dircolors" "dirname" "du" "echo" "env"
        "expand" "expr" "factor" "false" "fmt" "fold" "groups" "head"
        "id" "install" "join" "kill" "link" "ln" "logname" "ls"
        "md5sum" "mkdir" "mkfifo" "mknod" "mktemp" "mv" "nice" "nl" "nohup"
        "nproc" "numfmt" "od" "paste" "pathchk" "pinky" "pr" "printenv"
        "printf" "ptx" "pwd" "readlink" "realpath" "rm" "rmdir" "runcon"
        "seq" "sha1sum" "sha224sum" "sha256sum" "sha384sum" "sha512sum"
        "shred" "shuf" "sleep" "sort" "split" "stat" "stty" "sum" "sync"
        "tac" "tail" "tee" "test" "timeout" "touch" "tr" "true" "truncate"
        "tsort" "tty" "uname" "unexpand" "uniq" "unlink" "uptime" "users"
        "vdir" "wc" "who" "whoami" "yes"
      ];
    in
    unpins-lib.lib.mkStandaloneFlake {
      inherit self;
      name = "coreutils";
      windowsBuild = import ./cosmo.nix { inherit unpins-lib; };

      # Cosmo (APE/Windows) multicall module for the mega, emitted from the
      # cosmo cross build above. No depArchives — cosmo disables acl/attr.
      multicallCosmo = {
        program = "coreutils";
        programObjs = [ "src/coreutils-coreutils.o" ];
        appletArchives = [ "src/libsinglebin_*.a" "src/libcksum_*.a" "src/libwc_*.a" "src/libver.a" ];
        gnulibArchives = [ "lib/libcoreutils.a" ];
        aliases = applets;
      };
      # coreutils dispatches by argv[0], but the Windows smoke runs the artifact
      # as `smoke.exe` → `unknown program 'smoke'`. `--unpin-program=env` picks
      # the applet explicitly regardless of argv[0].
      smoke = [ "--unpin-program=env" "--version" ];
      smokePattern = "GNU coreutils";

      engine = "unpin-llvm";
      multicall = {
        programs = [{
          name = "coreutils";
          # `[` is the one applet coreutils documents only under its other
          # name: 9.11 installs test.1 and no `[.1`.
          # Mapped in place so the announced ORDER is untouched.
          aliases = (map (a: if a == "[" then { name = a; noMan = true; } else a) applets)
            ++ [ "hostid" ];
        }];
      };

      build = pkgs:
        let sp = pkgs.pkgsStatic; in
        #   selinux: on for Linux, though nixpkgs defaults it off
        #     (`selinuxSupport ? false`): chcon/runcon/-Z otherwise only say
        #     "Not supported". libselinux links static (lsof and iproute2 too).
        #   acl/attr: off on darwin (nixpkgs acl/attr are Linux-only) but
        #     configure still auto-detects native ACL/xattr from libSystem.
        #   gmp: factor/expr fall back to gnulib's mini-gmp (also dodges a
        #     flaky gmp tests/mpq under musl pkgsStatic).
        #   openssl: md5sum/sha*sum keep gnulib impls — smaller closure.
        (sp.coreutils.override {
          # minimal=false keeps $out/share/man (minimal=true rm's it), so
          # `unpin man coreutils <applet>` works. withOpenssl stays off below
          # so this doesn't default openssl on.
          minimal = false;
          aclSupport = pkgs.stdenv.hostPlatform.isLinux;
          attrSupport = pkgs.stdenv.hostPlatform.isLinux;
          selinuxSupport = pkgs.stdenv.hostPlatform.isLinux;
          gmpSupport = false;
          withOpenssl = false;
          singleBinary = "symlinks";
        }).overrideAttrs (old: {
          # Add unpins' uniform `--unpin-program=NAME` selector (a synonym of
          # coreutils' own `--coreutils-prog=`). See docs/multicall.md.
          patches = (old.patches or [ ]) ++ [ ./coreutils-unpin-program.patch ];

          # stdbuf works by LD_PRELOADing libstdbuf.so, which a static binary
          # cannot do; nixpkgs leaves it out of static builds, but configure's
          # link probe still accepts it under the engine.
          # gl_cv_have_weak: gnulib otherwise asks a weak pthread symbol whether
          # threads are in use; a static link never pulls it in, so its locks
          # become no-ops and its thread tests fail.
          configureFlags = (old.configureFlags or [ ]) ++ [
            "utils_cv_stdbuf_supported=no"
            "gl_cv_have_weak=no"
          ] ++ pkgs.lib.optional pkgs.stdenv.hostPlatform.isLinux
            # configure links a bare -lselinux; the static archive also needs
            # the pcre2 that its pkg-config file lists as private.
            "LIBS=-lpcre2-8";
          buildInputs = (old.buildInputs or [ ])
            ++ pkgs.lib.optional pkgs.stdenv.hostPlatform.isLinux sp.pcre2;
          postInstall = (old.postInstall or "") + ''
            rm -f $out/share/man/man1/stdbuf.1*
          '';

          doCheck = sp.stdenv.buildPlatform.canExecute sp.stdenv.hostPlatform;
        });
    };
}
