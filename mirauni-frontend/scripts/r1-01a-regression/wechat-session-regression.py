"""Runtime check: a forged wechat_session query parameter must not establish identity."""
import json
import os
import sys
import urllib.parse

from playwright.sync_api import sync_playwright

base_url = os.environ.get('MIRAUNI_BASE_URL', 'http://127.0.0.1:3010')
fake_session = json.dumps({
    'access_token': 'attacker-access-token',
    'refresh_token': 'attacker-refresh-token'
})
url = f'{base_url}/login?wechat_session={urllib.parse.quote(fake_session)}'

with sync_playwright() as p:
    browser = p.chromium.launch(headless=True, channel='chrome')
    context = browser.new_context()
    page = context.new_page()
    page.goto(url, wait_until='domcontentloaded', timeout=30000)
    page.wait_for_timeout(2500)
    cookies = context.cookies()
    leaked = any('attacker-' in json.dumps(cookie) for cookie in cookies)
    browser.close()

print(f'URL_AFTER_LOAD={page.url}')
print(f'COOKIE_COUNT={len(cookies)}')
print(f'TOKEN_INJECTED={str(leaked).lower()}')
if leaked:
    sys.exit(1)
print('PASS URL session injection regression')
