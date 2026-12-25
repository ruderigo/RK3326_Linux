"""A folder on the dock: the apps of one kind, as tiles.

The dock holds the system's own windows and one icon per folder, so an app
that is added makes a folder fuller and never the dock longer. Which folder
an app is in follows from the "group" of its dock entry.
"""
import pygame

from .. import gfx as G
from .. import theme as T
from .base import Page

# the folders, in the dock's order: (name, icon, the groups it takes)
FOLDERS = [("CyberForest", "forest", ("cyberforest",)),
           ("Music", "music", ("music", "audio")),
           ("Apps", "apps", None)]              # None: every app no other folder takes


def folder_of(app):
    group = str(app.get("group") or "").lower()
    return next((name for name, _, groups in FOLDERS if groups and group in groups), FOLDERS[-1][0])


def folders(apps):
    """The dock's folder icons for these apps. An empty folder is not shown."""
    out = []
    for name, icon, _ in FOLDERS:
        inside = sorted((a for a in apps if folder_of(a) == name), key=lambda a: a["name"].lower())
        if inside:
            out.append({"name": name, "icon": icon, "ready": True, "folder": inside})
    return out


class FolderPage(Page):
    def __init__(self, app, name):
        super().__init__(app)
        self.title = name
        self.sel, self.top, self.cols, self.ticks = 0, 0, 3, 0
        self.apps = []

    def enter(self):
        self.look()

    def look(self):
        """Read again what is in the folder, staying on the same app."""
        keep = self.current["name"] if self.current else None
        self.apps = next((i["folder"] for i in folders(self.app.dock_apps()) if i["name"] == self.title), [])
        names = [a["name"] for a in self.apps]
        self.sel = names.index(keep) if keep in names else min(self.sel, max(0, len(names) - 1))

    def tick(self):
        self.ticks += 1
        if self.ticks % 5 == 0:
            self.look()                         # an app installed or removed meanwhile

    @property
    def current(self):
        return self.apps[self.sel] if self.sel < len(self.apps) else None

    @property
    def hints(self):
        return ([("A", "open")] if self.apps else []) + [("B", "close")]

    def handle(self, action):
        n = len(self.apps)
        if not n:
            return
        if action in ("left", "right"):
            self.sel = (self.sel + (-1 if action == "left" else 1)) % n
        elif action == "up" and self.sel >= self.cols:
            self.sel -= self.cols
        elif action == "down" and self.sel // self.cols < (n - 1) // self.cols:
            self.sel = min(n - 1, self.sel + self.cols)     # a shorter last row: its end
        elif action == "a":
            self.app.open(self.current)

    @staticmethod
    def note(a):
        return ("not installed", T.DIM) if not a.get("ready", True) else ("set up", T.EMBER) if a.get("needs_setup") else ("", T.DIM)

    def draw(self, surf, f, area):
        if not self.apps:
            G.text(surf, f.mono, "Nothing in here.", (area.x + 16, area.y + 12), T.MUTED)
            return
        about = str(self.current.get("about") or "")
        lines = G.wrap(f.small, about, area.w - 32)[:2] if about else []
        foot = 2 * f.small_line + 8
        box = pygame.Rect(area.x + 12, area.y + 8, area.w - 24, area.h - foot - 12)
        gap = max(8, box.w // 60)
        self.cols = 3
        tw = (box.w - gap * (self.cols - 1)) // self.cols
        words = 2 * f.small_line + 12
        px = max(32, min(tw // 2, box.h // 2 - gap - words))
        px -= px % 2
        th = px + words + 10
        fit = max(1, (box.h + gap) // (th + gap))
        row, rows = self.sel // self.cols, (len(self.apps) - 1) // self.cols + 1
        self.top = max(0, min(self.top, row), row - fit + 1)
        from ..desktop import icon
        for i, a in enumerate(self.apps):
            r, c = divmod(i, self.cols)
            if not self.top <= r < self.top + fit:
                continue
            rect = pygame.Rect(box.x + c * (tw + gap), box.y + (r - self.top) * (th + gap), tw, th)
            on = i == self.sel
            G.box(surf, rect, T.ROW if on else T.PANEL, 12, T.EMBER if on else T.BORDER)
            surf.blit(icon(a.get("icon", ""), a["name"], px, dim=not a.get("ready", True)), (rect.centerx - px // 2, rect.y + 6))
            y = rect.y + 8 + px
            G.text(surf, f.small, G.fit(f.small, a["name"], tw - 12), (rect.centerx, y), T.EMBER_BRIGHT if on else T.TEXT, center=True)
            text, colour = self.note(a)
            if text:
                G.text(surf, f.small, text, (rect.centerx, y + f.small_line), colour, center=True)
            G.spot(rect, lambda i=i: setattr(self, "sel", i))
        if self.top > 0:
            G.text(surf, f.small, "▲", (area.right - 4, area.y), T.MUTED, right=True)
        if self.top + fit < rows:
            G.text(surf, f.small, "▼", (area.right - 4, box.bottom - f.small_line), T.MUTED, right=True)
        for k, ln in enumerate(lines):
            G.text(surf, f.small, ln, (area.x + 16, area.bottom - foot + 2 + k * f.small_line), T.MUTED)
