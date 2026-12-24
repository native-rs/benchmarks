#!/usr/bin/env python3
"""Verify immutable public release identities and files. Does not install or run anything."""
import argparse, concurrent.futures, hashlib, json, os, re, tempfile
from pathlib import Path
from urllib.parse import urlparse
from urllib.request import build_opener, HTTPRedirectHandler, Request

PRODUCTS={n:n for n in ('path','hub','pack','run','shell','srez','clip','flow')}
PRODUCTS.update(dict.fromkeys(('peek','find','disk'),'path'))
HEX=re.compile(r'[0-9a-f]{64}\Z')
NAMES=re.compile(r'[A-Za-z0-9._-]{1,140}\Z')
HOSTS={'api.github.com','github.com','release-assets.githubusercontent.com','objects.githubusercontent.com'}
class LimitedRedirect(HTTPRedirectHandler):
    def redirect_request(self,req,fp,code,msg,headers,newurl):
        u=urlparse(newurl)
        if req.has_header('Authorization'): raise ValueError('authenticated metadata redirect refused')
        if u.scheme!='https' or u.hostname not in HOSTS or u.username or u.password or u.port not in (443,None):
            raise ValueError('unexpected redirect host')
        return super().redirect_request(req,fp,code,msg,headers,newurl)
def read(url,limit,output=None,metadata=False):
    if urlparse(url).hostname not in HOSTS: raise ValueError('unexpected URL')
    headers={'User-Agent':'native-release-set/1','Accept':'*/*'}
    if metadata:
        if not re.fullmatch(r'https://api[.]github[.]com/repos/native-rs/[a-z]+/releases/tags/(?:light-)?v[0-9.]+',url): raise ValueError('metadata origin')
        # Only public REST metadata sees GitHub Actions' ephemeral contents:read token.
        # Public installer/checksum downloads and all cross-host redirects never receive it.
        t=os.environ.get('NATIVE_ACTIONS_METADATA_TOKEN')
        if t: headers['Authorization']='Bearer '+t
    req=Request(url, headers=headers)
    with build_opener(LimitedRedirect()).open(req, timeout=90) as r:
        acc=hashlib.sha256(); size=0; raw=bytearray()
        while True:
            data=r.read(1<<20)
            if not data: break
            size+=len(data)
            if size>limit: raise ValueError('file exceeds recorded length')
            acc.update(data)
            if output is not None: output.write(data)
            elif limit<=8_000_000: raw.extend(data)
    return bytes(raw), size, acc.hexdigest()
def valid(m):
    if m.get('schema')!=1 or m.get('kind') not in ('published-baseline-not-candidate','release-candidate','published-release-set'): raise ValueError('manifest schema')
    if set(m['pins'])!={'sdk','design','bridge'} or not all(re.fullmatch(r'[0-9a-f]{40}',v) for v in m['pins'].values()): raise ValueError('pins')
    primary=[]; assets=set(); ids=set(); families={}
    for a in m['packages']:
        c=a['component']; r=a['repo']; tag=a['tag']; v=a['version']
        if m['kind']=='published-release-set':
            if type(a.get('release_id')) is not int or a['release_id']<=0: raise ValueError('release ID')
            identity=(r,tag,v,a['release_id'])
            if families.setdefault(c,identity)!=identity: raise ValueError('installer family mix')
        if PRODUCTS.get(c)!=r or not re.fullmatch(r'\d+\.\d+\.\d+',v) or not re.fullmatch(r'(light-)?v\d+\.\d+\.\d+',tag): raise ValueError('repo/tag/version')
        if c in ('peek','find','disk'):
            if not tag.startswith('light-'): raise ValueError('wrong channel')
        elif tag!='v'+v: raise ValueError('wrong release')
        if not (NAMES.fullmatch(a['asset']) and a['asset'].endswith(('.exe','.msi')) and v in a['asset']): raise ValueError('asset')
        if a['sidecar'] not in (a['asset']+'.sha256','SHA256SUMS.txt'): raise ValueError('checksum file')
        if a['mode'] not in ('primary','alternate') or a['asset'] in assets or a['id'] in ids: raise ValueError('duplicate/invalid installer')
        if a['mode']=='primary': primary.append(c)
        if 'bindings' in m and a['mode']=='primary':
            i=a.get('installed',{})
            if not (HEX.fullmatch(i.get('pe','')) and type(i.get('pe_size')) is int and 0<i['pe_size']<300_000_000 and re.fullmatch(r'native[.][A-Za-z.]+_is1',i.get('arp',''))): raise ValueError('installed PE identity')
            for k in ('exe','dir'):
                if not all(re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9 ._-]*',part) and not part.endswith(('.', ' ')) for part in re.split(r'[\\\\/]',i.get(k,''))): raise ValueError('installed path')
            if not i['exe'].lower().endswith('.exe'): raise ValueError('installed executable')
        assets.add(a['asset']); ids.add(a['id'])
        if not all(HEX.fullmatch(a[k]) for k in ('sha','sidecar_sha')) or not all(type(a[k]) is int and a[k]>0 for k in ('id','sidecar_id','size')) or a['size']>300_000_000: raise ValueError('identity')
    if sorted(primary)!=sorted(PRODUCTS): raise ValueError('one primary installer per product required')
def sidehash(raw,n,expected,single):
    hits=[]
    for line in raw.decode('utf-8-sig').splitlines():
        # GNU sha256sum: hash [ *]filename. One-hash form only for a per-asset sidecar.
        tok=line.strip().split(maxsplit=1)
        if len(tok)==1 and single and re.fullmatch(r'(?i)[a-f0-9]{64}',tok[0]): hits.append(tok[0].lower())
        if len(tok)==2 and re.fullmatch(r'(?i)[a-f0-9]{64}',tok[0]) and tok[1].lstrip('*')==n: hits.append(tok[0].lower())
    if hits!=[expected]: raise ValueError('checksum does not uniquely confirm named installer: '+n)
def one(a,d,keep):
    n=a['asset']; repo=a['repo']; tag=a['tag']; get=lambda k: next(x for x in d['assets'] if x['name']==k)
    asset=get(n); side=get(a['sidecar'])
    if 'release_id' in a and a['release_id']!=d['id']: raise ValueError('published release ID mismatch: '+n)
    if d.get('draft') or d.get('prerelease') or d['tag_name']!=tag: raise ValueError('not the named stable release')
    for api,k,sk in ((asset,'id','sha'),(side,'sidecar_id','sidecar_sha')):
        if api['id']!=a[k] or api['state']!='uploaded' or api['digest']!='sha256:'+a[sk]: raise ValueError('published immutable identity mismatch: '+n)
    if a['size']!=asset['size']: raise ValueError('advertised size')
    root=f'https://github.com/native-rs/{repo}/releases/download/{tag}/'
    raw,sz,checksum=read(root+a['sidecar'],32768)
    if sz!=side['size'] or checksum!=a['sidecar_sha']: raise ValueError('wrong public checksum file')
    sidehash(raw,n,a['sha'],a['sidecar']==n+'.sha256')
    with tempfile.NamedTemporaryFile(dir=keep,delete=False) as t:
        temp=Path(t.name)
        try:
            _,sz,h=read(root+n,a['size'],t)
        except BaseException:
            t.close(); temp.unlink(missing_ok=True); raise
    try:
        if sz!=a['size'] or h!=a['sha']: raise ValueError('downloaded payload mismatch: '+n)
        if keep:
            final=Path(keep)/n
            if final.exists(): raise ValueError('refuse to overwrite existing installer: '+n)
            temp.replace(final)
    finally: temp.unlink(missing_ok=True)
    return {'component':a['component'],'family_asset':n,'tag':tag,'version':a['version'],'size':sz,'sha256':h,'asset_id':asset['id'],'release_id':d['id'],'sidecar_verified':True}
def subset(packages,spec,primary_only):
    selected=spec.split(',') if spec is not None else sorted(PRODUCTS)
    if not selected or len(selected)!=len(set(selected)) or not set(selected)<=set(PRODUCTS):
        raise ValueError('unknown or duplicate workload product')
    return [p for p in packages if p['component'] in selected and (not primary_only or p['mode']=='primary')]
def main(argv=None):
    p=argparse.ArgumentParser();p.add_argument('manifest',type=Path);p.add_argument('--keep',type=Path);p.add_argument('--report',type=Path,required=True);p.add_argument('--validate-only',action='store_true');p.add_argument('--products');p.add_argument('--primary-only',action='store_true');opts=p.parse_args(argv)
    m=json.loads(opts.manifest.read_text(encoding='utf-8'));valid(m)
    selected=subset(m['packages'],opts.products,opts.primary_only)
    if opts.validate_only: return
    if opts.keep: opts.keep.mkdir(exist_ok=False,parents=True)
    releases={}
    for a in selected:
        key=(a['repo'],a['tag'])
        if key not in releases: releases[key]=json.loads(read('https://api.github.com/repos/native-rs/%s/releases/tags/%s'%key,8_000_000,metadata=True)[0])
    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        out=list(pool.map(lambda a:one(a,releases[(a['repo'],a['tag'])],opts.keep),selected))
    opts.report.write_text(json.dumps({'type':'public-byte-identity-only','kind':m['kind'],'pins':m['pins'],'release_ready':False,'packages':out},indent=2)+'\n',encoding='utf-8')
    print(f'{len(out)} installers verified; byte identity only, not a lifecycle or Windows 11 verdict.')
if __name__=='__main__': main()
