"""Verify the frozen public binding assets with GitHub CLI's standard Sigstore verifier."""
import argparse, hashlib, json, os, subprocess, tempfile
from pathlib import Path
from release_set import read, valid

SIGNER='ead52698112592b8d5b1f03f4234eea478f3d260'
SIGNER_ID='https://github.com/native-rs/sdk/.github/workflows/release-binding-attest.yml@'+SIGNER
ROOT_SHA='3c2cc7f357dc064ec527fdcd78da6e9245c21a381e1abaa0f2b62b186bcac1a1'
MAN='native.binding-release.v1.json'
BUN='native.binding-release.v1.sigstore.json'
def check(ok,why):
    if not ok: raise ValueError(why)
def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('manifest',type=Path);parser.add_argument('out',type=Path);args=parser.parse_args()
    m=json.loads(args.manifest.read_text()); valid(m);check(set(m['bindings'])=={'clip','srez'},'binding set')
    root=Path(__file__).parent/'receipts/public-good-trusted-root.jsonl'
    check(hashlib.sha256(root.read_bytes()).hexdigest()==ROOT_SHA,'unexpected public trust root')
    report=[]
    for component,b in sorted(m['bindings'].items()):
        row,=[r for r in m['packages'] if r['component']==component and r['mode']=='primary']
        check(set(b['assets'])=={MAN,BUN},'binding assets')
        repo='native-rs/'+component;tag=row['tag']
        meta=json.loads(read(f'https://api.github.com/repos/{repo}/releases/tags/{tag}',8_000_000,metadata=True)[0])
        check((meta['id'],meta['tag_name'],meta['draft'],meta['prerelease'])==(row['release_id'],tag,False,False),'release ID')
        with tempfile.TemporaryDirectory() as work:
            for name,pin in b['assets'].items():
                a,=[v for v in meta['assets'] if v['name']==name]
                check((a['id'],a['size'],a['digest'],a['state'])==(pin['id'],pin['size'],'sha256:'+pin['sha'],'uploaded'), 'asset identity')
                data,size,digest=read(f'https://github.com/{repo}/releases/download/{tag}/{name}',32768)
                check((size,digest)==(pin['size'],pin['sha']), 'public bytes')
                (Path(work)/name).write_bytes(data)
            doc=json.loads((Path(work)/MAN).read_bytes());p=doc['proof']
            verified=subprocess.run(['gh','attestation','verify',str(Path(work)/MAN),'--repo',repo,'--bundle',str(Path(work)/BUN),'--custom-trusted-root',str(root),'--signer-digest',SIGNER,'--cert-identity',SIGNER_ID,'--cert-oidc-issuer','https://token.actions.githubusercontent.com','--source-digest',b['source'],'--source-ref','refs/heads/main','--deny-self-hosted-runners','--format','json'],check=True,stdout=subprocess.PIPE,timeout=90,env={k:v for k,v in os.environ.items() if k not in ('GH_TOKEN','GITHUB_TOKEN','NATIVE_ACTIONS_METADATA_TOKEN')})
            result,=json.loads(verified.stdout); result=result['verificationResult']; cert=result['signature']['certificate']
            check(result['statement']['subject']==[{'name':MAN,'digest':{'sha256':b['assets'][MAN]['sha']}}],'subject')
            expected={'sourceRepositoryIdentifier':str(b['repo_id']),'sourceRepositoryOwnerIdentifier':'367345899','buildConfigURI':f'https://github.com/{repo}/.github/workflows/{b["caller"]}@refs/heads/main','buildConfigDigest':b['source'],'buildTrigger':'push','runInvocationURI':f'https://github.com/{repo}/actions/runs/{b["run"]}/attempts/1'}
            check(all(cert.get(k)==v for k,v in expected.items()),'signing workflow/repository')
            check(any(x.get('type')=='Tlog' for x in result['verifiedTimestamps']),'no transparency log')
            check(doc['schema']=='native.binding-release.v1' and doc['sdk_rev']==m['pins']['sdk'] and doc['bridge_rev']==m['pins']['bridge'],'runtime identity')
            expected={'repo':repo,'repo_id':b['repo_id'],'tag':tag,'commit':b['source'],'prerelease':False,'release_id':row['release_id'],'family':'native-setup','component':'native.'+component,'asset_id':row['id'],'asset':row['asset'],'asset_bytes':row['size'],'asset_sha256':row['sha'],'attestation_run':b['run'],'attestation_attempt':1,'exe_sha256':row['installed']['pe']}
            check(all(p.get(k)==v for k,v in expected.items()),'signed manifest differs from public installer/payload')
            report.append({'repo':repo,'tag':tag,'release_id':row['release_id'],'installer_id':row['id'],'installed_pe':p['exe_sha256'],'signer':SIGNER,'binding_assets':b['assets']})
    args.out.write_text(json.dumps(report,indent=2)+'\n');print('Verified both exact public signed binding manifests.')
if __name__=='__main__':main()
