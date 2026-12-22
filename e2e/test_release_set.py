import copy, json, unittest
from pathlib import Path
from release_set import valid,sidehash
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
 def test_sidecar_token_bound_to_name(self):
    h='a'*64
    sidehash((h+' *Peek.exe\n').encode(),'Peek.exe',h,False)
    sidehash(h.encode(),'Peek.exe',h,True)
    for x,single in [(h.encode(),False),((h+' *Other.exe').encode(),False),((h+' *Peek.exe\n'+h+' *Peek.exe').encode(),True)]:
        with self.assertRaises(ValueError):sidehash(x,'Peek.exe',h,single)
