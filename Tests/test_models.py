"""Model installation tests. All downloads use local stand-ins."""
import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from Scripts import models


class ModelTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.cache = self.root / "downloads"
        self.cache.mkdir()
        self.packed = self.root / "models"
        self.packed.mkdir()
        folders = patch.multiple(models, CACHE=self.cache, MODELS=self.packed)
        folders.start()
        self.addCleanup(folders.stop)

    def download(self, body):
        def respond(arguments, **_):
            Path(arguments[arguments.index("-o") + 1]).write_bytes(body)

        return patch.object(models.subprocess, "run", side_effect=respond)

    def test_quota_page_is_not_a_model(self):
        with self.download(b"<html>Google Drive - Quota exceeded</html>"):
            with self.assertRaisesRegex(models.Unavailable, "download limit"):
                models.fetch("es.zip", "https://example.test", "abc")
        self.assertEqual(list(self.cache.iterdir()), [])

    def test_spanish_requires_an_explicit_beta_build(self):
        for mode, languages in [("en", ["en"]), ("beta", ["en", "es"])]:
            with patch.object(models, "prepare") as prepare:
                self.assertEqual(models.prepare_languages(mode, None, "helper"), languages)
                self.assertEqual([call.args[0] for call in prepare.call_args_list], languages)
            with patch.object(models, "prepare", side_effect=models.Unavailable("offline")):
                with self.assertRaises(models.Unavailable):
                    models.prepare_languages(mode, None, "helper")

    def test_english_lm_is_opt_in_and_keeps_the_base_model(self):
        for mode in ("en", "en-lm", "beta"):
            with patch.object(models, "prepare") as prepare, patch.object(models, "prepare_english_lm") as lm:
                languages = models.prepare_languages(mode, None, "helper")
                if mode == "en-lm":
                    self.assertEqual(languages, ["en"])
                    prepare.assert_called_once_with("en", None, "helper")
                    lm.assert_called_once_with()
                else:
                    lm.assert_not_called()

    def test_bad_checksum_always_stops_the_build(self):
        with self.download(b"unexpected bytes"):
            with self.assertRaisesRegex(ValueError, "SHA-256"):
                models.fetch("es.zip", "https://example.test", "abc")
        self.assertFalse((self.cache / "es.zip").exists())
        with patch.object(models, "prepare", side_effect=[None, ValueError("SHA-256")]):
            with self.assertRaises(ValueError):
                models.prepare_languages("beta", None, "helper")

    def test_local_downloads_must_also_match(self):
        file = self.cache / "es.zip"
        file.write_bytes(b"spanish")
        sha = hashlib.sha256(b"spanish").hexdigest()
        with patch.object(models.subprocess, "run") as request:
            self.assertEqual(models.fetch(file.name, "", sha), file)
            file.write_bytes(b"wrong file")
            with self.assertRaises(ValueError):
                models.fetch(file.name, "", sha)
            request.assert_not_called()

    def test_reuse_requires_the_correct_model_and_vocabulary(self):
        known = {"es.txt": b"vocabulary", "es.safetensors": b"model"}
        digests = {key: hashlib.sha256(data).hexdigest() for key, data in known.items()}
        for name, content in known.items():
            (self.root / name).write_bytes(content)
        with patch.object(models, "PACKED", {"es": digests}):
            models.prepare("es", self.root, "helper")
            for name, content in known.items():
                self.assertEqual((self.packed / name).read_bytes(), content)
            (self.packed / "es.txt").unlink()
            (self.root / "es.txt").write_bytes(b"changed")
            with patch.object(models, "extract_beta", side_effect=models.Unavailable("needs download")):
                with self.assertRaises(models.Unavailable):
                    models.prepare("es", self.root, "helper")
            self.assertFalse((self.packed / "es.txt").exists())
