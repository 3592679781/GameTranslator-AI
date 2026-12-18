"""Unit tests for the Android Ren'Py Python bridge without game files."""
import json
import logging
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest.mock import patch

from renpy_bridge import bake_translations, extract_rpyc_translations, inspect_rpa_archives


class RenpyBridgeTests(unittest.TestCase):
    def test_uses_game_directory_and_reports_extraction_statistics(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            game = root / "game"
            game.mkdir()
            fake = types.ModuleType("rpycdec.translate")
            calls = {}

            def extract(game_dir, output_dir, language, **kwargs):
                calls.update(game_dir=game_dir, output_dir=output_dir, language=language, **kwargs)
                return {
                    "files_processed": 2, "dialogues_found": 7,
                    "strings_found": 3, "dialogues_written": 7,
                    "strings_written": 3, "tl_dir": str(game / "tl" / "chinese"),
                }

            fake.extract_translations = extract
            package = types.ModuleType("rpycdec")
            package.__path__ = []
            with patch.dict(sys.modules, {"rpycdec": package, "rpycdec.translate": fake}):
                result = json.loads(extract_rpyc_translations(str(root)))

            self.assertEqual(calls["game_dir"], str(game))
            self.assertEqual(calls["output_dir"], str(game))
            self.assertEqual(calls["language"], "chinese")
            self.assertTrue(calls["include_dialogues"])
            self.assertTrue(calls["include_strings"])
            self.assertEqual(result["dialoguesFound"], 7)
            self.assertEqual(result["stringsFound"], 3)
            self.assertEqual(result["filesProcessed"], 2)

    def test_accepts_workspace_without_nested_game_directory(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fake = types.ModuleType("rpycdec.translate")
            calls = {}
            def extract(game_dir, output_dir, language, **kwargs):
                calls["game_dir"] = game_dir
                return {"files_processed": 0, "dialogues_found": 0, "strings_found": 0}
            fake.extract_translations = extract
            package = types.ModuleType("rpycdec")
            package.__path__ = []
            with patch.dict(sys.modules, {"rpycdec": package, "rpycdec.translate": fake}):
                result = json.loads(extract_rpyc_translations(str(root)))
            self.assertEqual(calls["game_dir"], str(root))
            self.assertEqual(result["dialoguesFound"], 0)

    def test_inspects_sealed_rpa4_script_metadata_without_reading_members(self):
        with tempfile.TemporaryDirectory() as temporary:
            archive = Path(temporary) / "sealed.rpa"
            archive.write_bytes(b"RPA-4.0 " + b"fake-header")
            fake = types.ModuleType("rpycdec.rpa")
            calls = {}

            def walk(stream, handler, suffixes=None):
                calls["suffixes"] = suffixes
                handler(types.SimpleNamespace(name="game/script.rpyc", size=321, sealed=True),
                        lambda: self.fail("metadata inspection must not read member bytes"))
                handler(types.SimpleNamespace(name="game/extra.rpym", size=123, sealed=True),
                        lambda: self.fail("metadata inspection must not read member bytes"))

            fake.walk_rpa = walk
            package = types.ModuleType("rpycdec")
            package.__path__ = []
            with patch.dict(sys.modules, {"rpycdec": package, "rpycdec.rpa": fake}):
                result = json.loads(inspect_rpa_archives([str(archive)]))

            self.assertEqual(result[0]["format"], "RPA-4.0")
            self.assertEqual(result[0]["scriptCount"], 2)
            self.assertEqual(result[0]["sealedCount"], 2)
            self.assertEqual(result[0]["scriptNames"], ["game/script.rpyc", "game/extra.rpym"])
            self.assertEqual(calls["suffixes"], (".rpy", ".rpym", ".rpyc", ".rpymc"))

    def test_skips_non_rpa4_archives(self):
        with tempfile.TemporaryDirectory() as temporary:
            archive = Path(temporary) / "legacy.rpa"
            archive.write_bytes(b"RPA-3.0 ")
            result = json.loads(inspect_rpa_archives([str(archive)]))
            self.assertIsNone(result[0]["format"])
            self.assertEqual(result[0]["scriptCount"], 0)

    def test_bake_translations_reports_stats(self):
        fake = types.ModuleType("renpy_rpyc_compiler")
        fake.compile_translated_rpyc = lambda game_dir, language: json.dumps({
            "filesScanned": 3, "filesRewritten": 2,
            "dialoguesReplaced": 10, "stringsReplaced": 4, "errors": [],
        })
        with patch.dict(sys.modules, {"renpy_rpyc_compiler": fake}):
            result = json.loads(bake_translations("/tmp/game", "chinese"))
        self.assertEqual(result["filesScanned"], 3)
        self.assertEqual(result["dialoguesReplaced"], 10)
        self.assertEqual(result["stringsReplaced"], 4)

    def test_bake_translations_wraps_compiler_errors(self):
        fake = types.ModuleType("renpy_rpyc_compiler")
        def boom(game_dir, language):
            raise RuntimeError("bad rpyc")
        fake.compile_translated_rpyc = boom
        with patch.dict(sys.modules, {"renpy_rpyc_compiler": fake}):
            result = json.loads(bake_translations("/tmp/game", "chinese"))
        self.assertEqual(result["filesRewritten"], 0)
        self.assertTrue(any("bad rpyc" in error for error in result["errors"]))

    def test_rejects_missing_workspace(self):
        with self.assertRaisesRegex(ValueError, "workspace does not exist"):
            extract_rpyc_translations("/path/that/does/not/exist")


if __name__ == "__main__":
    unittest.main()
