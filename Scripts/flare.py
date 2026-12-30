"""Write a trained FLARE lip reader as one file for Settings > Advanced > Choose custom model.

The checkpoint needs a CTC output layer named "ctc". The public FLARE files do not have one.
The token list is the dictionary that comes with FLARE: one token on each line.
"""
import argparse
from pathlib import Path
import re

import mlx.core as mx

# Comilla names. The decoder names are the same as in Auto-AVSR, so both use the same engine code.
NAMES = [
    (r"^encoder\.w2v_model\.encoder\.layers\.", "encoder.layers."),
    (r"^encoder\.w2v_model\.feature_extractor_video_lip\.proj\.", "encoder.proj."),
    (r"^encoder\.w2v_model\.feature_extractor_video_lip\.resnet\.frontend3D\.", "encoder.stem."),
    (r"^encoder\.w2v_model\.feature_extractor_video_lip\.resnet\.trunk\.", "encoder."),
    (r"^encoder\.w2v_model\.layer_norm\.", "encoder.input_norm."),
    (r"^encoder\.w2v_model\.post_extract_proj\.", "encoder.embed."),
    (r"^encoder\.downsample_layers\.", "encoder.downsample."),
    (r"^encoder\.norm\.", "encoder.trunk_norm."),
    (r"\.input_layernorm(\d)\.", r".norm\1."),
    (r"\.post_layernorm\.", ".norm4."),
    (r"\.conv\.net\.0\.", ".conv.norm1."),
    (r"\.conv\.net\.1\.", ".conv.pointwise1."),
    (r"\.conv\.net\.4\.conv\.", ".conv.depthwise."),
    (r"\.conv\.net\.6\.", ".conv.norm2."),
    (r"\.conv\.net\.8\.", ".conv.pointwise2."),
    (r"^decoder\.embed_tokens\.", "decoder.embed.0."),
    (r"^decoder\.layer_norm\.", "decoder.after_norm."),
    (r"^decoder\.layers\.", "decoder.decoders."),
    (r"^(decoder\..*)_attn\.([kvq])_proj\.", r"\1_attn.linear_\2."),
    (r"^(decoder\..*)_attn\.out_proj\.", r"\1_attn.linear_out."),
    (r"\.encoder_attn\.", ".src_attn."),
    (r"\.self_attn_layer_norm\.", ".norm1."),
    (r"\.encoder_attn_layer_norm\.", ".norm2."),
    (r"\.final_layer_norm\.", ".norm3."),
    (r"\.fc(\d)\.", r".feed_forward.w_\1."),
    (r"^ctc\.", "ctc.ctc_lo."),
]


def rename(key):
    for pattern, new in NAMES:
        key = re.sub(pattern, new, key)
    return key


def convert(weights, pieces):
    """FLARE starts with <s>, padding, end and unknown. The engine wants blank, unknown, words, end."""
    order = mx.array([0, 3, *range(4, 4 + len(pieces)), 2])
    packed = {}
    for key, value in weights.items():
        name = rename(key)
        if name.startswith(("decoder.embed.", "ctc.")):
            value = value[order]
        if value.ndim >= 3:
            value = mx.contiguous(mx.moveaxis(value, 1, -1))
        packed[name] = value.astype(mx.float16)
    if len(packed) != len(weights):
        raise ValueError("Two tensors have the same name")
    return packed, ["<blank>", "<unk>", *(piece.upper() for piece in pieces), "<eos>"]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("dictionary", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    mx.set_default_device(mx.cpu)
    pieces = [line.split()[0] for line in args.dictionary.read_text(encoding="utf-8").splitlines() if line.strip()]
    weights, tokens = convert(mx.load(str(args.checkpoint)), pieces)
    mx.save_safetensors(str(args.output), weights, metadata={"tokens": "\n".join(tokens)})
