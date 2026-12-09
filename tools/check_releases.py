"""检查 GitHub Release 上的构建产物与软件源。

用途：CI 出包后，确认 CoursePet.ipa / apps.json / icon.png 三个 asset
是否真的上传成功、apps.json 里的版本号与下载地址是否正确。
本机没有 Xcode、也看不到 CI 日志时，这是从外部验证发布链路的手段。

用法：
    python tools/check_releases.py            # 列最近 8 个 release
    python tools/check_releases.py --source   # 顺便打印最新 apps.json 内容
"""
import gzip
import json
import socket
import ssl
import sys
import zlib

CTX = ssl.create_default_context()
REPO = 'Zhr65/coursepet-ios'


def _raw_get(host, path):
    raw = socket.create_connection((host, 443), timeout=25)
    s = CTX.wrap_socket(raw, server_hostname=host)
    req = (
        'GET %s HTTP/1.1\r\nHost: %s\r\n'
        'User-Agent: probe\r\n'
        'Accept: application/vnd.github+json\r\n'
        'Accept-Encoding: identity\r\n'
        'Connection: close\r\n\r\n'
    ) % (path, host)
    s.sendall(req.encode())
    buf = b''
    while True:
        c = s.recv(65536)
        if not c:
            break
        buf += c
    s.close()

    head, _, body = buf.partition(b'\r\n\r\n')
    lines = head.split(b'\r\n')
    status = lines[0].decode('latin1', 'replace')
    headers = {}
    for ln in lines[1:]:
        if b':' in ln:
            k, _, v = ln.partition(b':')
            headers[k.strip().lower().decode()] = v.strip().decode('latin1', 'replace')

    # GitHub 走 chunked，不处理会拿到一堆十六进制长度前缀
    if headers.get('transfer-encoding', '').lower() == 'chunked':
        out = b''
        i = 0
        while i < len(body):
            j = body.find(b'\r\n', i)
            if j < 0:
                break
            try:
                n = int(body[i:j].split(b';')[0], 16)
            except ValueError:
                break
            if n == 0:
                break
            out += body[j + 2:j + 2 + n]
            i = j + 2 + n + 2
        body = out

    enc = headers.get('content-encoding', '').lower()
    if enc == 'gzip':
        body = gzip.decompress(body)
    elif enc == 'deflate':
        body = zlib.decompress(body)

    return status, headers, body


def http_get(host, path, max_redirects=6):
    """GET，自动跟随重定向。返回 (status, body)。"""
    status, headers, body = _raw_get(host, path)
    hops = 0
    while hops < max_redirects and any(c in status for c in ('301', '302', '307')):
        loc = headers.get('location', '')
        if not loc:
            break
        if loc.startswith('https://'):
            rest = loc[len('https://'):]
            host, _, p = rest.partition('/')
            path = '/' + p
        elif loc.startswith('http://'):
            rest = loc[len('http://'):]
            host, _, p = rest.partition('/')
            path = '/' + p
        else:
            path = loc
        status, headers, body = _raw_get(host, path)
        hops += 1
    return status, body


def list_releases(limit=8):
    st, body = http_get('api.github.com', '/repos/%s/releases?per_page=%d' % (REPO, limit))
    print('HTTP:', st)
    data = json.loads(body.decode('utf-8'))
    print('releases:', len(data))
    for r in data:
        assets = [a['name'] for a in r.get('assets', [])]
        print('  tag=%-28s name=%-32s assets=%s'
              % (r.get('tag_name'), r.get('name'), assets))
    if data:
        latest = data[0]
        print('\n最新 release:', latest.get('tag_name'))
        print('发布时间   :', latest.get('published_at'))
        print('页面       :', latest.get('html_url'))
    return data


def show_source():
    print('\n=== 最新 apps.json ===')
    st, body = http_get('github.com', '/%s/releases/latest/download/apps.json' % REPO)
    print('HTTP:', st)
    text = body.decode('utf-8', 'replace')
    try:
        print(json.dumps(json.loads(text), ensure_ascii=False, indent=2))
    except Exception:
        print(text[:3000])


def main():
    list_releases()
    if '--source' in sys.argv:
        show_source()


if __name__ == '__main__':
    main()
