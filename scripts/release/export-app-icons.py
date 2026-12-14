#!/usr/bin/env python3
"""Compile the alternate app icons in brand/AppIcons into the icon bundles the app ships.

Each Icon Composer document becomes resources/AppIcons/<Name>.xpc, a bundle that holds
only the compiled catalog, an ICNS fallback and an Info.plist naming them. The system
draws the icon of such a bundle from its layered artwork in the current icon style, so
the app and its Dock tile plug-in can ask for the bundle's icon instead of shipping one
flat picture per style.
"""
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "brand/AppIcons"
RESOURCES = ROOT / "resources"
OUTPUT = RESOURCES / "AppIcons"


def export(icon, deployment, temporary):
    name = icon.stem
    compiled = Path(temporary) / name
    compiled.mkdir()
    subprocess.run(["xcrun", "--sdk", "macosx", "actool", "--compile", compiled, "--platform", "macosx",
                    "--target-device", "mac", "--minimum-deployment-target", deployment,
                    "--app-icon", name, "--output-partial-info-plist", compiled / "icon.plist", icon],
                   check=True, stdout=subprocess.DEVNULL)
    bundle = OUTPUT / f"{name}.xpc"
    if bundle.exists():
        shutil.rmtree(bundle)
    resources = bundle / "Contents/Resources"
    resources.mkdir(parents=True)
    for filename in ["Assets.car", f"{name}.icns"]:
        shutil.copyfile(compiled / filename, resources / filename)
    with open(bundle / "Contents/Info.plist", "wb") as output:
        plistlib.dump({
            "CFBundleIdentifier": f"com.mayjunejuly.crack.icon.{name}",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": name,
            "CFBundlePackageType": "BNDL",
            "CFBundleIconFile": name,
            "CFBundleIconName": name,
        }, output)
    print(bundle.relative_to(ROOT))


if __name__ == "__main__":
    deployment = subprocess.check_output(
        ["plutil", "-extract", "LSMinimumSystemVersion", "raw", RESOURCES / "Info.plist"], text=True).strip()
    icons = sorted(SOURCES.glob("*.icon"))
    with tempfile.TemporaryDirectory(prefix="crack-app-icons-") as temporary:
        for icon in icons:
            export(icon, deployment, temporary)
    # Bundles whose document is gone are not shipped any more.
    names = {icon.stem for icon in icons}
    for bundle in OUTPUT.glob("*.xpc") if OUTPUT.is_dir() else []:
        if bundle.stem not in names:
            shutil.rmtree(bundle)
            print(f"removed {bundle.relative_to(ROOT)}")
