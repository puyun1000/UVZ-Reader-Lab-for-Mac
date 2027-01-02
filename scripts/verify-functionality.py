#!/usr/bin/env python3
"""Run the generated-fixture regression suite without changing user books."""
from pathlib import Path
import concurrent.futures,json,subprocess,sys
r=Path(__file__).resolve().parents[1];exe=r/'UVZ Reader Lab.app/Contents/MacOS/UVZReaderLab'
models=['page-type','pdf-studio','display-filter','text-conversion','online-model','catalog-routing','naming-model','model','editing-model','region-model']
tests=['bookmark_workflow','scan_types','library_bookmarks','page_sequence','page_addressing','catalog_page','page_adjustment','new_formats','conversion','multilingual_ocr','native_information','metadata_rules','archive','decoder','formats_editing','contents_text','region_ocr','information','bibliographic','batch_naming','naming_workspace','decoder_extended','missing_pdf_information','native_contents','pdf_outline_streams','raster_fidelity','reader019','pdf_vector']
jobs=[(name,[str(exe),'--'+name+'-tests']) for name in models]+[(name,[sys.executable,str(r/'Tests'/('test_'+name+'.py'))]) for name in tests]
def run(job):
 name,cmd=job;p=subprocess.run(cmd,capture_output=True,text=True,timeout=240)
 if p.returncode:raise RuntimeError(name+': '+p.stderr)
 return name,json.loads(p.stdout)
# Avoid resource contention between independent processes using Vision.
vision={'scan_types','reader019','batch_naming','naming_workspace','page_sequence','multilingual_ocr','region_ocr'}
with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
 results=dict(pool.map(run,[job for job in jobs if job[0] not in vision]))
for job in jobs:
 if job[0] in vision:results.update([run(job)])
print(json.dumps(dict(passed=sum(x['passed'] for x in results.values()),results=results),ensure_ascii=False,indent=2))
