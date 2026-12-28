from pathlib import Path

from assets import CACHE, fetch_verified

BASE = CACHE / "stage2"
CORPUS = "ja_gsd-ud-train.conllu"
UD = "https://raw.githubusercontent.com/UniversalDependencies/UD_Japanese-GSD/0f221451aaee08fa03949888ab9d37d0c929299b"
TEACHER = "https://huggingface.co/xoughn/exner-lm-v1/resolve/b8be6de5eed1e0ecd29db8f4a4e260fbbc9f5b83"
STUDENT = "https://huggingface.co/Miwa-Keita/zenz-v3.5-xsmall/resolve/d67a9356f6c6fa87c3968598f361ef5b57c585a5"
SOURCES = {
    "corpus": (UD, {
        CORPUS: "ccc2ae8c190a33ca69dce2538c69eb28d9b8b4facb90d8b1e4aa6b077b9d1c23",
        "LICENSE.txt": "899b1804a12ebc090b96339614eede1b64b686721b650a71430b55b5235f7f79",
        "README.md": "5256741c40fb99fc673967bcbc35c28d09666fb8cee992ee7c20d553a1c0b380",
    }),
    "teacher": (TEACHER, {
        "LICENSE": "367b2f7aa2c34b30f955c0d98da520d5d1bbffab24677f8881f507164d49cd6b",
        "README.md": "bf73713fbfc95cbcd7f9b31979592f6c138575e158e7e48deaab7bad13e855cd",
        "exner-lm.json": "290e4f02ebc4a8add16820b444cc4c58d245dd399096881b30547b4871b43b90",
        "model.int8.onnx": "f8f6858bdb025a048cd0e6c45b9fb86b3cd4710c16c1071fb34840462c94ca5f",
        "tokenizer.json": "bb2979d0b047c1852b3eccf64a1c1fd18aa463e82fcd6b05aaf6f32de6ff4092",
    }),
    "student": (STUDENT, {
        "README.md": "c262b1b8f5bec85ef04628fc40e3de2d2e8f10c77ce6a60b310362bb66e114ba",
        "config.json": "af158f991f814b915562deb0d6a635a472f40943d7c59dda0def2793ee2d5e04",
        "generation_config.json": "82ba100d668d35ff9b3ce8f93b5e6c0a76922d649e579d69e93d01b42a8c8abe",
        "merges.txt": "dde8cf4cc72f4d6eb7461a1c7dde6847916f0ad405395238aaf67501e2803ca7",
        "model.safetensors": "63e6a354f3b51808221ab8165417f9d8800810c6c75c1cef922ba3aea80a43e9",
        "modeling_zenz_hc.py": "41d1f1a3db484e811c012bd593d853aa505b33ebc9ad37b9703a28fe9caa8ef3",
        "special_tokens_map.json": "8824f125aa522027bdd92cd6ca33f51f716e2eef3664689d4168b40f47d3560f",
        "tokenizer_config.json": "6991de1d31cfc9dc8b3c98012a6a5d672f5df8e04bbd4ffef26df6f979d80fce",
        "vocab.json": "67fd752abb091e649a9bb08bcb2b52b27cd6e3893ff5ee6e391e5555c0a90e0f",
    }),
}


def inputs(name: str) -> Path:
    directory = BASE / name
    url, files = SOURCES[name]
    for filename, sha in files.items():
        fetch_verified(directory / filename, f"{url}/{filename}", sha)
    return directory
