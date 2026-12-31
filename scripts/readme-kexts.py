#!/usr/bin/env python3
"""Writes the supported kexts and the thanks of README.md from catalog/repositories.json."""
import json, re, pathlib

root = pathlib.Path(__file__).resolve().parent.parent
c = json.loads((root / "catalog/repositories.json").read_text())
CATEGORIES = [
    ("Graphics", "WhateverGreen NootedRed NootRX UEFIGraphicsFB BrightnessKeys"),
    ("Audio", "AppleALC SimpleHDA"),
    ("Wi-Fi", "AirportItlwm itlwm ForbiddenItlwm AirportBrcmFixup"),
    ("Bluetooth", "BTLEAdvFixup IntelBluetoothFirmware BrcmPatchRAM BT4LEContinuityFixup"),
    ("Ethernet", "IntelMausi IntelMausiEthernet IntelLucy AppleIGC RealtekRTL8111 LucyRTL8125Ethernet AtherosE2200Ethernet"),
    ("SMC, sensors and processor", "VirtualSMC AMDRyzenCPUPowerManagement SMCAMDProcessor AMDCCDScheduler GPUSensors RadeonSensor SMCRadeonGPU AsusSMC "
     "YogaSMC ECEnabler CPUFriend CpuTscSync CpuTopologySync ForgedInvariant AMDHV"),
    ("Input", "VoodooI2C VoodooPS2 VoodooPS2-Alps VoodooRMI VoodooSMBus VoodooInput AlpsHID SerialMouse"),
    ("Storage and card readers", "NVMeFix Innie EmeraldSDHC RealtekCardReader RealtekCardReaderFriend"),
    ("System", ""),
]

def link(repo):
    parts = repo.split("/")
    return f"[{'/'.join(parts[-2:])}](https://{repo if len(parts) == 3 else 'github.com/' + repo})"

bundled = {k for v in c["bundled"].values() for k in v}
names = (set(c["kexts"]) | set(c["dortania"])) - {k for k in bundled if k not in c["kexts"]}
placed, out = set(), []
for title, wanted in CATEGORIES:
    group = [k for k in wanted.split() if k in names] if wanted else sorted(names - placed, key=str.lower)
    if title == "Bluetooth": group += [k for k in ("BlueToolFixup", "IntelBTPatcher") if k in names]
    placed |= set(group)
    out += [f"\n**{title}**\n", "| Kext | Original | Forks and variants | Latest build |", "| --- | --- | --- | :---: |"]
    for k in group:
        product = next((p for p, v in c["bundled"].items() if k in v), k)
        original = c["kexts"].get(k, {}).get("original") or c["dortania"][product]
        forks = [r for r in c["kexts"].get(k, {}).get("repositories", []) if r.lower() != original.lower()]
        inside = f" (with {', '.join(c['bundled'][k])})" if k in c["bundled"] else ""
        out.append(f"| {k}{inside} | {link(original)} | {', '.join(map(link, forks)) or '–'} | {'✓' if product in c['dortania'] else '–'} |")

authors = {}
for repo in [r for e in c["kexts"].values() for r in [e["original"], *e["repositories"]]] + list(c["dortania"].values()):
    p = repo.split("/")
    authors.setdefault(p[-2].lower(), (p[-2], f"https://{'/'.join(p[:2]) if len(p) == 3 else 'github.com/' + p[0]}", set()))[2].add(p[-1])
people = [f"- [{'ChefKiss (AppleHax)' if n == 'AppleHax' else n}]({u}): {', '.join(sorted(s, key=str.lower))}" for _, (n, u, s) in sorted(authors.items())]

readme = root / "README.md"
text = readme.read_text()
for tag, lines in (("kexts", out), ("authors", people)):
    text, n = re.subn(rf"(<!-- {tag} -->\n).*?(<!-- /{tag} -->)", lambda m: m[1] + "\n".join(lines).strip() + "\n" + m[2], text, flags=re.S)
    assert n == 1, tag
readme.write_text(text)
