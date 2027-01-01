# Changelog

All notable changes to EFIKextForkUpdater. Each release's notes on GitHub are taken from this file.

## [0.2.4] - 2027-01-01

### Fixed
- Backups could not be deleted, neither from the app nor from Finder, and the older ones were never removed: their folder belonged to the administrator. It is given back to you the next time the EFI is read.

## [0.2.3] - 2027-01-01

### Added
- Backups can be deleted from the app. They go to the Trash.

## [0.2.2] - 2027-01-01

### Changed
- The EFI is read again each time the app is opened, with your password. “Read again…” is gone.
- While the EFI is mounted, changes made by hand show up when you come back to the window, without a password.
- If the password is refused, the app says that the list may be out of date.

### Fixed
- Tries again when macOS is slow to let go of the EFI, instead of leaving it mounted.

## [0.2.1] - 2027-01-01

### Fixed
- A kext removed from the EFI by hand no longer stays in the list. Its settings are kept in case it comes back.
- “Check now” reads the EFI again first, instead of relying on the last read. No password is needed when the EFI is already mounted.

## [0.2.0] - 2026-12-31

### Added
- Updates OpenCore: the files that must match it are replaced together, the others are optional.
- Adds the picker images that a new OpenCanopy requires. Without them, OpenCore falls back to a text menu.
- Adapts config.plist to the new OpenCore version. Only the keys that OpenCore's own ocvalidate reports are added or removed, new keys get the value OpenCore already uses when they are missing, and nothing is installed unless ocvalidate accepts the result.
- Dev builds: what GitHub Actions compiled from the latest commits, and ChefKiss nightlies.
- Updates itself while its window is closed, after checking the file. This can be turned off.
- More known repositories and forks.

### Changed
- Updating kexts still never changes config.plist. Only an OpenCore update can, after showing you the changes.

## [0.1.0] - 2026-12-27

### Added
- Reads the EFI and recognizes its kexts. The usual ones (Lilu, VirtualSMC, AppleALC…) are followed right away. For forks, the app compares your kext with the published ones, finds the repository and marks it “to confirm”.
- Suggests the channel and the variant that match the kext you have.
- Shows the changelog since your version, Dortania builds included.
- Any repository can be added from its link, on GitHub, Forgejo or Gitea. The app opens its zips, finds the kexts you have and picks the build for your macOS.
- Channel: Release or Pre-release, and Latest build from Dortania for the usual kexts.
- Variant: Release, Research Release or Debug, when the repository publishes them.
- Compares the kexts themselves, because forks often keep the same version number from one build to the next.
- Replaces kexts in one click, after a backup, and can put the older ones back. Any kext can be left out of updates.
- Never changes config.plist. Shows which boot-args the release notes mention, and whether you have them.
- Checks Lilu's version, OpenCore Vault and the kext's layout before installing.
- When the version number stays the same, finds which release your kext comes from and shows it: pre-release.2 → pre-release.4. A menu lists every version, so you can pick one.
- Recognizes the exact build of each kext from an index updated every day: original or fork, channel and variant. The index and the list of repositories are on GitHub, so they grow without a new version of the app.
- Shows what each kext really is, with a color: Original or Fork, Release, Pre-release, Latest build, Research or Debug.
- Check the kexts you want, and update only those.
- Lists the known repositories of each kext, forks included, and searches GitHub for more.
- Mounts, opens and unmounts the EFI partition, from the window or the menu bar.
- Works within GitHub's hourly limit: asks the API only when a repository has published something, and reads the website when the API refuses.
