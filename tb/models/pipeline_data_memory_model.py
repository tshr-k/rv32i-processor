from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

from tb.bits_32 import Bits32


@dataclass(frozen=True)
class PipelineDataMemoryInputs:
    read_word_addr: int = 0
    write_word_addr: int = 0
    write_en: bool = False
    write_data: int = 0
    write_strobe: int = 0


@dataclass(frozen=True)
class PipelineDataMemoryOutputs:
    read_data: int | None  # None before the first clock edge, or if any byte was never written


class PipelineDataMemoryModel:
    def __init__(self, depth: int = 256, image_path: str | Path | None = None):
        self.memory: list[list[int | None]] = [[None] * 4 for _ in range(depth)]
        self.read_word: list[int | None] = [None] * 4  # Word read at the last clock edge
        if image_path is not None:
            self._load_image(image_path)

    def _wrap_address(self, word_addr: int) -> int:
        if not 0 <= word_addr < (1 << 30):
            raise ValueError("Word address must be a 30-bit value.")
        # Upper address bits are ignored, so out-of-range addresses wrap around
        return word_addr % len(self.memory)

    def _load_image(self, image_path: str | Path) -> None:
        word_addr = 0
        for line in Path(image_path).read_text().splitlines():
            contents = line.split("//", 1)[0].strip()
            if not contents:
                continue
            if word_addr >= len(self.memory):
                break
            value = Bits32(int(contents, 16)).u
            self.memory[word_addr] = [(value >> (8 * byte_index)) & 0xFF for byte_index in range(4)]
            word_addr += 1

    def evaluate(self) -> PipelineDataMemoryOutputs:
        """The outputs depend only on the state, not on the current inputs."""
        if any(byte is None for byte in self.read_word):
            return PipelineDataMemoryOutputs(read_data=None)
        return PipelineDataMemoryOutputs(
            read_data=sum(
                byte << (8 * byte_index)
                for byte_index, byte in enumerate(self.read_word)
                if byte is not None
            )
        )

    def clock(self, inputs: PipelineDataMemoryInputs) -> None:
        """Advances the state by one clock edge."""
        read_word_addr = self._wrap_address(inputs.read_word_addr)
        write_word_addr = self._wrap_address(inputs.write_word_addr)
        if not 0 <= inputs.write_strobe <= 0xF:
            raise ValueError("Write strobe must be a 4-bit value.")

        if inputs.write_en:
            write_data = Bits32.truncate(inputs.write_data).u
            write_word = self.memory[write_word_addr]
            for byte_index in range(4):
                if inputs.write_strobe & (1 << byte_index):
                    write_word[byte_index] = (write_data >> (8 * byte_index)) & 0xFF

        # Write first, so reading the word being written returns the new data
        self.read_word = list(self.memory[read_word_addr])
