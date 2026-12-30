"""Generate printable A4 signs from the bundled map catalogs. Requires qrcode."""
from pathlib import Path
from urllib.parse import urlencode
from html import escape
import json
import qrcode

ROOT = Path(__file__).resolve().parents[1] / 'assets/maps'
NAMES = {'ammosov':'КФЕН','guk1':'ГУК · блок 1','guk2':'ГУК · блок 2',
         'guk3':'ГУК · блок 3','kit':'КИТ','yunost':'Юность'}

def marks():
    for plan in sorted(ROOT.glob('*.svg')):
        b, floor = plan.stem.rsplit('_f',1)
        name = ('rooms_f' if b=='ammosov' else f'rooms_{b}_f') + floor + '.json'
        for room in json.loads((ROOT/'rooms'/name).read_text(encoding='utf8')):
            url = 'https://kampus-it.github.io/campus_imi/?' + urlencode(
                dict(map=b,floor=floor,room=room))
            qr = qrcode.QRCode(border=4, box_size=5)
            qr.add_data(url)
            qr.make(fit=True)
            yield b,floor,room,url,qr

def render():
    yield """<!doctype html><html lang="ru"><meta charset="utf-8"><title>Метки Campus IMI</title>
<style>@page{size:A4;margin:10mm}body{font:16px Arial;margin:0}
article{display:inline-flex;width:92mm;height:89mm;box-sizing:border-box;align-items:center;
justify-content:center;flex-direction:column;border:1px dashed #789;break-inside:avoid}
svg{width:56mm;height:56mm}strong{font-size:21px;color:#143461}small{font-size:13px}</style><body>"""
    for b,floor,room,url,qr in marks():
        rows = qr.get_matrix()
        size = len(rows)
        d = ''.join(f'M{x} {y}h1v1h-1z' for y,row in enumerate(rows)
                    for x,on in enumerate(row) if on)
        yield (f'<article><strong>{NAMES[b]} · {floor} этаж</strong>'
               f'<a href="{escape(url)}"><svg viewBox="0 0 {size} {size}" shape-rendering="crispEdges">'
               f'<path d="{d}"/></svg></a><b>{escape(room)}</b>'
               '<small>Откройте камеру, чтобы начать маршрут</small></article>')
    yield '</body></html>'

if __name__ == '__main__':
    Path('campus-labels.html').write_text(''.join(render()),encoding='utf8')
