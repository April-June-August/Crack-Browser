#!/usr/bin/env python3
"""Export the checked-in app icons and borderless marks from the Icon Composer document."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
ICON = ROOT / "brand/AppIcon.icon"
RESOURCES = ROOT / "resources"


def borderless_svg(output):
    svg = "http://www.w3.org/2000/svg"
    ET.register_namespace("", svg)
    # Fit the woodpecker and branch to the square used by the onboarding and dialog views.
    mark = ET.Element(f"{{{svg}}}svg", width="768", height="768", viewBox="128 128 768 768")
    document = json.loads((ICON / "icon.json").read_text())
    for group in reversed(document["groups"]):
        for layer in reversed(group["layers"]):
            asset = ICON / "Assets" / layer["image-name"]
            artwork = ET.parse(asset).getroot()
            # Composer scopes SVG paint servers per layer. A standalone SVG shares one namespace.
            ids = {item.get("id"): f"{asset.stem}-{item.get('id')}"
                   for item in artwork.iter() if item.get("id")}
            for item in artwork.iter():
                for name, value in list(item.attrib.items()):
                    if name == "id":
                        item.set(name, ids[value])
                    elif value.startswith("url(#") and value.endswith(")"):
                        item.set(name, f"url(#{ids[value[5:-1]]})")
            mark.extend(artwork)
    ET.indent(mark, space="  ")
    ET.ElementTree(mark).write(output, encoding="utf-8", xml_declaration=True)


def export(output):
    output = Path(output)
    brand = output / "brand"
    brand.mkdir()
    deployment = subprocess.check_output(
        ["plutil", "-extract", "LSMinimumSystemVersion", "raw", RESOURCES / "Info.plist"], text=True).strip()
    subprocess.run(["xcrun", "--sdk", "macosx", "actool", "--compile", output, "--platform", "macosx",
                    "--target-device", "mac", "--minimum-deployment-target", deployment,
                    "--app-icon", ICON.stem, "--output-partial-info-plist", output / "icon.plist", ICON], check=True)
    developer = os.environ.get("DEVELOPER_DIR") or subprocess.check_output(["xcode-select", "-p"], text=True).strip()
    renderer = Path(developer).parent / "Applications/Icon Composer.app/Contents/Executables/ictool"
    subprocess.run([renderer, ICON, "--export-image", "--output-file", output / "AppIcon.png",
                    "--platform", "macOS", "--rendition", "Default", "--width", "256", "--height", "256",
                    "--scale", "1", "--design-generation", "27"], check=True)

    artwork = brand / "crack-mark.svg"
    borderless_svg(artwork)
    for filename, size in [("crack-mark.png", 256), ("crack-mark@2x.png", 512)]:
        subprocess.run(["magick", "-background", "none", artwork, "-resize", f"{size}x{size}",
                        "-strip", brand / filename], check=True)
    subprocess.run(["magick", brand / "crack-mark.png", "-colorspace", "Gray", "-strip",
                    brand / "crack-mark-mono.png"], check=True)

    for filename in ["AppIcon.icns", "Assets.car"]:
        shutil.copyfile(output / filename, RESOURCES / filename)
    shutil.copytree(brand, RESOURCES / "brand", dirs_exist_ok=True)
    shutil.copyfile(output / "AppIcon.png", ROOT / "brand/AppIcon.png")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="crack-brand-") as temporary:
        export(temporary)
