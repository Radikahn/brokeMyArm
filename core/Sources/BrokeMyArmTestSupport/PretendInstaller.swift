import Foundation

/// Stands in for `tools/fetch-prebuilt-engine.sh`: it prints the same lines, and "installs"
/// engines that are a few empty files. Nothing is downloaded.
///
/// Write one word to `installer-mode` in the workspace's directory to make it fail
/// (`offline`, `checksum`, `space`, `crash`), ask for more room than there is (`huge`), or
/// stop in the middle of the download until the file is gone (`slow`).
enum PretendInstaller {
    static let script = #"""
        #!/bin/bash
        set -u
        mode() { cat "$BMA_CACHE/installer-mode" 2>/dev/null; }
        say() { local IFS=$'\t'; printf '%s\n' "$*" 2>/dev/null || exit 141; }
        for name in "$@"; do :; done
        needed() { if [ "$(mode)" = huge ]; then echo 9000000000000000; else echo "$1"; fi; }
        if [ "$name" = --list ]; then
          say wine-12.0-rc3 local-wine-12.0-rc3-dxmt-0.81 212012832 "$(needed 1242378016)" 1030365184
          say wine-8.16-3shain prebuilt-wine-8.16-3shain-dxmt-0.81 307887838 "$(needed 1577887838)" 1160000000
          say wine-11.23 prebuilt-wine-11.23-dxmt-0.81 260895354 "$(needed 1320895354)" 950000000
          exit
        fi
        built_by=prebuilt
        [ "$name" != wine-12.0-rc3 ] || built_by=local
        engine=$BMA_CACHE/engines/$built_by-$name-dxmt-0.81
        [ ! -d "$engine" ] || { say "done" "$engine"; exit; }
        work=$BMA_CACHE/engines/.pretend-work
        trap 'rm -rf "$work"' EXIT
        trap 'exit 143' TERM PIPE
        mkdir -p "$work/bin" "$work"/lib/wine/{i386-windows,x86_64-windows,x86_64-unix}
        say downloading 100000000 300000000
        while [ "$(mode)" = slow ]; do say downloading 150000000 300000000; sleep 0.05; done
        case $(mode) in
          crash) echo "something odd" >&2; exit 3 ;;
          offline | checksum | space) say failed "$(mode)" "the details"; exit 1 ;;
        esac
        say downloading 300000000 300000000
        say unpacking
        for file in bin/wine bin/wineserver; do echo > "$work/$file"; chmod 755 "$work/$file"; done
        for arch in i386 x86_64; do touch "$work/lib/wine/$arch-windows"/{ntdll,wined3d}.dll; done
        touch "$work/lib/wine/x86_64-unix/winemetal.so"
        [ "$name" = wine-11.23 ] || echo macdrv_functions > "$work/lib/wine/x86_64-unix/winemac.so"
        [ $built_by = prebuilt ] || cat > "$work/engine.json" <<'END'
        {"manifestVersion": 1, "components": {"wine": "12.0-rc3", "dxmt": "0.81"}, "windowsArchitectures": ["i386", "x86_64"],
         "graphicsMethods": ["dxmt", "wine"], "fixes": ["wow64-mode-switch"], "features": ["browser-arguments"]}
        END
        mv "$work" "$engine"
        say "done" "$engine"
        """#
}

extension TestWorkspace {
    /// See `PretendInstaller`. Nil makes installing work again.
    public func setInstallerMode(_ mode: String?) throws {
        let file = directory.path("installer-mode")
        if let mode { try Data(mode.utf8).write(to: file) } else { try? FileManager.default.removeItem(at: file) }
    }
}
