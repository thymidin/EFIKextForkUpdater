# EFIKextForkUpdater

A menu bar app for OpenCore hackintoshes. It updates the kexts in your EFI: the usual ones, and forks from any repository.

- **Usual kexts** (Lilu, VirtualSMC, AppleALC, NVMeFix, VoodooI2C…): recognized in your EFI. Official **Release**, **Pre-release**, or **Latest build** from [Dortania](https://dortania.github.io/builds/).
- **Forks**: detected by comparing your kext with the published ones, then marked “to confirm”. The channel and the variant are suggested too.
- **Any other kext**: paste a repository link (GitHub, Forgejo or Gitea). The app opens its zips, recognizes the kexts you have and picks the build for your macOS.
- **Variant**: Release, Research Release or Debug, when published.
- **EFI partition**: mount, open and unmount it from the window or the menu bar.

## Install

macOS 13 or later, Intel or AMD. Download the zip from [Releases](https://github.com/thymidin/EFIKextForkUpdater/releases), unzip it and move the app to Applications. It is not notarized by Apple, so run this once:

```
xattr -dr com.apple.quarantine /Applications/EFIKextForkUpdater.app
```

Then click **Read the EFI…**. macOS asks for your password, because the EFI partition can only be mounted by an administrator.

## How it works

- It checks every 6 hours and notifies you. Installing always takes a click and your password.
- It compares the kexts themselves, not their version numbers. NootedRed says 1.0.0 in every pre-release.
- Kexts from the same repository are updated together. You can leave any kext out, such as one you patched yourself.
- It never installs an older version unless you ask for it.
- Folder names such as `BTLEAdvFixup-Tahoe.kext` are kept, and each one gets the build for its macOS.
- `config.plist` is never changed: boot-args, load order and `MinKernel`/`MaxKernel` stay as they are. The app lists the boot-args that the release notes mention; adding them is up to you.
- It refuses to install when OpenCore Vault is on, when a kext needs a newer Lilu, or when its layout no longer matches `config.plist`.

## Add a repository to the list

The app reads [catalog/repositories.json](catalog/repositories.json) from GitHub, so a repository added there reaches everyone without a new version. For each kext: `original` is the author's repository, `repositories` are the ones to suggest, most followed first.

Every day, a [workflow](.github/workflows/catalog.yml) opens the kexts published by these repositories, by their forks and by Dortania, and writes who each file belongs to in `builds.json`, on the `catalog` branch.

## If the Mac no longer boots

Keep a bootable USB key with a working EFI. From macOS, use **Go back…** in the app. From Windows or Linux, the previous kexts are on the EFI partition in `EFIKextForkUpdater/precedent`: copy them back to `EFI/OC/Kexts`.

Backups are in `~/Library/Application Support/EFIKextForkUpdater/Backups`. They include your `config.plist`, so your serial number: don't share them.

## Build

`bash build.sh`, with Xcode or its command line tools.
