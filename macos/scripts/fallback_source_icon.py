"""Generate the original cobalt scanner fallback using Python's standard library only."""
import binascii, hashlib, json, math, struct, zlib
from functools import lru_cache

@lru_cache(maxsize=9)
def glyph(n):
    rows = [bytearray(4*n) for y in range(n)]
    def draw(box, radius, color):
        x0,y0,x1,y1 = [n*(.07+.86*v) for v in box]
        r = min(n*.86*radius, (x1-x0)/2, (y1-y0)/2)
        rgba = bytes(color)
        for y in range(max(0,math.ceil(y0-.5)),min(n,math.ceil(y1-.5))):
            p = y+.5
            dy = max(y0+r-p, p-(y1-r), 0)
            dx = r-math.sqrt(max(0,r*r-dy*dy)) if dy>0 else 0.
            left,right = max(0,math.ceil(x0+dx-.5)),min(n,math.ceil(x1-dx-.5))
            if right>left: rows[y][left*4:right*4]=rgba*(right-left)
    draw((.10,.10,.90,.90),.18,(23,23,148,255))
    draw((.24,.38,.76,.74),.04,(232,238,255,255))
    draw((.24,.22,.76,.34),.03,(74,86,200,255))
    draw((.28,.54,.72,.58),0,(23,23,148,255))
    draw((.665,.765,.715,.815),.025,(246,201,69,255))
    def chunk(t,b): return struct.pack(">I",len(b))+t+b+struct.pack(">I",binascii.crc32(t+b)&0xffffffff)
    raw=b"".join(b"\0"+row for row in rows)
    return b"\x89PNG\r\n\x1a\n"+chunk(b"IHDR",struct.pack(">IIBBBBB",n,n,8,6,0,0,0))+chunk(b"IDAT",zlib.compress(raw,7))+chunk(b"IEND",b"")

def stage_source_only(out,specs,types):
    manifest={"schema":"misaka-macos-staged-assets-v2","flowers":[],"toolbar":[],"app_icon":[],"fallback_icon_used":True,
        "fallback_renderer":"stdlib-only cobalt scanner glyph","excluded_proprietary":["V550_EScan_3924_AM.exe","esfweb.bin","digital-ice-original-badge.bmp","PERV550R.ICC","PERV550F.ICC"]}
    for fn,sz,scale in specs:
        p=out/"AppIcon.iconset"/fn;b=glyph(sz);p.write_bytes(b)
        manifest["app_icon"].append({"file":p.relative_to(out).as_posix(),"size":sz,"scale":scale,"sha256":hashlib.sha256(b).hexdigest()})
    chunks=b"".join(t+struct.pack(">I",8+len(glyph(sz)))+glyph(sz) for t,sz in types)
    p=out/"AppIcon.icns";b=b"icns"+struct.pack(">I",8+len(chunks))+chunks;p.write_bytes(b)
    manifest["icns"]={"file":p.name,"bytes":len(b),"sha256":hashlib.sha256(b).hexdigest()}
    (out/"manifest.json").write_text(json.dumps(manifest,indent=2)+"\n");return manifest
