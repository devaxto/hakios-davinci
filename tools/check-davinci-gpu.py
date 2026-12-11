#!/usr/bin/env python3
"""Exercise the davinci GPU virtual address allocator on the host."""
import os
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
src = (root / "xnu/files/bsd/dev/hakios.adreno_a618.c").read_text()
defines = re.findall(r"^#define GPU_ADDRESS(?:ES)?_\w+\s+[^\n]+", src, re.M)
allocator = src[src.index("uint64_t\ndavinci_gpu_address("):
                src.index("/* One 4K page of ours")]
code = r"""
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static unsigned gpu_free_count;
static struct { uint64_t start, size; } gpu_free[1024];
""" + "\n".join(defines) + "\n" + allocator + r"""
int main(void)
{
    const uint64_t base = GPU_ADDRESSES_START;
    const uint64_t span = GPU_ADDRESSES_SIZE;
    const uint64_t page = GPU_ADDRESS_GRANULE;
    gpu_free_count = 1;
    gpu_free[0].start = base;
    gpu_free[0].size = span;

    assert(davinci_gpu_address(0) == 0);
    assert(davinci_gpu_address(UINT64_MAX) == 0);
    assert(davinci_gpu_address(span + 1) == 0);
    assert(davinci_gpu_address(1) == base);
    assert(davinci_gpu_address(page) == base + page);
    assert(davinci_gpu_address(page + 1) == base + 2 * page);
    assert(gpu_free[0].start == base + 4 * page);

    davinci_gpu_address_free(base - page, page);
    davinci_gpu_address_free(base + 1, page);
    davinci_gpu_address_free(base, 0);
    davinci_gpu_address_free(base, UINT64_MAX);
    davinci_gpu_address_free(base + span - page, 2 * page);
    assert(gpu_free_count == 1 && gpu_free[0].start == base + 4 * page);

    davinci_gpu_address_free(base, 1);
    davinci_gpu_address_free(base, page);
    davinci_gpu_address_free(base, 2 * page);
    assert(gpu_free_count == 2 && gpu_free[0].size == page);
    davinci_gpu_address_free(base + 2 * page, page + 1);
    assert(gpu_free_count == 2 && gpu_free[1].start == base + 2 * page);
    davinci_gpu_address_free(base + page, page);
    assert(gpu_free_count == 1 && gpu_free[0].start == base && gpu_free[0].size == span);

    assert(davinci_gpu_address(span) == base);
    assert(gpu_free_count == 0 && davinci_gpu_address(1) == 0);
    davinci_gpu_address_free(base, span);
    assert(davinci_gpu_address(span) == base);
    puts("PASS: Adreno 618 VA alignment, exhaustion, bounds, duplicate free and coalescing");
}
"""
with tempfile.TemporaryDirectory(prefix="davinci-gpu-") as directory:
    source = Path(directory) / "check.c"
    binary = source.with_suffix("")
    source.write_text(code)
    subprocess.run([os.environ.get("CC", "cc"), "-std=c11", "-Wall", "-Wextra",
                    "-Werror", "-fsanitize=undefined", str(source), "-o", str(binary)],
                   check=True)
    subprocess.run([str(binary)], check=True)
