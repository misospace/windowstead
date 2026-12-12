# Godot Toolchain Update Guide

## Overview

Godot engine version, status, download URLs, and SHA-256 checksums are centralized in a single file:

```
godot-toolchain.json
```

Both CI workflows (`test.yml` and `release.yml`) consume this file at runtime via a reusable composite action (`.github/actions/load-godot-toolchain`) — there is no duplication of version strings or checksums across workflow files.

The local `just` targets read the same file: they build the expected Linux binary name (`.tools/Godot_v<version>-<status>_linux.x86_64`) from `"version"` and `"status"`. A bump needs no `.justfile` edit. Fetch the new binary into `.tools/`, or point `GODOT_BIN` at an existing install.

## How to Update

1. **Determine the new Godot version** from the [Godot releases page](https://github.com/godotengine/godot-builds/releases).
2. **Verify SHA-256 checksums** for the new release's assets. Set `version` and `status` to the values from step 1; the snippet builds each URL from them and reads the unchanged `download_base` from `godot-toolchain.json`. Run it from the repository root; it needs `python3`, `curl`, and `sha256sum`:
   ```bash
   version="<new version>"   # from step 1
   status="stable"           # stable | rc | beta
   base=$(python3 -c 'import json; print(json.load(open("godot-toolchain.json"))["download_base"])')
   curl -fsSL "$base/${version}-${status}/Godot_v${version}-${status}_linux.x86_64.zip" -o /tmp/godot_linux.zip && sha256sum /tmp/godot_linux.zip
   curl -fsSL "$base/${version}-${status}/Godot_v${version}-${status}_export_templates.tpz" -o /tmp/godot_templates.tpz && sha256sum /tmp/godot_templates.tpz
   curl -fsSL "$base/${version}-${status}/Godot_v${version}-${status}_macos.arm64.zip" -o /tmp/godot_macos.zip && sha256sum /tmp/godot_macos.zip
   curl -fsSL "$base/${version}-${status}/Godot_v${version}-${status}_win64.exe.zip" -o /tmp/godot_win64.zip && sha256sum /tmp/godot_win64.zip
   ```

   Godot 4.8+ ships macOS editor builds per architecture instead of one universal zip; the pin tracks `macos.arm64` to match the `macos-latest` (arm64) runners.

3. **Update `godot-toolchain.json`:**
   - Change `"version"` to the new version found in step 1.
   - Update `"status"` if needed (`stable`, `rc`, etc.).
   - Replace the `"sha256"` values for each platform (`linux`, `templates`, `macos`, `windows`) with the verified checksums.
4. **Commit and push** — the CI workflows will automatically pick up the new values via the composite action.
5. **Test locally** (optional): run `just test` if you have Godot installed, or trigger a PR to verify CI passes.

## Composite Action

The step `.github/actions/load-godot-toolchain` reads `godot-toolchain.json` and exposes these outputs:

| Output | Description |
|--------|-------------|
| `version` | Godot engine version |
| `status` | Release status (`stable`, `rc`, `beta`) |
| `linux_url` | Linux binary download URL |
| `linux_sha256` | Linux binary SHA-256 checksum |
| `templates_url` | Export templates download URL |
| `templates_sha256` | Export templates SHA-256 checksum |
| `macos_url` | macOS binary download URL |
| `macos_sha256` | macOS binary SHA-256 checksum |
| `windows_url` | Windows binary download URL |
| `windows_sha256` | Windows binary SHA-256 checksum |

Usage in a workflow:

```yaml
- uses: ./.github/actions/load-godot-toolchain
  id: godot-config

- run: echo "Using Godot ${{ steps.godot-config.outputs.version }}"
```

## File Structure

```jsonc
{
  "version": "<version>",     // Godot engine version
  "status": "stable",         // Release status: stable | rc | beta
  "download_base": "<base>",  // Base URL for all downloads
  "files": {
    "linux": {
      "url": "...",           // Template with ${version}, ${status}, ${download_base}
      "sha256": "..."         // SHA-256 of the linux binary zip
    },
    "templates": {
      "url": "...",
      "sha256": "..."         // SHA-256 of the export templates zip
    },
    "macos": {
      "url": "...",
      "sha256": "..."         // SHA-256 of the macOS binary zip
    },
    "windows": {
      "url": "...",
      "sha256": "..."         // SHA-256 of the Windows binary zip
    }
  }
}
```

## Validation Checklist

- [ ] All four `sha256` checksums match the actual downloaded files.
- [ ] The version string matches between this file and `project.godot` `[application].config.features`.
- [ ] CI test workflow passes on a PR before merging.
- [ ] If updating to a new major/minor Godot version, verify export templates are compatible with existing project settings.
