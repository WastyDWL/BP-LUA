"""Structural regression for generated IDE metadata; does not execute game code."""
from pathlib import Path
import csv,json,re
root=Path(__file__).resolve().parents[1]
catalog=json.loads((root/'docs/core/api-catalog.json').read_text(encoding='utf-8'))
assert catalog['schema_version']==2
sections=('public','advanced','discovered','excluded','non_callable_data')
assert all(catalog['counts'][key]==len(catalog[key]) for key in sections)
for key in ('public','advanced'):
    assert all(x['callable'] and x['name'] and x['signature'] and x['description'] for x in catalog[key])
for key in ('discovered','excluded','non_callable_data'):
    assert all(not x['callable'] for x in catalog[key])
assert len({x['name'] for x in catalog['public']+catalog['advanced']})==len(catalog['public']+catalog['advanced'])
native=[x for x in catalog['advanced'] if x.get('dll') and x.get('export')]
assert {x['name'] for x in catalog['advanced'] if x not in native} == {'cutscene.available','cutscene.play'}
assert {x['name'] for x in catalog['public'] if x['name'].startswith('bp.cinematics.')} == {'bp.cinematics.is_busy','bp.cinematics.list','bp.cinematics.play_avi','bp.cinematics.play_rf2','bp.cinematics.state','bp.cinematics.status','bp.cinematics.stop_avi'}
bykey={(x['dll'],x['export']):x for x in native}
for mod in ('game','vital'):
    rows=list(csv.DictReader((root/f'docs/reverse/{mod}.dll.exports.csv').open(encoding='utf-8-sig')))
    expected={(mod+'.dll',x['mangled']) for x in rows}
    got={(x['dll'],x['export']) for key in ('advanced','discovered','excluded','non_callable_data') for x in catalog[key] if x.get('export') and x['dll']==mod+'.dll'}
    assert expected==got, (mod,len(expected-got),len(got-expected))
    assert sum(1 for x in native if x['dll']==mod+'.dll')==len([k for k in bykey if k[0]==mod+'.dll'])
    s=(root/f'lua/bp/api_{mod}.lua').read_text(encoding='utf-8')
    for name,export,conv,sig in re.findall(r'^\s*\["([^"\n]+)"\]\s*=\s*\{"([^"\n]+)",\s*"([cstf])",\s*"([^"]+)"\},',s,re.M):
        x=bykey[(mod+'.dll',export)]
        assert x['legacy_name'].split('.')[-1]==name
        assert len(x['parameters'])==len(sig.split('>')[0])
        assert not x['sdk_abi_type_match'] is False, 'Steam-generated signature disagrees with exact SDK types'
known=[x for x in catalog['advanced'] if x['source']=='lua/bp/known.lua']
assert len(known)==47 and all(x['sdk_exact_signature'] for x in known)
assert all(x['sdk_abi_type_match'] is True for x in known)
assert not any(x['status']=='abi_review_required' for x in known)
assert sum(x['sdk_exact_signature'] for x in native)==2514
assert sum(x['sdk_abi_type_match'] is True for x in native)==2514
assert catalog['counts']['sdk_abi_review_required']==0
assert all(p['sdk_name'] for x in native if x['sdk_exact_signature'] for p in x['parameters'])
found=next(x for x in catalog['discovered'] if x.get('export')=='missionAccomplish')
assert [p['sdk_name'] for p in found['parameters']]==['mission_id','subid','bSetTriger'] and not found['callable']
assert bykey[('game.dll','?missionTake@@YAXH@Z')]['callable']
assert next(x for x in catalog['discovered'] if x.get('export')=='tdmSetScale')['parameters'][0]['sdk_name']=='minPerDay'
assert '0.96/minPerDay' in next(x for x in catalog['discovered'] if x.get('export')=='tdmSetScale')['description']
print('PASS: all 3589 export names accounted for; 2814 native mappings; source names, SDK metadata, ABI flags, discovered safety.')

# Evidence scopes must not promote a sandbox/mock test to an in-game result.
records=json.loads((root/'docs/core/api-runtime-evidence.json').read_text(encoding='utf-8'))['records']
for entry in catalog['public']+catalog['advanced']:
    expected=[r for r in records if r['name'] in {entry['name'],entry.get('legacy_name')}]
    assert entry['runtime_evidence']==expected
    assert entry['verified_runtime']==any(r['verification_scope']=='actual_game' for r in expected)
    assert set(entry['verification_scopes'])=={r['verification_scope'] for r in expected}
assert not any(x.get('verified_runtime',False) for k in ('discovered','excluded','non_callable_data') for x in catalog[k])
print('PASS: runtime evidence linked; actual-game, sandbox, native-mock scopes distinguished.')
