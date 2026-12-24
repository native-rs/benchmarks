import copy, json, unittest
from pathlib import Path
from release_set import valid,sidehash,read,LimitedRedirect,subset
from urllib.request import Request
class Locks(unittest.TestCase):
 def setUp(self): self.m=json.loads(Path(__file__).with_name('baseline.json').read_text())
 def test_complete(self):
    valid(self.m); self.assertEqual(len(self.m['packages']),16)
 def test_omissions_and_double_primary(self):
    for mutate in (lambda p:p.pop(0), lambda p:p.append(copy.deepcopy(p[0]))):
        a=copy.deepcopy(self.m); mutate(a['packages'])
        with self.assertRaises(ValueError): valid(a)
 def test_cross_repo_wrong_version_unknown_kind(self):
    changes=[('version','0.1.1'),('repo','shell'),('asset','../../proof.exe'),('tag','v0.0.0')]
    for k,v in changes:
        a=copy.deepcopy(self.m);a['packages'][0][k]=v
        with self.assertRaises(ValueError): valid(a)
    a=copy.deepcopy(self.m);a['kind']='release'
    with self.assertRaises(ValueError): valid(a)
 def test_authenticated_metadata_never_follows_a_redirect(self):
    r=Request('https://api.github.com/repos/native-rs/path/releases/tags/v0.3.77',headers={'Authorization':'test-no-real-credential'})
    with self.assertRaises(ValueError): LimitedRedirect().redirect_request(r,None,302,'',{},'https://github.com/native-rs/path')
    with self.assertRaises(ValueError): read('https://github.com/native-rs/path',256,metadata=True)
 def test_sidecar_token_bound_to_name(self):
    h='a'*64
    sidehash((h+' *Peek.exe\n').encode(),'Peek.exe',h,False)
    sidehash(h.encode(),'Peek.exe',h,True)
    for x,single in [(h.encode(),False),((h+' *Other.exe').encode(),False),((h+' *Peek.exe\n'+h+' *Peek.exe').encode(),True)]:
        with self.assertRaises(ValueError):sidehash(x,'Peek.exe',h,single)

 def test_current_receipts_require_stable_identity_and_family_coherence(self):
    a=json.loads(Path(__file__).with_name('current.json').read_text())
    valid(a)
    for count in ('release_id','sidecar_id'):
        b=copy.deepcopy(a); b['packages'][0][count]=0
        with self.assertRaises(ValueError): valid(b)
    b=copy.deepcopy(a); row=next(i for i in b['packages'] if i['component']=='hub' and i['mode']=='alternate')
    row['release_id']+=1
    with self.assertRaises(ValueError): valid(b)
