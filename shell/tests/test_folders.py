"""The dock's folders: which app is in which, opening one, and the way back.

    python3 tests/test_folders.py
"""
import glob
import json
import os
import sys

os.environ.setdefault("SDL_VIDEODRIVER", "dummy")
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))
import pygame

from rkshell import app as A
from rkshell import gfx as G
from rkshell.pages.folder import FolderPage, folder_of, folders
from rkshell.pages.stumpsetup import StumpSetupPage
from rkshell.system import DemoSystem

pygame.display.init()
pygame.font.init()
pygame.display.set_mode((1, 1))
IMAGE = os.path.join(HERE, "..", "..", "overlay", "usr", "share", "rk", "apps")


def open_folder(app, name):
    app.dock.sel = next(i for i, it in enumerate(app.dock.items) if it["name"] == name)
    app.handle("a")
    assert isinstance(app.window, FolderPage) and app.window.title == name
    return app.window


def test_the_image_s_own_entries():
    got = {a["name"]: folder_of(a) for a in (json.load(open(f)) for f in glob.glob(IMAGE + "/*.json"))}
    assert got.pop("Games") and got == {"FireFly": "CyberForest", "Stump": "CyberForest", "Ember": "Music",
                                        "decks4all": "Music", "Provisioner": "Apps"}, got


def test_sorting():
    assert [folder_of({"group": g}) for g in ("audio", "Music", "Comms", "", None)] == ["Music", "Music", "Apps", "Apps", "Apps"]
    assert [f["name"] for f in folders([{"name": "x", "group": "Audio"}])] == ["Music"]       # no empty folder
    assert folders([]) == []


def test_the_dock_holds_windows_and_folders():
    app = A.App(DemoSystem(), pygame.Surface((720, 720)))
    names = [i["name"] for i in app.dock.items]
    assert names == [w.title for w in A.WINDOWS] + ["CyberForest", "Music", "Apps"], names


def test_open_an_app_and_come_back():
    s = DemoSystem()
    real = s.apps
    s.apps = lambda: [dict(a, exec=["x"]) for a in real()]
    app = A.App(s, pygame.Surface((720, 720)))
    page = open_folder(app, "Music")
    assert [a["name"] for a in page.apps] == ["decks4all", "Ember"]
    app.draw()
    app.handle("a")
    assert app.launch == ["x"] and app.launch_item["name"] == "decks4all"
    assert app.window is page                       # the app ends: still in the folder
    app.launch = None
    app.handle("b")
    assert app.window is None


def test_setup_goes_back_to_its_folder():
    app = A.App(DemoSystem(), pygame.Surface((720, 720)))
    page = open_folder(app, "CyberForest")
    page.sel = [a["name"] for a in page.apps].index("Stump")
    app.handle("a")
    assert isinstance(app.window, StumpSetupPage)
    app.handle("b")
    assert app.window is page
    app.handle("b")
    assert app.window is None


def test_not_installed_says_where():
    app = A.App(DemoSystem(), pygame.Surface((720, 720)))
    page = open_folder(app, "Apps")
    page.sel = [a["name"] for a in page.apps].index("Provisioner")
    app.handle("a")
    assert app.launch is None and "AppManager" in app.toast_text and app.window is page


def test_moving_and_the_pointer():
    s = DemoSystem()
    s.apps = lambda: [{"name": f"App {i:02d}", "ready": True} for i in range(11)]
    for size in ((720, 720), (480, 320)):
        app = A.App(s, pygame.Surface(size))
        page = open_folder(app, "Apps")
        for action, sel in (("down", 3), ("down", 6), ("down", 9), ("down", 9), ("right", 10), ("right", 0), ("left", 10),
                            ("up", 7), ("down", 10)):
            app.handle(action)
            app.draw()
            assert page.sel == sel, (size, action, page.sel)
            assert any(select for _, select, _ in G.spots)          # the chosen row is on the screen
        r, select, _ = next(x for x in G.spots if x[1])
        select()
        assert page.sel != 10


def test_an_app_removed_while_open():
    s = DemoSystem()
    app = A.App(s, pygame.Surface((720, 720)))
    page = open_folder(app, "Music")
    page.sel = 1
    s.apps = lambda: []
    page.look()
    app.draw()
    app.handle("a")
    assert page.apps == [] and app.launch is None


if __name__ == "__main__":
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
