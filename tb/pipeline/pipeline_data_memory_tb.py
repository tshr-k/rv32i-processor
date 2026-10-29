import random
from pathlib import Path

import cocotb
from bits_32 import Bits32
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, Timer
from models.pipeline_data_memory_model import (
    PipelineDataMemoryInputs,
    PipelineDataMemoryModel,
    PipelineDataMemoryOutputs,
)

IMAGE_PATH = Path("hex/data/default.hex")
WORD_ADDR_LIMIT = 1 << 30


def drive_inputs(dut, inputs: PipelineDataMemoryInputs) -> None:
    dut.read_word_addr.value = inputs.read_word_addr
    dut.write_word_addr.value = inputs.write_word_addr
    dut.write_en.value = inputs.write_en
    dut.write_data.value = inputs.write_data
    dut.write_strobe.value = inputs.write_strobe


async def step(
    dut, model: PipelineDataMemoryModel, inputs: PipelineDataMemoryInputs
) -> PipelineDataMemoryOutputs:
    """Drives the inputs for one cycle, checks the outputs against the model, then clocks both."""
    drive_inputs(dut, inputs)
    await Timer(1, unit="ns")

    expected = model.evaluate()
    if expected.read_data is None:
        # assert not dut.read_data.value.is_resolvable
        assert dut.read_data.value == 0  # Verilator is a two-state simulator
    else:
        assert dut.read_data.value == expected.read_data

    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    model.clock(inputs)
    return expected


async def start(dut) -> PipelineDataMemoryModel:
    """Start the clock and undo any stores from an earlier test in the same simulation."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start(start_high=False))

    model = PipelineDataMemoryModel(depth=len(dut.data), image_path=IMAGE_PATH)
    for i, word in enumerate(model.memory):
        # Verilator is a two-state simulator, so unwritten bytes read as zero
        dut.data[i].value = sum(
            (byte or 0) << (8 * byte_index) for byte_index, byte in enumerate(word)
        )

    # The read data is left over from an earlier test, so isn't checked
    drive_inputs(dut, PipelineDataMemoryInputs())
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    model.clock(PipelineDataMemoryInputs())
    return model


def write(word_addr: int, write_data: int, write_strobe: int = 0xF, write_en: bool = True) -> dict:
    """Write port inputs, to combine with a read address."""
    return dict(
        write_word_addr=word_addr,
        write_en=write_en,
        write_data=write_data,
        write_strobe=write_strobe,
    )


@cocotb.test
async def test_pipeline_data_memory_read_latency(dut):
    model = await start(dut)
    depth = len(model.memory)

    # Each word is read back the cycle after its address
    for word_addr in range(depth):
        await step(dut, model, PipelineDataMemoryInputs(**write(word_addr, Bits32.random().u)))
    for word_addr in [*range(depth), depth, 2 * depth - 1, WORD_ADDR_LIMIT - 1]:
        await step(dut, model, PipelineDataMemoryInputs(read_word_addr=word_addr))
    await step(dut, model, PipelineDataMemoryInputs())


@cocotb.test
async def test_pipeline_data_memory_write_enable(dut):
    model = await start(dut)

    await step(dut, model, PipelineDataMemoryInputs(**write(0, 0x12345678)))
    await step(dut, model, PipelineDataMemoryInputs(**write(0, 0xDEADBEEF, write_en=False)))
    await step(dut, model, PipelineDataMemoryInputs())
    outputs = await step(dut, model, PipelineDataMemoryInputs())
    assert outputs.read_data == 0x12345678


@cocotb.test
async def test_pipeline_data_memory_read_during_write(dut):
    """A read of the word being written must see the new bytes, merged with the old ones."""
    model = await start(dut)
    depth = len(model.memory)

    await step(dut, model, PipelineDataMemoryInputs(**write(1, 0x11223344)))
    for write_strobe in [0xF, 0x1, 0x2, 0x4, 0x8, 0x3, 0xC, 0x0]:
        await step(
            dut,
            model,
            PipelineDataMemoryInputs(read_word_addr=1, **write(1, Bits32.random().u, write_strobe)),
        )

    # Through an aliased address, and with the write disabled
    await step(
        dut, model, PipelineDataMemoryInputs(read_word_addr=1, **write(1 + depth, 0xCAFEF00D))
    )
    await step(
        dut,
        model,
        PipelineDataMemoryInputs(read_word_addr=1, **write(1, 0xDEADBEEF, write_en=False)),
    )

    # A write to a different word mustn't be bypassed
    await step(dut, model, PipelineDataMemoryInputs(read_word_addr=1, **write(2, 0xDEADBEEF)))
    outputs = await step(dut, model, PipelineDataMemoryInputs())
    assert outputs.read_data == 0xCAFEF00D


@cocotb.test
async def test_pipeline_data_memory_random(dut):
    model = await start(dut)
    depth = len(model.memory)

    # A small set of words, so that reads often hit the word being written
    word_addrs = [0, 1, 2, depth - 1, depth, depth + 1, WORD_ADDR_LIMIT - 1]
    for word_addr in range(depth):
        await step(dut, model, PipelineDataMemoryInputs(**write(word_addr, Bits32.random().u)))

    for _ in range(2000):
        await step(
            dut,
            model,
            PipelineDataMemoryInputs(
                read_word_addr=random.choice(word_addrs),
                write_word_addr=random.choice(word_addrs),
                write_en=random.random() < 0.5,
                write_data=Bits32.random().u,
                write_strobe=random.randrange(16),
            ),
        )
