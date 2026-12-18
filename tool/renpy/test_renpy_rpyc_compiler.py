"""Unit tests for the Ren'Py .rpyc translation baker."""
import json
import pickle
import pickletools
import struct
import tempfile
import unittest
from pathlib import Path

import renpy_rpyc_compiler as c

RPYC2 = b"RENPY RPC2"


def _make_slot(meta, nodes):
    return pickle.dumps((meta, nodes), 5)


def _make_rpyc(slot1_bindata, slot2_bindata):
    """Build a minimal RPYC2 archive with slot 1 and slot 2."""
    comp1 = __import__("zlib").compress(slot1_bindata, 3)
    comp2 = __import__("zlib").compress(slot2_bindata, 3)
    header_len = len(RPYC2) + 12 * 3  # slot1, slot2, slot0 terminator
    off1 = header_len
    off2 = off1 + len(comp1)
    out = bytearray(RPYC2)
    out += struct.pack("III", 1, off1, len(comp1))
    out += struct.pack("III", 2, off2, len(comp2))
    out += struct.pack("III", 0, 0, 0)
    out += comp1 + comp2
    out += b"\x00" * 16  # md5 trailer
    return bytes(out)


class StubNode:
    def __init__(self, **kwargs):
        for key, value in kwargs.items():
            setattr(self, key, value)


class Say(StubNode):
    pass


class TranslateSay(StubNode):
    pass


class Menu(StubNode):
    pass


class RenpyRpycCompilerTests(unittest.TestCase):
    def test_menu_caption_tuples_are_translated(self):
        """Menu.items is a list of (caption, condition, block) TUPLES.

        A previous version only accepted list items, so every menu caption in
        strings.rpy silently stayed English (the first screen a player sees).
        """
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            game = root / "game"
            tl = game / "tl" / "chinese"
            tl.mkdir(parents=True)
            (tl / "strings.rpy").write_text(
                'translate chinese strings:\n'
                '\n'
                '    old "Continue with the prologue."\n'
                '    new "继续序章。"\n',
                encoding="utf-8",
            )
            meta = {"version": 5003000, "key": "unlocked"}
            # Real Ren'Py stores each item as a tuple.
            menu = Menu(items=[("Continue with the prologue.", "True", None)])
            rpyc = game / "script.rpyc"
            rpyc.write_bytes(
                _make_rpyc(_make_slot(meta, []), _make_slot(meta, [menu]))
            )
            result = json.loads(c.compile_translated_rpyc(str(game), "chinese"))
            self.assertEqual(result["errors"], [])
            self.assertGreaterEqual(result["stringsReplaced"], 1)
            _, nodes = pickle.loads(c._read_slot_bindata(rpyc.read_bytes(), 2))
            self.assertEqual(nodes[0].items[0][0], "继续序章。")

    def test_ui_strings_inside_long_pyexpr_are_translated(self):
        """UI literals embedded in a longer PyExpr string (e.g.
        ``FileTime(..., empty=_("empty slot"))``) are missed by the exact
        ``_("...")`` whole-string match. They must be found by substring
        scanning and rewritten in place, otherwise the Save/Load screen
        keeps showing English labels next to the Chinese dialogue.
        """
        expression = (
            'FilePageNameInputValue(pattern=_("Page {}"), '
            'auto=_("Automatic saves"), quick=_("Quick saves"))'
        )
        filetime = (
            'FileTime(slot, format=_("{#file_time}%A, %B %d %Y, %H:%M"), '
            'empty=_("empty slot"))'
        )
        with tempfile.TemporaryDirectory() as temporary:
            game = Path(temporary) / "game"
            tl = game / "tl" / "chinese"
            tl.mkdir(parents=True)
            # A template is required to enter the baking path; the built-in UI
            # table is then applied on top of it.
            (tl / "strings.rpy").write_text(
                'translate chinese strings:\n'
                '\n'
                '    old "Continue with the prologue."\n'
                '    new "继续序章。"\n',
                encoding="utf-8",
            )
            meta = {"version": 5003000, "key": "unlocked"}
            node = StubNode(expr=expression, code=filetime)
            rpyc = game / "script.rpyc"
            rpyc.write_bytes(
                _make_rpyc(_make_slot(meta, []), _make_slot(meta, [node]))
            )
            result = json.loads(c.compile_translated_rpyc(str(game), "chinese"))
            self.assertEqual(result["errors"], [])
            self.assertGreaterEqual(result["filesRewritten"], 1)
            _, nodes = pickle.loads(c._read_slot_bindata(rpyc.read_bytes(), 2))
            self.assertIn("第 {} 页", nodes[0].expr)
            self.assertIn("自动存档", nodes[0].expr)
            self.assertIn("快速存档", nodes[0].expr)
            self.assertIn("空存档位", nodes[0].code)

    def test_bakes_both_slot1_say_and_slot2_translate_say(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            game = root / "game"
            tl = game / "tl" / "chinese"
            tl.mkdir(parents=True)

            # Translation template: source comment + Chinese new line.
            (tl / "script.rpy").write_text(
                'translate chinese script_abc123:\n'
                '\n'
                '    # "Hello world"\n'
                '    # TODO\n'
                '    "你好世界"\n',
                encoding="utf-8",
            )

            meta = {"version": 5003000, "key": "unlocked"}
            # Slot 1: plain Say (no identifier), English text.
            slot1_nodes = [Say(what="Hello world")]
            # Slot 2: TranslateSay with identifier, English text.
            slot2_nodes = [TranslateSay(identifier="script_abc123", what="Hello world")]

            rpyc = game / "script.rpyc"
            rpyc.write_bytes(
                _make_rpyc(_make_slot(meta, slot1_nodes), _make_slot(meta, slot2_nodes))
            )

            result = json.loads(c.compile_translated_rpyc(str(game), "chinese"))

            self.assertEqual(result["filesRewritten"], 1)
            self.assertEqual(result["dialoguesReplaced"], 2)  # one per slot
            self.assertEqual(result["errors"], [])

            raw = rpyc.read_bytes()
            _, nodes1 = pickle.loads(c._read_slot_bindata(raw, 1))
            _, nodes2 = pickle.loads(c._read_slot_bindata(raw, 2))
            self.assertEqual(nodes1[0].what, "你好世界")
            self.assertEqual(nodes2[0].what, "你好世界")

    def test_source_map_from_template_comment(self):
        with tempfile.TemporaryDirectory() as temporary:
            tl = Path(temporary) / "tl" / "chinese"
            tl.mkdir(parents=True)
            (tl / "script.rpy").write_text(
                'translate chinese script_abc123:\n'
                '\n'
                '    # "Hello world"\n'
                '    # TODO\n'
                '    "你好世界"\n',
                encoding="utf-8",
            )
            dialog, strings, source = c.parse_translation_templates(tl, "chinese")
            self.assertEqual(dialog, {"script_abc123": "你好世界"})
            self.assertEqual(source, {"Hello world": "你好世界"})

    def test_patch_preserves_pickle_structure_and_frame(self):
        """Substitution must not change node layout (else Ren'Py crashes)."""
        import pickletools
        import io
        meta = {"version": 5003000, "key": "unlocked"}
        slot1 = _make_slot(meta, [Say(what="Hello world")])
        patched, count = c._patch_bindata_strings(slot1, {"Hello world": "你好世界"})
        self.assertEqual(count, 1)
        before = io.StringIO()
        after = io.StringIO()
        pickletools.dis(slot1, out=before)
        pickletools.dis(patched, out=after)
        self.assertEqual(before.getvalue().count("NEWOBJ"), after.getvalue().count("NEWOBJ"))
        self.assertEqual(before.getvalue().count("MEMOIZE"), after.getvalue().count("MEMOIZE"))
        # Must still load (FRAME length corrected after length change).
        _, nodes = pickle.loads(patched)
        self.assertEqual(nodes[0].what, "你好世界")

    def test_fixes_every_frame_in_multi_frame_pickle(self):
        """A pickle with several FRAME segments must have all lengths fixed.

        Ren'Py loads with pickle.Unpickler(BytesIO(...)) (streaming), which
        validates every FRAME length. Fixing only the first frame leaves the
        later ones inconsistent and the game crashes on startup.
        """
        import io
        import struct

        # Build a multi-frame pickle: protocol 5 frames at 64 KiB boundaries.
        # Use a large payload so pickle emits more than one FRAME opcode.
        raw = pickle.dumps(({"version": 5003000}, [Say(what="x" * 70000)]), 5)
        # Count frames; if only one, still valid (some builds emit one).
        frames = [pos for op, arg, pos in pickletools.genops(raw) if op.name == "FRAME"]
        self.assertGreaterEqual(len(frames), 1)

        # Replace a string that appears twice so lengths change.
        patched, count = c._patch_bindata_strings(
            raw, {"x" * 70000: "你" * 40000}
        )
        self.assertEqual(count, 1)
        # Streaming load must succeed.
        pickle.Unpickler(io.BytesIO(patched)).load()

        # Every frame length must equal the distance to the next frame.
        frames = [pos for op, arg, pos in pickletools.genops(patched) if op.name == "FRAME"]
        for index, pos in enumerate(frames):
            next_pos = frames[index + 1] if index + 1 < len(frames) else len(patched)
            length = struct.unpack("<Q", patched[pos + 1:pos + 9])[0]
            self.assertEqual(length, next_pos - (pos + 9))

    def test_rebuild_rpyc_preserves_slot1_when_replacing_slot2(self):
        with tempfile.TemporaryDirectory() as temporary:
            raw = _make_rpyc(b"slot1", b"slot2")
            rebuilt = c._rebuild_rpyc(raw, 2, b"new-slot2")
            self.assertEqual(c._read_slot_bindata(rebuilt, 1), b"slot1")
            self.assertEqual(c._read_slot_bindata(rebuilt, 2), b"new-slot2")
            self.assertEqual(rebuilt[-16:], raw[-16:])


if __name__ == "__main__":
    unittest.main()
