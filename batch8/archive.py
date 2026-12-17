"""Sample public USD-M archive. No credentials. No inference of historical listing from today's exchangeInfo."""
import datetime as dt, json, zipfile, subprocess, hashlib, csv, io, pathlib, concurrent.futures
root=pathlib.Path('archive')
root.mkdir(exist_ok=True)
def fetch(key):
    url='https://data.binance.vision/data/futures/um/monthly/klines/BTCUSDT/2h/BTCUSDT-2h-'+key+'.zip'
    rec=dict(month=key,url=url,market='USD-M',interval='2h',symbol='BTCUSDT')
    def get(s):
        return subprocess.check_output(['curl','-fsS','--max-time','20',url+s],stderr=subprocess.DEVNULL)
    try:
        data=get('')
        sha=hashlib.sha256(data).hexdigest()
        rec.update(sha256=sha,bytes=len(data))
        archive=zipfile.ZipFile(io.BytesIO(data))
        rows=list(csv.reader(io.StringIO(archive.read(archive.namelist()[0]).decode())))
        if rows[0][0]=='open_time':rows.pop(0)
        a=dt.datetime.fromisoformat(key+'-01T00:00:00+00:00')
        b=(a+dt.timedelta(days=32)).replace(day=1)
        expected=list(range(int(a.timestamp()*1000),int(b.timestamp()*1000),7200000))
        if [int(r[0]) for r in rows]!=expected or any(int(r[6])!=int(r[0])+7199999 or float(r[7])<0 for r in rows):raise ValueError('grid/volume')
        rec.update(start=expected[0],end_exclusive=expected[-1]+7200000,count=len(rows))
        (root/(key+'.zip')).write_bytes(data)
        if get('.CHECKSUM').decode().split()[0]!=sha:raise ValueError('checksum')
        rec['verified']=True
    except Exception as e:rec['error']=type(e).__name__+(' checksum unavailable' if 'count' in rec and isinstance(e,subprocess.CalledProcessError) else '')
    return rec
if __name__=='__main__':
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        report=list(pool.map(fetch,['%04d-%02d'%(i//12,i%12+1) for i in range(2024*12+8,2026*12+11)]))
    (root/'manifest.json').write_text(json.dumps(report,indent=2)+'\n')
    print(len(report),sum(x.get('count',0) for x in report),sum(bool(x.get('verified')) for x in report))
