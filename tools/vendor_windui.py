#!/usr/bin/env python3
"""Pin WindUI and make its bundled icon path independent of HTTP."""
from pathlib import Path
import hashlib
import json
import re
from urllib.request import urlopen
ROOT = Path(__file__).resolve().parents[1]
REV = 'd2c9bac5f96f997418d680d19cb759892542e492'
BASE = 'https://raw.githubusercontent.com/Footagesus/WindUI/' + REV + '/'

def main():
    original = urlopen(BASE + 'dist/main.lua', timeout=30).read()
    source = original.decode()
    # The distribution already embeds these packs. Use embedded Lucide only;
    # the other five packs are unused by Vichop and dominate the file size.
    for key, module in [('lucide','b'),('solar','c'),('craft','d'),('geist','e'),('sfsymbols','f'),('gravity','g')]:
        pattern = key + r'=IsExploit\(\)and Loadstring\(\nGet"[^\"]+"\n\)\(\)or a.load\x27' + module + r'\x27'
        source, count = re.subn(pattern, key + "=a.load'" + module + "'", source)
        assert count == 1, (key,count)
    for module,next_module in [('c','d'),('d','e'),('e','f'),('f','g'),('g','h')]:
        start=source.index('function a.'+module+'()')
        end=source.index('function a.'+next_module+'()',start)
        source=source[:start]+'function a.'+module+'() return {Icons={},Spritesheets={}} end '+source[end:]
    old='function p.DisconnectAll()\nfor r,u in next,p.Signals do\nlocal v=table.remove(p.Signals,r)\nv:Disconnect()\nend\nend'
    assert old in source
    source=source.replace(old,'function p.DisconnectAll()\nwhile #p.Signals>0 do\nlocal v=table.remove(p.Signals)\npcall(function()v:Disconnect()end)\nend\nend')
    source=source.replace('an.InputBegan:Connect(function(ap,aq)', 'aa.Creator.AddSignal(an.InputBegan,function(ap,aq)')
    source=source.replace('an.InputEnded:Connect(function(ap,aq)', 'aa.Creator.AddSignal(an.InputEnded,function(ap,aq)')
    # Make dropdown options easier to tap without scaling their text down.
    source=source.replace('Size=UDim2.new(1,0,0,36),', 'Size=UDim2.new(1,0,0,44),')
    # Preserve a normal default font; no custom font downloads are configured.
    dest=ROOT/'src/vendor';dest.mkdir(exist_ok=True)
    (dest/'windui.lua').write_text(source)
    (dest/'WindUI.LICENSE').write_bytes(urlopen(BASE+'LICENSE',timeout=30).read())
    (dest/'windui.lock.json').write_text(json.dumps({'repository':'https://github.com/Footagesus/WindUI','commit':REV,'version':'1.6.66','upstream_sha256':hashlib.sha256(original).hexdigest(),'patched_sha256':hashlib.sha256(source.encode()).hexdigest(),'patches':['Use embedded icon packs without HTTP','Keep Lucide; omit five unused icon packs','Drain all signal connections on cleanup','Track the two global input listeners with Creator','44px dropdown rows']},indent=2)+'\n')
    print('Vendored WindUI:',len(source.encode()),'bytes')
if __name__=='__main__':main()
