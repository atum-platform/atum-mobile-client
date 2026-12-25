"""HDR2: no header ledge. Every app presentation goes through the one seam.

iOS 26 resolves a scroll view's `automatic` top edge under a bar to the hard
style: a divider over a flat opaque band (the "ledge" the owner reported on
every page, 1 Dec 2026). `atumDesign` pins the soft edge for the tabs and
pushed screens; sheets and full-screen covers are separate presentation
hierarchies, so the app presents them only through `atumSheet` /
`atumFullScreenCover` (ios/App/DesignSystem/AtumKitAppSupport.swift), which
put the soft edge on the presented root. UIKit scroll views the SwiftUI
modifier cannot reach set it themselves.
"""

from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/App"
SEAM = APP / "DesignSystem/AtumKitAppSupport.swift"

BARE_PRESENTATION = re.compile(r"\.(sheet|fullScreenCover)\(\s*(isPresented|item)\s*:")
HARD_EDGE = re.compile(r"scrollEdgeEffectStyle\(\s*\.(hard|automatic)\b|EdgeEffect\.style\s*=\s*\.(hard|automatic)\b")
OPAQUE_BAR = re.compile(r"configureWithOpaqueBackground|UINavigationBarAppearance|toolbarBackground\(\s*\.visible")
UIKIT_SCROLL = re.compile(r"\b(UIScrollView|PDFView|UITableView|UICollectionView)\(\)")
# spec/look-pack/v1.3 Rendering 4: on an app page whose declared controls tone
# reads against its page base, Atum's bar must stand on an opaque Atum surface.
# Only that conflict case (`backsControls`) shows the native toolbar background.
OPAQUE_BAR_ALLOWED = {
    ("ios/App/Chat/Views/SafariView.swift", ".toolbarBackground(.visible, for: .navigationBar)"),
}


def code_lines(path):
    """(line number, text) of each line, without `//` comments."""
    for number, line in enumerate(path.read_text().splitlines(), 1):
        code = line.split("//", 1)[0]
        if code.strip():
            yield number, code


def app_sources():
    return sorted(path for path in APP.rglob("*.swift") if path.is_file())


class ScrollEdgeSeamTests(unittest.TestCase):
    def test_seam_pins_the_soft_vertical_edge(self):
        text = SEAM.read_text()
        self.assertIn("scrollEdgeEffectStyle(.soft, for: .vertical)", text)
        design = text[text.index("func atumDesign(visual"):]
        self.assertIn(".atumSoftScrollEdges()", design[:design.index("\n    }")])
        for helper in ("func atumSheet<Content", "func atumSheet<Item", "func atumFullScreenCover<Content",
                       "func atumFullScreenCover<Item"):
            start = text.index(helper)
            body = text[start:text.index("\n    }", start)]
            self.assertIn(".atumSoftScrollEdges()", body, helper)

    def test_every_sheet_and_cover_uses_the_seam(self):
        bare = []
        for path in app_sources():
            if path == SEAM:
                continue
            for number, code in code_lines(path):
                if BARE_PRESENTATION.search(code):
                    bare.append(f"{path.relative_to(ROOT)}:{number}: {code.strip()}")
        self.assertEqual(bare, [], "present with atumSheet / atumFullScreenCover, not .sheet / .fullScreenCover")

    def test_no_hard_edge_or_opaque_bar(self):
        found = []
        for path in app_sources():
            for number, code in code_lines(path):
                relative = str(path.relative_to(ROOT))
                if OPAQUE_BAR.search(code) and (relative, code.strip()) in OPAQUE_BAR_ALLOWED:
                    continue
                if HARD_EDGE.search(code) or OPAQUE_BAR.search(code):
                    found.append(f"{relative}:{number}: {code.strip()}")
        self.assertEqual(found, [], "a hard scroll edge or an opaque bar is the ledge")

    def test_allowed_opaque_bar_is_only_the_v13_conflict_backing(self):
        for relative, line in OPAQUE_BAR_ALLOWED:
            text = (ROOT / relative).read_text()
            self.assertEqual(text.count(line), 1, relative)
            before = text[:text.index(line)].splitlines()[-4:]
            self.assertTrue(any("if backsControls {" in row for row in before), relative)

    def test_uikit_scroll_views_set_the_soft_edge(self):
        missing = []
        for path in app_sources():
            text = "\n".join(code for _, code in code_lines(path))
            if UIKIT_SCROLL.search(text) and "atumSoftScrollEdges" not in text:
                missing.append(str(path.relative_to(ROOT)))
        self.assertEqual(missing, [], "a UIKit scroll view the SwiftUI modifier does not reach")

    def test_chat_transcript_collection_bleeds_into_vertical_safe_area_with_soft_edges(self):
        """REQ-CHAT-BOTTOM-LEDGE-LIQUID-GLASS-01: the native UICollectionView
        transcript must ignore vertical container safe areas so it flows behind
        both the top navigation bar and `.safeAreaBar(edge: .bottom)` with
        iOS 26 Liquid Glass soft scroll edges on both edges, without ignoring
        the keyboard safe area."""
        path = APP / "Chat/Views/TranscriptView.swift"
        code = "\n".join(line for _, line in code_lines(path))
        self.assertIn("view.atumSoftScrollEdges()", code)
        self.assertIn("setContentScrollView(collectionView, for: .all)", code)
        start = code.index("TranscriptCollectionRepresentable(")
        call_site = code[start:code.index(".onAppear", start)]
        self.assertIn(
            ".ignoresSafeArea(.container, edges: .vertical)",
            call_site,
            "TranscriptCollectionRepresentable must bleed behind top nav bar and bottom safeAreaBar",
        )
        self.assertNotIn(
            ".ignoresSafeArea()",
            call_site,
            "must not ignore .keyboard safe area (would hide bottom messages behind keyboard)",
        )

    def test_root_header_veil_is_the_ground_and_never_a_ledge(self):
        """UI-HEADERS-GLASS: the root header's separation is a translucent veil of the
        page's own ground (invisible at rest), reached through the one shared insets
        modifier, with no divider, no material band, and no touch or VoiceOver target."""
        text = (APP / "Shell/RootTabs.swift").read_text()
        insets = text[text.index("func phoneRootHeaderInsets"):]
        self.assertIn(".phoneRootHeaderSurface()", insets[:insets.index("\n    }")])
        start = text.index("struct PhoneRootHeaderSurface")
        veil = text[start:text.index("\n}\n", start)]
        self.assertIn("atum.color(.ground, scheme: scheme)", veil)
        self.assertIn("accessibilityReduceTransparency", veil)
        self.assertIn(".allowsHitTesting(false)", veil)
        self.assertIn(".accessibilityHidden(true)", veil)
        code = "\n".join(line.split("//", 1)[0] for line in veil.splitlines())
        for ledge in ("Divider(", "Material", ".bar", ".hard"):
            self.assertNotIn(ledge, code, f"the header veil must not draw {ledge}")
        self.assertIsNone(
            re.search(r"frame\(\s*height\s*:\s*1\b", code),
            "the header veil must not draw a 1 pt hairline",
        )


if __name__ == "__main__":
    unittest.main()
