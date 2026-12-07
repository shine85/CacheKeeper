"""Bounded dyld PTR_64/PTR_64_OFFSET metadata; no IO or runtime binding.

New file, no previous version. Format source (Apple dyld):
https://github.com/apple-oss-distributions/dyld/blob/fd8d0c4d52320ebf64db34f3cb280310d905c5ae/include/mach-o/fixup-chains.h
"""
import struct

LIMIT = 8 * 1024 * 1024


def require(value, reason):
    if not value:
        raise ValueError(reason)


def parse_starts(data, layout):
    require(type(data) is bytes and 28 <= len(data) <= LIMIT, 'chainedHeaderBounds')
    version, starts, imports, symbols, count, fmt, compression = struct.unpack_from('<7I', data)
    require(version == 0 and compression == 0, 'chainedVersionUnsupported')
    require(fmt in (1, 2, 3), 'chainedImportFormatUnsupported')
    width = {1: 4, 2: 8, 3: 16}[fmt]
    require(28 <= starts <= len(data)-4 and starts % 4 == 0 and
            28 <= imports <= len(data) and count*width <= len(data)-imports and
            28 <= symbols <= len(data), 'chainedHeaderOffsets')
    segments = layout['segments']
    total = struct.unpack_from('<I', data, starts)[0]
    require(total == len(segments) and total <= 2048 and total*4 <= len(data)-starts-4,
            'chainedSegmentCount')
    texts = [s for s in segments if s['name'] == '__TEXT' and s['file_offset'] == 0]
    require(len(texts) == 1, 'chainedImageBase')
    base = texts[0]['vm_address']; pages = {}; used = []
    floor = starts + 4 + total*4
    for index, segment in enumerate(segments):
        rel = struct.unpack_from('<I', data, starts+4+index*4)[0]
        if not rel:
            continue
        at = starts+rel
        require(at >= floor and at <= len(data)-22, 'chainedSegmentBounds')
        size, page_size, pointer_format, offset, maximum, page_count = struct.unpack_from('<IHHQIH', data, at)
        require(size >= 22+page_count*2 and size % 2 == 0 and size <= len(data)-at and
                at+size <= min(imports, symbols),
                'chainedSegmentBounds')
        require(not any(at < end and begin < at+size for begin, end in used), 'chainedSegmentOverlap')
        used.append((at, at+size))
        require(pointer_format in (2, 6), 'chainedPointerFormatUnsupported')
        require(page_size in (4096, 16384) and maximum == 0 and
                offset == segment['vm_address']-base and offset % page_size == 0 and
                page_count <= (segment['vm_size']+page_size-1)//page_size, 'chainedSegmentMapping')
        for page in range(page_count):
            start = struct.unpack_from('<H', data, at+22+page*2)[0]
            if start == 65535:
                continue
            # MULTI is not emitted for the supported 64-bit userland formats.
            require(start < 32768, 'chainedMultiStartUnsupported')
            extent = min(page_size, segment['file_size']-page*page_size)
            require(start % 4 == 0 and 0 <= start <= extent-8, 'chainedPageBounds')
            file_offset = segment['file_offset']+page*page_size
            require(file_offset not in pages, 'chainedPageOverlap')
            pages[file_offset] = dict(size=extent, page_size=page_size, starts=[start],
                                      format=pointer_format, segment=index)
    return dict(base=base, pages=pages)


def decode_pointer(raw, pointer_format, base):
    require(pointer_format in (2, 6), 'chainedPointerFormatUnsupported')
    nxt = ((raw >> 51) & 4095)*4
    if raw >> 63:
        require(((raw >> 32) & 0x7ffff) == 0, 'chainedBindReserved')
        return dict(value=None, next=nxt, bind=True)
    require(((raw >> 44) & 127) == 0, 'chainedRebaseReserved')
    require(((raw >> 36) & 255) == 0, 'chainedTaggedPointerUnsupported')
    target = raw & ((1 << 36)-1)
    return dict(value=target+(base if pointer_format == 6 else 0), next=nxt, bind=False)
