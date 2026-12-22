"""Local GigaAM v4 worker. One process per audio track or final ASR attempt.

stdin: opcode and uint32 little-endian byte count, then 16 kHz mono Float32.
stdout: uint32 little-endian byte count and UTF-8 JSON. Never log meeting data.
"""
import json
import struct
import sys
from pathlib import Path

import gigaam
import torch

RATE = 16000
MODEL = "v4_rnnt"
CACHE = Path.home() / ".cache" / "gigaam"


def reply(**payload):
    data = json.dumps(payload, ensure_ascii=False, allow_nan=False).encode()
    sys.stdout.buffer.write(struct.pack("<I", len(data)) + data)
    sys.stdout.buffer.flush()


class Live:
    def __init__(self):
        self.model = gigaam.load_model(MODEL, device="cpu", streaming=True,
                                       future_context_ms=320)
        self.reset()

    def reset(self):
        self.model.reset_state()
        self.text = ""
        self.quiet = self.frames = 0

    def handle(self, op, samples):
        if op == b"R":
            self.reset()
            return {}
        if op == b"P":
            self.frames += len(samples)
            rms = samples.square().mean().sqrt().item()
            self.quiet = self.quiet + len(samples) if rms < 0.004 else 0
            # Streaming returns only new characters, including leading spaces.
            self.text += self.model.transcribe_partial(samples)["e2e"].text
            if self.frames < 24 * RATE and not (self.text.strip() and self.quiet >= RATE * 0.8):
                return dict(text=self.text.strip())
        elif op != b"F":
            raise ValueError("unexpected live opcode")
        self.text += self.model.flush()["e2e"].text
        result = dict(text=self.text.strip(), end=True)
        self.reset()
        return result


class Final:
    def __init__(self):
        self.model = gigaam.load_model(MODEL, device="cpu")

    def handle(self, op, samples):
        if op != b"T":
            raise ValueError("unexpected final opcode")
        # The pinned public transcribe() requires a filename. Use its tensor
        # path so no meeting audio needs to be written to a temporary file.
        lengths = torch.tensor([len(samples)])
        encoded, sizes = self.model.forward(samples.unsqueeze(0), lengths, None)
        text, words = self.model._decode(encoded, sizes, lengths, True)["e2e"][0]
        return dict(text=text, words=[vars_for_word(w) for w in words or ()])


def vars_for_word(word):
    return dict(text=word.text, start=float(word.start), end=float(word.end))


def main(mode):
    # Small live packets run faster without an intra-op thread pool on Apple Silicon.
    torch.set_num_threads(1 if mode == "live" else 4)
    if mode == "setup":
        Live()
        Final()
        print("GigaAM v4 ready")
        return
    # Do not let the upstream loader fetch a missing model during a call.
    for suffix in (".ckpt", "_raw_tokenizer.model", "_e2e_tokenizer.model"):
        if not (CACHE / (MODEL + suffix)).is_file():
            raise FileNotFoundError("run tools/gigaam/setup.sh")
    worker = {"live": Live, "final": Final}[mode]()
    reply(ready=True)
    source = sys.stdin.buffer
    with torch.inference_mode():
        while header := source.read(5):
            op, size = struct.unpack("<cI", header)
            if size % 4 or size > 30 * RATE * 4:
                raise ValueError("bad packet size")
            data = source.read(size)
            if len(data) != size:
                return
            samples = torch.frombuffer(bytearray(data), dtype=torch.float32) if size else None
            reply(**worker.handle(op, samples))


if __name__ == "__main__":
    main(sys.argv[1])
