# Changelog

All notable changes to EFIKextForkUpdater. Each release's notes on GitHub are taken from this file.

## [0.1.0] - 2026-12-27

### Added
- Follows the GitHub releases of kext forks: NootedRed (steve12311), ForbiddenItlwm and BTLEAdvFixup, RyzenStatus kexts. You can add others.
- Compares the kexts themselves, because forks often keep the same version number from one build to the next.
- Replaces kexts in the EFI in one click, after a backup, and can put the older ones back.
- Never changes config.plist. Shows which boot-args the release notes mention, and whether you have them.
- Picks the build made for your macOS, and checks Lilu's version, OpenCore Vault and the kext's layout before installing.
