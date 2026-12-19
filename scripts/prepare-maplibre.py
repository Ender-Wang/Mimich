"""Remove unused Homebrew dependencies accidentally linked into MapLibre macos-v7.0.0 for arm64."""
import hashlib
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

# This layout has only LC_LOAD_DYLIB dependencies, chained imports and no re-exports.
# Review any replacement upstream build before applying this version-specific fix.
ARM64_SHA256 = '0e6f0b32e1fac51ac6da13f80573f8985c7626c5ee16f3c36c068030570b6985'
UNUSED = {
    b'/opt/homebrew/opt/libpng/lib/libpng16.16.dylib',
    b'/opt/homebrew/opt/jpeg-turbo/lib/libjpeg.8.dylib',
    b'/opt/homebrew/opt/webp/lib/libwebp.7.dylib',
}


def remove_unused_links(path):
    data = bytearray(path.read_bytes())
    if hashlib.sha256(data).hexdigest() != ARM64_SHA256:
        raise ValueError('Unexpected MapLibre arm64 binary. Recheck its dependencies before repacking.')

    count, size = struct.unpack_from('<II', data, 16)  # mach_header_64
    offset = 32
    commands = bytearray()
    ordinals = {}
    kept = 0
    removed = set()
    for _ in range(count):
        kind, length = struct.unpack_from('<II', data, offset)
        command = data[offset:offset + length]
        offset += length
        if kind == 0xC:  # LC_LOAD_DYLIB
            name_offset, = struct.unpack_from('<I', command, 8)
            name = bytes(command[name_offset:]).split(b'\0', 1)[0]
            if name in UNUSED:
                removed.add(name)
                ordinals[len(ordinals) + 1] = None
                continue
            kept += 1
            ordinals[len(ordinals) + 1] = kept
        elif kind == 0x80000034:  # LC_DYLD_CHAINED_FIXUPS
            fixups, = struct.unpack_from('<I', command, 8)
        elif kind == 0x2:  # LC_SYMTAB
            symbols, = struct.unpack_from('<I', command, 8)
        elif kind == 0xB:  # LC_DYSYMTAB
            first_undefined, undefined_count = struct.unpack_from('<II', command, 24)
        commands.extend(command)
    if removed != UNUSED or offset != 32 + size:
        raise ValueError('Unexpected MapLibre load commands')

    # Library indices are one-based. Preserve special values such as weak lookup.
    def reindex(index):
        old = data[index]
        new = ordinals.get(old, old)
        if new is None:
            raise ValueError('MapLibre imports a symbol from a library marked unused')
        data[index] = new

    imports, _, import_count, format_id = struct.unpack_from('<IIII', data, fixups + 8)
    if format_id != 1:  # DYLD_CHAINED_IMPORT
        raise ValueError('Unexpected chained import format')
    for i in range(import_count):
        reindex(fixups + imports + 4 * i)
    for i in range(first_undefined, first_undefined + undefined_count):
        reindex(symbols + 16 * i + 7)  # high byte of nlist_64.n_desc

    # Compact the load commands without moving any segment or changing code offsets.
    struct.pack_into('<II', data, 16, count - len(removed), len(commands))
    data[32:offset] = commands.ljust(size, b'\0')
    path.write_bytes(data)


def bindings(path):
    # The first line contains the input filename.
    return subprocess.check_output(['xcrun', 'dyld_info', '-arch', 'arm64', '-imports',
                                    '-exports', '-fixups', path]).split(b'\n', 1)[1]


def prepare(source, destination):
    with tempfile.TemporaryDirectory() as work:
        arm = Path(work) / 'MapLibre'
        output = Path(work) / 'universal'
        subprocess.run(['lipo', source, '-thin', 'arm64', '-output', arm], check=True)
        remove_unused_links(arm)
        # Restore the local signature for the modified slice. Xcode signs the framework on embed.
        subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none', arm], check=True)
        subprocess.run(['lipo', source, '-replace', 'arm64', arm, '-output', output], check=True)
        if bindings(source) != bindings(output):
            raise ValueError('Repacking changed MapLibre symbol bindings')
        destination.write_bytes(output.read_bytes())
        destination.chmod(0o755)


if __name__ == '__main__':
    prepare(Path(sys.argv[1]), Path(sys.argv[2]))
