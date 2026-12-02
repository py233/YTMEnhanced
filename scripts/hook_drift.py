#!/usr/bin/env python3
"""Which tweak hooks stop resolving when the base YouTube Music IPA changes.

Usage:
  scripts/hook_drift.py <old.ipa> <new.ipa> [Source]

Reads each IPA's main executable (decrypted, arm64) straight from the zip,
walks its Objective-C metadata (classes with their superclass chain,
categories, protocols) and checks every method inside a `%hook` block in
Source/**/*.x and *.xm against both apps. It reports:

  - hooks that resolved on the old app and no longer do on the new one, with
    the classes that implement that selector now (a class renamed to
    `…Impl` is the usual cause);
  - KVC keys passed to YTMUSafe*ValueForKey(…) whose getter or ivar is gone.

A method that a hooked class only inherits from UIKit is reported as lost,
because the superclass chain stops at classes outside the app binary;
Substrate still hooks those, so check them by hand.
"""
import collections
import plistlib
import re
import struct
import sys
import zipfile
from pathlib import Path

ARM64 = 0x0100000C


class ObjCImage:
    def __init__(self, data):
        if struct.unpack_from('>I', data, 0)[0] == 0xCAFEBABE:
            data = self._arm64_slice(data)
        if struct.unpack_from('<I', data, 0)[0] != 0xFEEDFACF:
            raise SystemExit('not a 64-bit Mach-O (is the IPA decrypted?)')
        self.data = data
        self.segs, self.sects = [], {}
        ncmds = struct.unpack_from('<I', data, 16)[0]
        off = 32
        for _ in range(ncmds):
            cmd, size = struct.unpack_from('<II', data, off)
            if cmd == 0x19:  # LC_SEGMENT_64
                vmaddr, vmsize, fileoff, filesize = struct.unpack_from('<QQQQ', data, off + 24)
                self.segs.append((vmaddr, fileoff, filesize))
                nsects = struct.unpack_from('<I', data, off + 64)[0]
                so = off + 72
                for _ in range(nsects):
                    name = data[so:so + 16].rstrip(b'\0').decode()
                    addr, sz = struct.unpack_from('<QQ', data, so + 32)
                    self.sects[name] = (addr, sz)
                    so += 80
            off += size
        self.methods = collections.defaultdict(set)   # class -> {"-sel", "+sel"}
        self.superclass = {}
        self.classes = set()
        self._walk()
        addr, size = self.sects.get('__objc_methname', (0, 0))
        start = self._fo(addr)
        self.names = set(self.data[start:start + size].decode('utf-8', 'replace').split('\0')) if start else set()

    @staticmethod
    def _arm64_slice(data):
        n = struct.unpack_from('>I', data, 4)[0]
        for i in range(n):
            cputype, _, offset, size, _ = struct.unpack_from('>iiIII', data, 8 + i * 20)
            if cputype == ARM64:
                return data[offset:offset + size]
        raise SystemExit('no arm64 slice')

    def _fo(self, va):
        for vmaddr, fileoff, filesize in self.segs:
            if vmaddr <= va < vmaddr + filesize:
                return fileoff + va - vmaddr
        return None

    def _ptr(self, va):
        o = self._fo(va)
        if o is None:
            return None
        raw = struct.unpack_from('<Q', self.data, o)[0]
        if raw >> 63:          # chained-fixup bind: a class outside this image
            return None
        target = raw & 0xFFFFFFFFF
        if target and target < 0x100000000:
            target += 0x100000000
        return target or None

    def _i32(self, va, signed=True):
        return struct.unpack_from('<i' if signed else '<I', self.data, self._fo(va))[0]

    def _str(self, va):
        o = self._fo(va) if va else None
        if o is None:
            return None
        return self.data[o:self.data.index(b'\0', o)].decode('utf-8', 'replace')

    def _method_names(self, ml):
        if not ml:
            return []
        flags, count = self._i32(ml, False), self._i32(ml + 4, False)
        relative, entsize = bool(flags & 0x80000000), flags & 0xFFFC
        names = []
        for i in range(count):
            e = ml + 8 + i * entsize
            names.append(self._str(self._ptr(e + self._i32(e))) if relative else self._str(self._ptr(e)))
        return [n for n in names if n]

    def _ro(self, cls):
        d = self._ptr(cls + 32)
        return d & ~7 if d else None

    def _class_name(self, cls):
        ro = self._ro(cls) if cls else None
        return self._str(self._ptr(ro + 24)) if ro else None

    def _section_ptrs(self, name):
        addr, size = self.sects.get(name, (0, 0))
        return [p for p in (self._ptr(addr + i * 8) for i in range(size // 8)) if p]

    def _walk(self):
        for cls in self._section_ptrs('__objc_classlist'):
            ro = self._ro(cls)
            if not ro:
                continue
            name = self._str(self._ptr(ro + 24))
            self.classes.add(name)
            self.methods[name].update('-' + m for m in self._method_names(self._ptr(ro + 32)))
            meta = self._ptr(cls)
            mro = self._ro(meta) if meta else None
            if mro:
                self.methods[name].update('+' + m for m in self._method_names(self._ptr(mro + 32)))
            sup = self._ptr(cls + 8)
            self.superclass[name] = self._class_name(sup) if sup else None
        for cat in self._section_ptrs('__objc_catlist'):
            target = self._class_name(self._ptr(cat + 8))
            if target:
                self.methods[target].update('-' + m for m in self._method_names(self._ptr(cat + 16)))
                self.methods[target].update('+' + m for m in self._method_names(self._ptr(cat + 24)))

    def resolves(self, cls, kind, sel):
        depth = 0
        while cls and depth < 40:
            if kind + sel in self.methods.get(cls, ()):
                return True
            cls, depth = self.superclass.get(cls), depth + 1
        return False

    def implementers(self, kind, sel):
        return sorted(c for c, ms in self.methods.items() if kind + sel in ms)


def load_ipa(path):
    with zipfile.ZipFile(path) as z:
        plist_name = next(n for n in z.namelist() if re.fullmatch(r'Payload/[^/]+\.app/Info\.plist', n))
        info = plistlib.loads(z.read(plist_name))
        app = plist_name.rsplit('/', 1)[0]
        image = ObjCImage(z.read(f"{app}/{info['CFBundleExecutable']}"))
    return image, info.get('CFBundleShortVersionString', '?')


METHOD = re.compile(r'^\s*([-+])\s*\([^)]*\)\s*(.*?)\s*\{?\s*$')


def selector(decl):
    decl = re.sub(r'\([^()]*(\([^()]*\)[^()]*)*\)', '', decl)
    parts = re.findall(r'(\w+)\s*:', decl)
    if parts:
        return ''.join(p + ':' for p in parts)
    m = re.match(r'\w+', decl)
    return m.group(0) if m else None


def strip_comments(text):
    text = re.sub(r'/\*.*?\*/', lambda m: '\n' * m.group(0).count('\n'), text, flags=re.S)
    return re.sub(r'//[^\n]*', '', text)


def hooks(source):
    for f in sorted(list(source.rglob('*.x')) + list(source.rglob('*.xm'))):
        cls = None
        for lineno, line in enumerate(strip_comments(f.read_text(errors='ignore')).split('\n'), 1):
            m = re.match(r'\s*%hook\s+(\w+)', line)
            if m:
                cls = m.group(1)
                continue
            if re.match(r'\s*%end\b', line):
                cls = None
                continue
            m = METHOD.match(line) if cls else None
            if m and not line.rstrip().endswith(';'):
                sel = selector(m.group(2))
                if sel:
                    yield f.relative_to(source.parent), lineno, cls, m.group(1), sel


def kvc_keys(source):
    keys = set()
    for f in list(source.rglob('*.x')) + list(source.rglob('*.xm')) + list(source.rglob('*.m')):
        for call in re.findall(r'YTMUSafe(?:ValueForKey|ValueForKeyPath|SetValueForKey)\(([^;]*)', f.read_text(errors='ignore')):
            for literal in re.findall(r'@"([A-Za-z_][\w.]*)"', call):
                keys.update(literal.split('.'))
    return keys


def main():
    if len(sys.argv) < 3:
        print(__doc__.strip())
        return 2
    source = Path(sys.argv[3] if len(sys.argv) > 3 else Path(__file__).resolve().parent.parent / 'Source')
    old, old_version = load_ipa(sys.argv[1])
    new, new_version = load_ipa(sys.argv[2])
    rows = list(hooks(source))
    hooked = {(cls, kind, sel) for _, _, cls, kind, sel in rows}
    lost = [r for r in rows if old.resolves(r[2], r[3], r[4]) and not new.resolves(r[2], r[3], r[4])]
    # A lost hook is covered when Source also hooks the same selector on a
    # class that implements it in the new app (the old one kept for older
    # app builds).
    covered = {}
    for _, _, cls, kind, sel in lost:
        others = [o for o in new.implementers(kind, sel) if (o, kind, sel) in hooked]
        if others:
            covered[(cls, kind, sel)] = ', '.join(others)
    open_ = [r for r in lost if (r[2], r[3], r[4]) not in covered]
    print(f'{len(rows)} hooked methods; {len(lost)} resolve on {old_version} but not on {new_version}, '
          f'{len(covered)} of them already hooked on the new class.')
    for path, lineno, cls, kind, sel in open_:
        note = ' [class gone]' if cls in old.classes and cls not in new.classes else ''
        moved = new.implementers(kind, sel)
        if moved:
            note += '  now on: ' + ', '.join(moved[:4]) + (' …' if len(moved) > 4 else '')
        print(f'  {path}:{lineno}  {kind}[{cls} {sel}]{note}')
    for path, lineno, cls, kind, sel in lost:
        if (cls, kind, sel) in covered:
            print(f'  covered  {path}:{lineno}  {kind}[{cls} {sel}] -> {covered[(cls, kind, sel)]}')
    has = lambda image, key: key in image.names or '_' + key in image.names
    gone = sorted(k for k in kvc_keys(source) if has(old, k) and not has(new, k))
    print(f'KVC keys gone on {new_version}: ' + (', '.join(gone) if gone else 'none'))
    return 0


if __name__ == '__main__':
    sys.exit(main())
