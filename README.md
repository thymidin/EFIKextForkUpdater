# EFIKextForkUpdater

A menu bar app for OpenCore hackintoshes. It updates the kexts in your EFI, the usual ones and forks from any repository, and OpenCore itself.

- **Usual kexts** (Lilu, VirtualSMC, AppleALC, NVMeFix, VoodooI2C…): recognized in your EFI. Official **Release**, **Pre-release**, or **Latest build** from [Dortania](https://dortania.github.io/builds/).
- **Forks**: detected by comparing your kext with the published ones, then marked “to confirm”. The channel and the variant are suggested too.
- **Any other kext**: paste a repository link (GitHub, Forgejo or Gitea). The app opens its zips, recognizes the kexts you have and picks the build for your macOS.
- **Dev builds**: what a repository's GitHub Actions compiled from its latest commits without a release, and ChefKiss nightlies.
- **OpenCore**: its files, its optional modules, and your `config.plist`. [See below](#updating-opencore).
- **Variant**: Release, Research Release or Debug, when published.
- **EFI partition**: mount, open and unmount it from the window or the menu bar.

## Install

macOS 13 or later, Intel or AMD. Download the zip from [Releases](https://github.com/thymidin/EFIKextForkUpdater/releases), unzip it and move the app to Applications. It is not notarized by Apple, so run this once:

```
xattr -dr com.apple.quarantine /Applications/EFIKextForkUpdater.app
```

Then click **Read the EFI…**. macOS asks for your password, because the EFI partition can only be mounted by an administrator. After that, the app reads the EFI again each time you open it, so the list always shows what is really there.

## Supported kexts

These are recognized on their own, with their original author, their forks and their variants. **Latest build** marks the ones that [Dortania](https://dortania.github.io/builds/) also builds. Any other kext works too: paste the link of its repository.

<!-- kexts -->
**Graphics**

| Kext | Original | Forks and variants | Latest build |
| --- | --- | --- | :---: |
| WhateverGreen | [acidanthera/WhateverGreen](https://github.com/acidanthera/WhateverGreen) | [lshbluesky/WhateverGreen](https://github.com/lshbluesky/WhateverGreen), [miyatimusica/WhateverGreen-IceLake-HDMIB](https://github.com/miyatimusica/WhateverGreen-IceLake-HDMIB) | ✓ |
| NootedRed | [AppleHax/NootedRed](https://git.chefkiss.dev/AppleHax/NootedRed) | [steve12311/NootedRed](https://github.com/steve12311/NootedRed) | – |
| NootRX | [AppleHax/NootRX](https://git.chefkiss.dev/AppleHax/NootRX) | – | – |
| UEFIGraphicsFB | [acidanthera/UEFIGraphicsFB](https://github.com/acidanthera/UEFIGraphicsFB) | – | ✓ |
| BrightnessKeys | [acidanthera/BrightnessKeys](https://github.com/acidanthera/BrightnessKeys) | – | ✓ |

**Audio**

| Kext | Original | Forks and variants | Latest build |
| --- | --- | --- | :---: |
| AppleALC | [acidanthera/AppleALC](https://github.com/acidanthera/AppleALC) | – | ✓ |
| SimpleHDA | [laobamac/SimpleHDA](https://github.com/laobamac/SimpleHDA) | – | – |

**Wi-Fi**

| Kext | Original | Forks and variants | Latest build |
| --- | --- | --- | :---: |
| AirportItlwm | [OpenIntelWireless/itlwm](https://github.com/OpenIntelWireless/itlwm) | [Ersiter/Eric-AirportItlwm](https://github.com/Ersiter/Eric-AirportItlwm), [jzrodriguez98/itlwm](https://github.com/jzrodriguez98/itlwm), [kgp-macPro/AirportItlwm-Tahoe](https://github.com/kgp-macPro/AirportItlwm-Tahoe), [laobamac/itlwm](https://github.com/laobamac/itlwm), [DexterSLamb/itlwm](https://github.com/DexterSLamb/itlwm), [Lorys89/itlwm](https://github.com/Lorys89/itlwm), [usr-sse2/itlwm](https://github.com/usr-sse2/itlwm) | – |
| itlwm | [OpenIntelWireless/itlwm](https://github.com/OpenIntelWireless/itlwm) | [jzrodriguez98/itlwm](https://github.com/jzrodriguez98/itlwm), [Lorys89/itlwm](https://github.com/Lorys89/itlwm) | – |
| ForbiddenItlwm | [retropineaple/ForbiddenItlwm](https://github.com/retropineaple/ForbiddenItlwm) | [dfdfwff/ForbiddenItlwm-Sequoia-AX210](https://github.com/dfdfwff/ForbiddenItlwm-Sequoia-AX210) | – |
| AirportBrcmFixup | [acidanthera/AirportBrcmFixup](https://github.com/acidanthera/AirportBrcmFixup) | – | ✓ |

**Bluetooth**

| Kext | Original | Forks and variants | Latest build |
| --- | --- | --- | :---: |
| BTLEAdvFixup | [retropineaple/ForbiddenItlwm](https://github.com/retropineaple/ForbiddenItlwm) | [dfdfwff/ForbiddenItlwm-Sequoia-AX210](https://github.com/dfdfwff/ForbiddenItlwm-Sequoia-AX210) | – |
| IntelBluetoothFirmware (with IntelBTPatcher) | [OpenIntelWireless/IntelBluetoothFirmware](https://github.com/OpenIntelWireless/IntelBluetoothFirmware) | [lshbluesky/IntelBluetoothFirmware](https://github.com/lshbluesky/IntelBluetoothFirmware) | ✓ |
| BrcmPatchRAM (with BlueToolFixup, BrcmBluetoothInjector, BrcmFirmwareData, BrcmFirmwareRepo, BrcmNonPatchRAM, BrcmNonPatchRAM2, BrcmPatchRAM2, BrcmPatchRAM3) | [acidanthera/BrcmPatchRAM](https://github.com/acidanthera/BrcmPatchRAM) | – | ✓ |
| BT4LEContinuityFixup | [acidanthera/BT4LEContinuityFixup](https://github.com/acidanthera/BT4LEContinuityFixup) | – | ✓ |
| BlueToolFixup | [acidanthera/BrcmPatchRAM](https://github.com/acidanthera/BrcmPatchRAM) | [hexxyan/BlueToolFixup-FixA2DP](https://github.com/hexxyan/BlueToolFixup-FixA2DP), [Ersiter/Eric-BlueToolFixup](https://github.com/Ersiter/Eric-BlueToolFixup), [enigma131/BrcmPatchRAM](https://github.com/enigma131/BrcmPatchRAM) | ✓ |
| IntelBTPatcher | [OpenIntelWireless/IntelBluetoothFirmware](https://github.com/OpenIntelWireless/IntelBluetoothFirmware) | [lshbluesky/IntelBluetoothFirmware](https://github.com/lshbluesky/IntelBluetoothFirmware) | ✓ |

**Ethernet**

| Kext | Original | Forks and variants | Latest build |
| --- | --- | --- | :---: |
| IntelMausi | [acidanthera/IntelMausi](https://github.com/acidanthera/IntelMausi) | – | ✓ |
| IntelMausiEthernet | [Mieze/IntelMausiEthernet](https://github.com/Mieze/IntelMausiEthernet) | [CloverHackyColor/IntelMausiEthernet](https://github.com/CloverHackyColor/IntelMausiEthernet) | – |
| IntelLucy | [Mieze/IntelLucy](https://github.com/Mieze/IntelLucy) | – | – |
| AppleIGC | [SongXiaoXi/AppleIGC](https://github.com/SongXiaoXi/AppleIGC) | [dr0pmead/AppleIGC](https://github.com/dr0pmead/AppleIGC) | – |
| RealtekRTL8111 | [Mieze/RTL8111_driver_for_OS_X](https://github.com/Mieze/RTL8111_driver_for_OS_X) | – | ✓ |
| LucyRTL8125Ethernet | [Mieze/LucyRTL8125Ethernet](https://github.com/Mieze/LucyRTL8125Ethernet) | – | – |
| AtherosE2200Ethernet | [Mieze/AtherosE2200Ethernet](https://github.com/Mieze/AtherosE2200Ethernet) | – | – |

**SMC, sensors and processor**

| Kext | Original | Forks and variants | Latest build |
| --- | --- | --- | :---: |
| VirtualSMC (with SMCBatteryManager, SMCProcessor, SMCSuperIO, SMCLightSensor, SMCDellSensors) | [acidanthera/VirtualSMC](https://github.com/acidanthera/VirtualSMC) | – | ✓ |
| AMDRyzenCPUPowerManagement | [trulyspinach/SMCAMDProcessor](https://github.com/trulyspinach/SMCAMDProcessor) | [DrogaBox/ryzenstatus-utils](https://github.com/DrogaBox/ryzenstatus-utils), [DrogaBox/SMCAMDProcessor-personal](https://github.com/DrogaBox/SMCAMDProcessor-personal) | – |
| SMCAMDProcessor | [trulyspinach/SMCAMDProcessor](https://github.com/trulyspinach/SMCAMDProcessor) | [DrogaBox/ryzenstatus-utils](https://github.com/DrogaBox/ryzenstatus-utils), [DrogaBox/SMCAMDProcessor-personal](https://github.com/DrogaBox/SMCAMDProcessor-personal) | – |
| AMDCCDScheduler | [DrogaBox/ryzenstatus-utils](https://github.com/DrogaBox/ryzenstatus-utils) | – | – |
| GPUSensors | [DrogaBox/ryzenstatus-utils](https://github.com/DrogaBox/ryzenstatus-utils) | – | – |
| RadeonSensor | [aluveitie/RadeonSensor](https://github.com/aluveitie/RadeonSensor) | – | – |
| SMCRadeonGPU | [aluveitie/RadeonSensor](https://github.com/aluveitie/RadeonSensor) | – | – |
| AsusSMC | [hieplpvip/AsusSMC](https://github.com/hieplpvip/AsusSMC) | – | – |
| YogaSMC | [zhen-zen/YogaSMC](https://github.com/zhen-zen/YogaSMC) | – | – |
| ECEnabler | [1Revenger1/ECEnabler](https://github.com/1Revenger1/ECEnabler) | – | ✓ |
| CPUFriend | [acidanthera/CPUFriend](https://github.com/acidanthera/CPUFriend) | – | ✓ |
| CpuTscSync | [acidanthera/CpuTscSync](https://github.com/acidanthera/CpuTscSync) | – | ✓ |
| CpuTopologySync | [acidanthera/CpuTopologySync](https://github.com/acidanthera/CpuTopologySync) | – | ✓ |
| ForgedInvariant | [AppleHax/ForgedInvariant](https://git.chefkiss.dev/AppleHax/ForgedInvariant) | [hoaug-tran/ForgedInvariant](https://github.com/hoaug-tran/ForgedInvariant) | – |
| AMDHV | [nofendian17/amdhv](https://github.com/nofendian17/amdhv) | – | – |

**Input**

| Kext | Original | Forks and variants | Latest build |
| --- | --- | --- | :---: |
| VoodooI2C (with VoodooI2CHID, VoodooI2CELAN, VoodooI2CSynaptics, VoodooI2CFTE, VoodooI2CAtmelMXT) | [VoodooI2C/VoodooI2C](https://github.com/VoodooI2C/VoodooI2C) | – | ✓ |
| VoodooPS2 (with VoodooPS2Controller) | [acidanthera/VoodooPS2](https://github.com/acidanthera/VoodooPS2) | – | ✓ |
| VoodooPS2-Alps | [1Revenger1/VoodooPS2-Alps](https://github.com/1Revenger1/VoodooPS2-Alps) | – | ✓ |
| VoodooRMI (with RMISMBus, RMII2C) | [VoodooSMBus/VoodooRMI](https://github.com/VoodooSMBus/VoodooRMI) | – | ✓ |
| VoodooSMBus | [VoodooSMBus/VoodooSMBus](https://github.com/VoodooSMBus/VoodooSMBus) | – | ✓ |
| VoodooInput | [acidanthera/VoodooInput](https://github.com/acidanthera/VoodooInput) | – | ✓ |
| AlpsHID | [blankmac/AlpsHID](https://github.com/blankmac/AlpsHID) | – | – |
| SerialMouse | [Goldfish64/SerialMouse](https://github.com/Goldfish64/SerialMouse) | – | ✓ |

**Storage and card readers**

| Kext | Original | Forks and variants | Latest build |
| --- | --- | --- | :---: |
| NVMeFix | [acidanthera/NVMeFix](https://github.com/acidanthera/NVMeFix) | – | ✓ |
| Innie | [cdf/Innie](https://github.com/cdf/Innie) | – | – |
| EmeraldSDHC | [acidanthera/EmeraldSDHC](https://github.com/acidanthera/EmeraldSDHC) | – | ✓ |
| RealtekCardReader | [0xFireWolf/RealtekCardReader](https://github.com/0xFireWolf/RealtekCardReader) | – | – |
| RealtekCardReaderFriend | [0xFireWolf/RealtekCardReaderFriend](https://github.com/0xFireWolf/RealtekCardReaderFriend) | – | – |

**System**

| Kext | Original | Forks and variants | Latest build |
| --- | --- | --- | :---: |
| CryptexFixup | [acidanthera/CryptexFixup](https://github.com/acidanthera/CryptexFixup) | – | ✓ |
| DebugEnhancer | [acidanthera/DebugEnhancer](https://github.com/acidanthera/DebugEnhancer) | – | ✓ |
| FeatureUnlock | [acidanthera/FeatureUnlock](https://github.com/acidanthera/FeatureUnlock) | [kgp-macPro/FeatureUnlock-Tahoe](https://github.com/kgp-macPro/FeatureUnlock-Tahoe) | ✓ |
| HibernationFixup | [acidanthera/HibernationFixup](https://github.com/acidanthera/HibernationFixup) | – | ✓ |
| iBridged | [Carnations-Botanica/iBridged](https://github.com/Carnations-Botanica/iBridged) | – | – |
| Lilu | [acidanthera/Lilu](https://github.com/acidanthera/Lilu) | – | ✓ |
| MacHyperVSupport | [acidanthera/MacHyperVSupport](https://github.com/acidanthera/MacHyperVSupport) | – | ✓ |
| NoTouchID | [al3xtjames/NoTouchID](https://github.com/al3xtjames/NoTouchID) | – | ✓ |
| RestrictEvents | [acidanthera/RestrictEvents](https://github.com/acidanthera/RestrictEvents) | – | ✓ |
| RTCMemoryFixup | [acidanthera/RTCMemoryFixup](https://github.com/acidanthera/RTCMemoryFixup) | – | ✓ |
| USBToolBox | [USBToolBox/kext](https://github.com/USBToolBox/kext) | – | – |
<!-- /kexts -->

## How it works

- It checks every 6 hours and notifies you. Installing always takes a click and your password.
- It compares the kexts themselves, not their version numbers. NootedRed says 1.0.0 in every pre-release.
- Kexts from the same repository are updated together. You can leave any kext out, such as one you patched yourself.
- It never installs an older version unless you ask for it.
- Folder names such as `BTLEAdvFixup-Tahoe.kext` are kept, and each one gets the build for its macOS.
- The app updates itself from this repository's releases while its window is closed, then comes back in the menu bar. You can turn this off in Settings.
- Updating kexts never changes `config.plist`: boot-args, load order and `MinKernel`/`MaxKernel` stay as they are. The app lists the boot-args that the release notes mention; adding them is up to you.
- It refuses to install when OpenCore Vault is on, when a kext needs a newer Lilu, or when its layout no longer matches `config.plist`.
- Dev builds come from the repository's main branch only, never from someone's pull request. GitHub asks for an account to download them, so they go through [nightly.link](https://nightly.link); the app checks each file against the SHA-256 that GitHub gives.

## Updating OpenCore

Choose **Release** or **Latest build**, then **Prepare the update…**. Nothing is written until you have seen everything:

- **Required files** are replaced together, because OpenCore needs them to be the same version: `OpenCore.efi`, `BOOTx64.efi` (only if it is OpenCore's, never Windows'), `OpenRuntime.efi` and the OpenCore drivers you use.
- **Optional files** are yours to check: other drivers, tools, `HfsPlus.efi`, picker images. The app only replaces files you already have, with one exception: images that the new OpenCanopy cannot start without are added. The list is read from its code, for that exact version.
- **config.plist** is adapted to the new version:
  - [ocvalidate](https://github.com/acidanthera/OpenCorePkg/tree/master/Utilities/ocvalidate), OpenCore's own checker, says which keys are missing or gone. Only those are added or removed. If it has nothing to say, the file is not touched.
  - A new key gets its *Failsafe* value from OpenCore's documentation, which is what OpenCore already does when the key is missing. So nothing changes in how your PC boots. You can pick the sample value instead.
  - Settings that were renamed are carried over. If one is lost for good, you have to accept it.
  - The rest of the file keeps its exact text. The result is compared value by value with the original, then checked again by ocvalidate. If anything is off, nothing is installed.

It refuses to go on with OpenCore Vault, an `OpenCore.efi` signed for UEFI Secure Boot, 32-bit OpenCore, or emulated NVRAM in the old format (`NVRAM > LegacyEnable`).

## Add a repository to the list

The app reads [catalog/repositories.json](catalog/repositories.json) from GitHub, so a repository added there reaches everyone without a new version. For each kext: `original` is the author's repository, `repositories` are the ones to suggest, most followed first. Then run `python3 scripts/readme-kexts.py` to update this page.

Every day, a [workflow](.github/workflows/catalog.yml) opens the kexts published by these repositories, by their forks and by Dortania, and writes who each file belongs to in `builds.json`, on the `catalog` branch.

## If the Mac no longer boots

Keep a bootable USB key with a working EFI. From macOS, use **Go back…** in the app. From Windows or Linux, the previous kexts are on the EFI partition in `EFIKextForkUpdater/precedent`: copy them back to `EFI/OC/Kexts`. After an OpenCore update, copy what is in `EFIKextForkUpdater/opencore-precedent` back into `EFI`.

Backups are in `~/Library/Application Support/EFIKextForkUpdater/Backups`. They include your `config.plist`, so your serial number: don't share them. The app keeps the last 10. **Delete** moves one to the Trash.

## Build

`bash build.sh`, with Xcode or its command line tools.

## Thanks

This app only delivers the work of others. All the credit for the kexts goes to their authors, and each kext keeps its own license. If one of them helps you, go and give its repository a star.

<!-- authors -->
- [0xFireWolf](https://github.com/0xFireWolf): RealtekCardReader, RealtekCardReaderFriend
- [1Revenger1](https://github.com/1Revenger1): ECEnabler, VoodooPS2-Alps
- [acidanthera](https://github.com/acidanthera): AirportBrcmFixup, AppleALC, BrcmPatchRAM, BrightnessKeys, BT4LEContinuityFixup, CPUFriend, CpuTopologySync, CpuTscSync, CryptexFixup, DebugEnhancer, EmeraldSDHC, FeatureUnlock, HibernationFixup, IntelMausi, Lilu, MacHyperVSupport, NVMeFix, RestrictEvents, RTCMemoryFixup, UEFIGraphicsFB, VirtualSMC, VoodooInput, VoodooPS2, WhateverGreen
- [al3xtjames](https://github.com/al3xtjames): NoTouchID
- [aluveitie](https://github.com/aluveitie): RadeonSensor
- [ChefKiss (AppleHax)](https://git.chefkiss.dev/AppleHax): ForgedInvariant, NootedRed, NootRX
- [blankmac](https://github.com/blankmac): AlpsHID
- [Carnations-Botanica](https://github.com/Carnations-Botanica): iBridged
- [cdf](https://github.com/cdf): Innie
- [CloverHackyColor](https://github.com/CloverHackyColor): IntelMausiEthernet
- [DexterSLamb](https://github.com/DexterSLamb): itlwm
- [dfdfwff](https://github.com/dfdfwff): ForbiddenItlwm-Sequoia-AX210
- [dr0pmead](https://github.com/dr0pmead): AppleIGC
- [DrogaBox](https://github.com/DrogaBox): ryzenstatus-utils, SMCAMDProcessor-personal
- [enigma131](https://github.com/enigma131): BrcmPatchRAM
- [Ersiter](https://github.com/Ersiter): Eric-AirportItlwm, Eric-BlueToolFixup
- [Goldfish64](https://github.com/Goldfish64): SerialMouse
- [hexxyan](https://github.com/hexxyan): BlueToolFixup-FixA2DP
- [hieplpvip](https://github.com/hieplpvip): AsusSMC
- [hoaug-tran](https://github.com/hoaug-tran): ForgedInvariant
- [jzrodriguez98](https://github.com/jzrodriguez98): itlwm
- [kgp-macPro](https://github.com/kgp-macPro): AirportItlwm-Tahoe, FeatureUnlock-Tahoe
- [laobamac](https://github.com/laobamac): itlwm, SimpleHDA
- [Lorys89](https://github.com/Lorys89): itlwm
- [lshbluesky](https://github.com/lshbluesky): IntelBluetoothFirmware, WhateverGreen
- [Mieze](https://github.com/Mieze): AtherosE2200Ethernet, IntelLucy, IntelMausiEthernet, LucyRTL8125Ethernet, RTL8111_driver_for_OS_X
- [miyatimusica](https://github.com/miyatimusica): WhateverGreen-IceLake-HDMIB
- [nofendian17](https://github.com/nofendian17): amdhv
- [OpenIntelWireless](https://github.com/OpenIntelWireless): IntelBluetoothFirmware, itlwm
- [retropineaple](https://github.com/retropineaple): ForbiddenItlwm
- [SongXiaoXi](https://github.com/SongXiaoXi): AppleIGC
- [steve12311](https://github.com/steve12311): NootedRed
- [trulyspinach](https://github.com/trulyspinach): SMCAMDProcessor
- [USBToolBox](https://github.com/USBToolBox): kext
- [usr-sse2](https://github.com/usr-sse2): itlwm
- [VoodooI2C](https://github.com/VoodooI2C): VoodooI2C
- [VoodooSMBus](https://github.com/VoodooSMBus): VoodooRMI, VoodooSMBus
- [zhen-zen](https://github.com/zhen-zen): YogaSMC
<!-- /authors -->

Thanks also to:

- [Dortania](https://github.com/dortania) for the [daily builds](https://dortania.github.io/builds/) and the guides.
- [acidanthera](https://github.com/acidanthera) for [OpenCore](https://github.com/acidanthera/OpenCorePkg) and [Lilu](https://github.com/acidanthera/Lilu), which all this relies on.
- [OC Auxiliary Tools](https://github.com/ic005k/OCAuxiliaryTools) by ic005k, which already updated kexts and OpenCore from one place and showed the way. None of its code is used here.
- [5T33Z0](https://github.com/5T33Z0/OCLP4Hackintosh/blob/main/docs/Forks.md) for the list of kext forks still alive.
- [nightly.link](https://github.com/oprypin/nightly.link) by Oleh Prypin, for the dev builds.

This project is not affiliated with any of them.
