"""Build and verify Finder's drag-install view. Requires ds_store and mac_alias on the build Mac only."""
from pathlib import Path
from ds_store import DSStore
from mac_alias import Alias
import subprocess

BOUNDS = "{{180, 140}, {680, 416}}"
POSITIONS = {"UVZ Reader Lab.app": (167, 213), "Applications": (513, 213)}
BACKGROUND = ".background/Install.tiff"


def build(stage, app, version, output):
    def run(*args):
        subprocess.run(list(map(str, args)), check=True, stdout=subprocess.DEVNULL)
    root = Path(__file__).resolve().parent
    folder = stage/"disk"
    folder.mkdir()
    run("ditto", "--norsrc", app, folder/app.name)
    (folder/"Applications").symlink_to("/Applications")
    run("swift", root/"InstallerBackground.swift", stage, version)
    (folder/".background").mkdir()
    run("tiffutil", "-cathidpicheck", stage/"Install1.tiff", stage/"Install2.tiff",
        "-out", folder/BACKGROUND)
    name = "UVZ Reader Lab " + version
    writable = stage/"stage.dmg"
    run("hdiutil", "create", "-volname", name, "-srcfolder", folder, "-fs", "HFS+",
        "-format", "UDRW", writable)
    mount = stage.resolve()/name
    mount.mkdir()
    run("hdiutil", "attach", "-nobrowse", "-noautoopen", "-mountpoint", mount, writable)
    try:
        image = Alias.for_file(str(mount/BACKGROUND))
        assert image.target.posix_path == ("/" + BACKGROUND).encode()
        image.volume.posix_path = ("/Volumes/" + name).encode()
        with DSStore.open(str(mount/".DS_Store"), "w+") as db:
            db["."]["vSrn"] = ("long", 1)
            db["."]["icvl"] = ("type", b"icnv")
            db["."]["bwsp"] = dict(WindowBounds=BOUNDS, ShowStatusBar=False,
                ContainerShowSidebar=False, ShowTabView=False, ShowToolbar=False,
                ShowPathbar=False, ShowSidebar=False, PreviewPaneVisibility=False)
            db["."]["icvp"] = dict(viewOptionsVersion=1, backgroundType=2,
                backgroundColorRed=1., backgroundColorGreen=1., backgroundColorBlue=1.,
                backgroundImageAlias=image.to_bytes(), arrangeBy="none", iconSize=112.,
                textSize=14., gridSpacing=100., gridOffsetX=0., gridOffsetY=0.,
                showIconPreview=False, showItemInfo=False, labelOnBottom=True,
                scrollPositionX=0., scrollPositionY=0.)
            for item, location in POSITIONS.items():
                db[item]["Iloc"] = location
    finally:
        run("hdiutil", "detach", mount)
    run("hdiutil", "convert", writable, "-format", "UDZO", "-o", output)


def verify(mount):
    assert {p.name for p in mount.iterdir() if not p.name.startswith(".")} == set(POSITIONS)
    assert (mount/BACKGROUND).is_file()
    with DSStore.open(str(mount/".DS_Store"), "r") as db:
        assert db["."]["bwsp"]["WindowBounds"] == BOUNDS
        assert db["."]["icvl"][1] == b"icnv"
        style = db["."]["icvp"]
        assert style["backgroundType"] == 2 and style["iconSize"] == 112
        alias = Alias.from_bytes(style["backgroundImageAlias"])
        assert alias.target.posix_path == "/" + BACKGROUND
        assert alias.target.cnid == (mount/BACKGROUND).stat().st_ino
        assert b"/Users/" not in style["backgroundImageAlias"]
        for item, location in POSITIONS.items():
            assert tuple(db[item]["Iloc"]) == location
