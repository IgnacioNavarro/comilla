"""Fetch pinned checkpoints and pack them for the Mac GPU. Only used at build time."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from zipfile import ZipFile

CACHE = Path(".build/downloads")
MODELS = Path(".build/models")
ENGLISH = json.loads((Path(__file__).resolve().parents[1] / "Resources/English.json").read_text())
DRIVE = "https://drive.usercontent.google.com/download?export=download&confirm=t&id="


# Both the original Python converter and the native helper produce the same tensor values.
PACKED = {
    "en": {
        "en.safetensors": (
            "06598a3b9f65a5e3f22443bf3d680f787218669eec36c1a456571d3760bbe374",
            "1ca5a8e0c3f604759ef6019d59497b88f8ac304a4ab90561d2e23a470d849d3d",
        ),
        "en.txt": "314d0bb749e93a74262616e2f11b145b82c5f6b18e978c4e9c438fcedaa501fd",
    },
    "es": {
        "es.safetensors": (
            "6e06f70a2f00023d640396e71f9f8fe0a2343236bf001ab33020957ce00c2241",
            "df49695114e87e80e4871333be8c79ad20f60618d85db5e2f6f7e4191bec966d",
        ),
        "es.txt": "0f35d7882ddb1d6fc337982bdb7b34bf57669b0a4da1a9fd1d4601b13a267a8f",
    },
}


class Unavailable(Exception):
    """The host cannot serve the file."""


def matches(path, sha):
    if not path.is_file():
        return False
    with path.open("rb") as file:
        actual = hashlib.file_digest(file, "sha256").hexdigest()
    return actual in sha if isinstance(sha, tuple) else actual == sha


def fetch(name, url, sha):
    path = CACHE / name
    if path.exists():
        if not matches(path, sha):
            raise ValueError(f"Wrong SHA-256 for {path}. Remove or replace this file before retrying.")
        return path

    print(f"Downloading {name}…", file=sys.stderr)
    with tempfile.TemporaryDirectory(dir=CACHE) as scratch:
        part = Path(scratch) / name
        try:
            subprocess.run(["curl", "-fLSs", "--retry", "3", "--connect-timeout", "15",
                            "--proto", "=https", "-o", part, url], check=True)
        except subprocess.CalledProcessError as error:
            raise Unavailable(f"Could not download {name} from the model host.") from error
        if not matches(part, sha):
            with part.open("rb") as file:
                header = file.read(4096).lower()
            if b"quota exceeded" in header and b"google drive" in header:
                raise Unavailable(f"Google Drive reached its download limit for {name}. Try again later.")
            raise ValueError(f"Wrong SHA-256 for {name}. The download was discarded.")
        part.replace(path)
    return path


def spanish(name, identifier, sha, folder):
    import torch

    with ZipFile(fetch(name, DRIVE + identifier, sha)) as archive:
        config = json.loads(archive.read(folder + "/model.json"))
        weights = io.BytesIO(archive.read(folder + "/model.pth"))
        return torch.load(weights, map_location="cpu", weights_only=True), config


def extract_beta(folder):
    from safetensors.torch import save_file

    es, config = spanish("es.zip", "17VZMnMcsR4rqhQkqxEQNFCOh7Y8NAzFJ",
                         "b4cb6c8870234ec0c0fd916d0b1621f0a3d00f689041c9a86c8102945661de7a",
                         "CMUMOSEAS_V_ES_WER44.5")
    lm, _ = spanish("es-lm.zip", "1TNweJfgMEIrXJhzY02IxhWuu-2QWc1eU",
                    "abb45d86a2f6307a68ebd7d408a3f30b9756215c4687c86f7082fa6fee9fab97", "lm_es")
    es.update({"lm." + k: v for k, v in lm.items()})
    save_file({key: value.contiguous() for key, value in es.items()}, folder / "es.safetensors")
    (folder / "es.txt").write_text("\n".join(config[2]["char_list"]) + "\n")


def prepare(language, previous, helper):
    expected = PACKED[language]
    for folder in (MODELS, previous):
        if folder and all(matches(folder / name, sha) for name, sha in expected.items()):
            if folder != MODELS:
                for name in expected:
                    shutil.copyfile(folder / name, MODELS / name)
            return
    if language == "en":
        fetch("en.txt", **ENGLISH["tokens"])
        fetch("en.safetensors", **ENGLISH["weights"])
    with tempfile.TemporaryDirectory(dir=MODELS) as scratch:
        stage = Path(scratch)
        if language == "es":
            extract_beta(stage)
        source = CACHE / "en" if language == "en" else stage / "es"
        subprocess.run([helper, "--pack", source, stage / "packed"], check=True)
        for ext in ("txt", "safetensors"):
            (stage / f"packed.{ext}").replace(MODELS / f"{language}.{ext}")


def prepare_english_lm():
    from safetensors.torch import save_file
    import torch

    checkpoint = fetch("en-lm.pth",
                       "https://huggingface.co/Amanvir/lm_en_subword/resolve/"
                       "f4e39b6d0904b2a900c53a2fff0377796c797bdc/model.pth",
                       "c75aa39020dec98f432c8689b145d3f4cc407d4daa90a0c64202386c34f83c18")
    weights = torch.load(checkpoint, map_location="cpu", weights_only=True)
    with tempfile.TemporaryDirectory(dir=MODELS) as scratch:
        output = Path(scratch) / "en.lm.safetensors"
        save_file({key: value.half().contiguous() for key, value in weights.items()}, output)
        output.replace(MODELS / output.name)


def prepare_languages(mode, previous, helper):
    languages = ["en", "es"] if mode == "beta" else ["en"]
    for language in languages:
        prepare(language, previous, helper)
    if mode == "en-lm":
        prepare_english_lm()
    return languages


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["en", "en-lm", "beta"], nargs="?", default="en")
    parser.add_argument("--helper", type=Path, required=True)
    parser.add_argument("--reuse-from", type=Path)
    args = parser.parse_args()
    CACHE.mkdir(parents=True, exist_ok=True)
    MODELS.mkdir(parents=True, exist_ok=True)
    try:
        print(" ".join(prepare_languages(args.mode, args.reuse_from, args.helper)))
    except (Unavailable, ValueError) as error:
        sys.exit(str(error))
