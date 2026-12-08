import argparse
from pathlib import Path
from struct import Struct, unpack_from


MACH_HEADER = Struct("<8I")
MH_MAGIC_64 = 0xFEEDFACF
CPU_TYPE_ARM64 = 0x0100000C
LC_SYMTAB = 0x02
LC_SEGMENT_64 = 0x19


def verify_binary(path):
    with path.open("rb") as binary:
        header = binary.read(MACH_HEADER.size)
        if len(header) != MACH_HEADER.size:
            raise ValueError("truncated Mach-O header")
        magic, cpu, _, _, command_count, command_size, _, _ = MACH_HEADER.unpack(header)
        if (magic, cpu) != (MH_MAGIC_64, CPU_TYPE_ARM64):
            raise ValueError("expected an arm64 Mach-O")
        file_size = path.stat().st_size
        if command_size > file_size - MACH_HEADER.size:
            raise ValueError("truncated load commands")
        commands = binary.read(command_size)

    linkedit = None
    symtab = None
    offset = 0
    for _ in range(command_count):
        if offset + 8 > len(commands):
            raise ValueError("truncated load command")
        command, size = unpack_from("<II", commands, offset)
        if size < 8 or offset + size > len(commands):
            raise ValueError("invalid load command size")
        if command == LC_SEGMENT_64 and size >= 72:
            if commands[offset + 8:offset + 24].rstrip(b"\0") == b"__LINKEDIT":
                linkedit = unpack_from("<QQ", commands, offset + 40)
        if command == LC_SYMTAB and size == 24:
            symtab = unpack_from("<IIII", commands, offset + 8)
        offset += size

    if linkedit is None or symtab is None:
        raise ValueError("missing __LINKEDIT or LC_SYMTAB")
    start, length = linkedit
    end = start + length
    if end > file_size:
        raise ValueError("__LINKEDIT extends beyond the file")
    symoff, symbol_count, stroff, string_size = symtab
    for name, table_offset, table_size in (
        ("symbol table", symoff, symbol_count * 16),
        ("string pool", stroff, string_size),
    ):
        if table_size == 0:
            continue
        if table_offset % 8:
            raise ValueError(f"misaligned __LINKEDIT {name} at {table_offset:#x}")
        if table_offset < start or table_offset + table_size > end:
            raise ValueError(f"{name} extends outside __LINKEDIT")
    return stroff


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Check the iPhone app and embedded runtime link-edit tables.")
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    for relative in ("Entrance", "Frameworks/NodeMobile.framework/NodeMobile"):
        try:
            offset = verify_binary(args.app / relative)
        except (OSError, ValueError) as error:
            parser.exit(1, f"{relative}: {error}\n")
        print(f"{relative}: __LINKEDIT string pool aligned at {offset:#x}")
