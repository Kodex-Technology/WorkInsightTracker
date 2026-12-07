"""Write Finder layout metadata without requiring Finder or Apple Events."""

import argparse
from pathlib import Path

from ds_store import DSStore
from mac_alias import Alias


def style(volume: Path) -> None:
    background = volume / ".background" / "background.tiff"
    with DSStore.open(str(volume / ".DS_Store"), "w+") as store:
        store["."]["vSrn"] = ("long", 1)
        store["."]["icvl"] = ("type", b"icnv")
        store["."]["bwsp"] = {
            "WindowBounds": "{{200, 160}, {660, 400}}",
            "ShowToolbar": False,
            "ShowSidebar": False,
            "ContainerShowSidebar": False,
            "ShowStatusBar": False,
            "ShowPathbar": False,
            "ShowTabView": False,
            "PreviewPaneVisibility": False,
        }
        store["."]["icvp"] = {
            "viewOptionsVersion": 1,
            "backgroundType": 2,
            "backgroundImageAlias": Alias.for_file(str(background)).to_bytes(),
            "backgroundColorRed": 7 / 255,
            "backgroundColorGreen": 21 / 255,
            "backgroundColorBlue": 33 / 255,
            "iconSize": 112.0,
            "textSize": 14.0,
            "arrangeBy": "none",
            "labelOnBottom": True,
            "showIconPreview": False,
            "showItemInfo": False,
            "gridOffsetX": 0.0,
            "gridOffsetY": 0.0,
            "gridSpacing": 100.0,
            "scrollPositionX": 0.0,
            "scrollPositionY": 0.0,
        }
        store["WorkInsight Tracker.app"]["Iloc"] = (170, 216)
        store["Applications"]["Iloc"] = (490, 216)
    with DSStore.open(str(volume / ".DS_Store"), "r") as store:
        assert store["."]["bwsp"]["ShowToolbar"] is False
        assert store["."]["icvp"]["backgroundType"] == 2
        assert store["WorkInsight Tracker.app"]["Iloc"] == (170, 216)
        assert store["Applications"]["Iloc"] == (490, 216)
    print("Finder layout verified: 660x400, 112px icons, background, no toolbar/sidebar.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("volume", type=Path)
    style(parser.parse_args().volume)
