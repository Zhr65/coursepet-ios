import pathlib

p = pathlib.Path('/root/coursepet-api/app/main.py')
s = p.read_text(encoding='utf-8')

if 'static_dist' in s:
    print('ALREADY_PATCHED')
    raise SystemExit(0)

anchor = 'app = FastAPI(title="CoursePet API", version="2.0")'
if anchor not in s:
    print('ANCHOR_NOT_FOUND')
    raise SystemExit(1)

patch = anchor + """

# IPA 静态分发：/dist/apps.json + /dist/CoursePet.ipa（自建源，加速国内下载）
from .static_dist import mount_static  # noqa: E402
mount_static(app)"""

s = s.replace(anchor, patch, 1)
p.write_text(s, encoding='utf-8')
print('PATCHED_OK')
