#!/usr/bin/env python3
"""Find the patcher.liferay.com fix that a rebase conflict should start from.

Usage: patcher_fix.py <TICKET>[,<TICKET>...] [<project version>]
       patcher_fix.py --edit-url <conflict fix id> <branch> <git remote url>

Lists the fixes whose content is exactly the given tickets. For each Rebase fix (type Rebase, which is what Patcher
creates when it carries an existing fix to another project version, and which ends in status Rebase Conflict when that
fails), it also prints the fix it was rebased from: the one fix on that fix's "View Fixes" page. That source fix's
fix-pack-fix-<id> tag on the upstream remote holds the commits to rebase, on top of the release tag named after its
project version.

The last line is machine-readable when there is one answer:
  SOURCE fix-pack-fix-<id> <base tag> <conflict fix id>
or, when no fix (on that project version) has status Rebase Conflict:
  NO_CONFLICT there is no rebase conflict for <tickets> [on <version>][: fix <id> (...) is already Complete on <version>]

With --edit-url, prints the URL of the conflict fix's edit form with the branch and the fork's git remote URL as
Committish and Git Remote URL (and the fix's product and project version), the same parameters the patcher userscript
and liferay-faster-deploy's patcher script fill the form from. It changes nothing: the user reviews the form and saves.
Refuses (exit 1) when the fix is not in status Rebase Conflict.

Reads the session cookies from Firefox (firefox_cookies.py) and scrapes the p_auth token. Exits with status 2 when
Firefox has no valid patcher.liferay.com session: sign in at LOGIN_URL in Firefox, wait ~15 seconds so Firefox saves
its session, and run again.
"""

import html
import json
import re
import sys
from os.path import dirname

import requests

sys.path.insert(0, dirname(__file__))

from firefox_cookies import get_firefox_cookies

BASE_URL = 'https://patcher.liferay.com'
LOGIN_URL = BASE_URL + '/c/portal/login'
EXIT_LOGIN_REQUIRED = 2

NS = '_1_WAR_osbpatcherportlet_'

STATUS_LABELS = {'100': 'Complete', '101': 'Adding', '102': 'Conflict', '103': 'Failed', '111': 'Rebase Conflict', '112': 'Rebasing'}
TYPE_LABELS = {'0': 'Patch', '1': 'Workaround', '2': 'Generated', '3': 'Excluded', '4': 'Fix Pack', '5': 'Generated Private Public', '6': 'Rebase', '7': 'Auto Fix'}

def login_required(message):
	print(f'{message}: sign in at {LOGIN_URL} in Firefox, wait ~15 seconds, then run this again', file=sys.stderr)
	sys.exit(EXIT_LOGIN_REQUIRED)

def get_session():
	cookies = get_firefox_cookies('patcher.liferay.com', ['mod_auth_openidc_session', 'JSESSIONID'])

	if cookies is None:
		login_required('no Firefox profile has patcher.liferay.com session cookies')

	cookies = {'COOKIE_SUPPORT': 'true'} | cookies

	r = requests.get(BASE_URL + '/group/guest/patching', cookies=cookies, allow_redirects=False)

	if r.status_code != 200:
		login_required(f'patcher.liferay.com returned {r.status_code}, the Firefox session has expired')

	m = re.search(r'''Liferay\.authToken\s*=\s*['"]([^'"]+)['"]''', r.text) or re.search(r'''\bauthToken\s*:\s*['"]([^'"]+)['"]''', r.text)

	if m is None:
		login_required('no Liferay.authToken on patcher.liferay.com, the Firefox session has expired')

	return cookies, m.group(1)

def get_html(cookies, path, params=None):
	r = requests.get(BASE_URL + path, cookies=cookies, params=params, allow_redirects=False)

	if r.status_code != 200:
		login_required(f'{path} returned {r.status_code}')

	return r.text

def cell_text(cell):
	return re.sub(r'\s+', ' ', html.unescape(re.sub(r'<[^>]+>', ' ', cell))).strip()

def table_rows(text):
	for row in re.findall(r'<tr\b.*?</tr>', text, re.S):
		yield [cell_text(cell) for cell in re.findall(r'<td\b.*?</td>', row, re.S)]

def search_fixes(cookies, tickets):
	"""Fix search results: Fix ID, Content, Version, Product, Project Version, Git Hash, Patcher Status, ..., Type."""

	fixes = []
	page = 1

	while True:
		text = get_html(cookies, '/group/guest/patching', {
			'p_p_id': '1_WAR_osbpatcherportlet', 'p_p_state': 'exclusive',
			NS + 'advancedSearch': 'true', NS + 'andOperator': 'true', NS + 'hideOldFixVersions': 'false',
			NS + 'patcherFixName': ','.join(tickets), NS + 'delta': '200', NS + 'cur': str(page),
		})

		rows = [cells for cells in table_rows(text) if len(cells) >= 12 and cells[1].isdigit()]

		for cells in rows:
			fixes.append({
				'id': cells[1], 'content': cells[2], 'version': cells[3], 'projectVersion': cells[5],
				'gitHash': cells[6], 'status': cells[7], 'type': cells[10],
			})

		if len(rows) < 200:
			return fixes

		page += 1

def view_fix(cookies, auth_token, fix_id):
	r = requests.get(
		BASE_URL + '/api/jsonws/osb-patcher-portlet.fixes/view', cookies=cookies, params={'id': fix_id, 'p_auth': auth_token},
		allow_redirects=False)

	if r.status_code != 200:
		login_required(f'fixes/view returned {r.status_code}')

	data = json.loads(r.text)['data']

	return {
		'id': fix_id, 'content': data.get('patcherFixName', ''), 'version': data.get('keyVersion', ''),
		'projectVersion': data.get('patcherProjectVersionName', ''),
		'status': STATUS_LABELS.get(data.get('status'), data.get('status')), 'type': TYPE_LABELS.get(data.get('type'), data.get('type')),
		'productVersionId': data.get('patcherProductVersionId', ''), 'projectVersionId': data.get('patcherProjectVersionId', ''),
	}

def edit_url(fix_id, committish, git_remote_url):
	cookies, auth_token = get_session()
	fix = view_fix(cookies, auth_token, fix_id)

	print(describe(fix), file=sys.stderr)

	if fix['status'] != 'Rebase Conflict':
		print(f"fix {fix_id} is {fix['status']}, not Rebase Conflict; not updating it", file=sys.stderr)
		sys.exit(1)

	# the userscript copies these values into the form as they are, without decoding them
	params = {
		'patcherProductVersionId': fix['productVersionId'], 'patcherProjectVersionId': fix['projectVersionId'],
		'patcherFixName': fix['content'], 'committish': committish, 'gitRemoteURL': git_remote_url,
	}

	query = '&'.join(f'{NS}{key}={value}' for key, value in params.items() if value)

	print(f'{BASE_URL}/group/guest/patching/-/osb_patcher/fixes/{fix_id}/edit?{query}')

def source_fix_ids(cookies, fix_id):
	"""The fixes listed on a fix's "View Fixes" page: for a Rebase fix, the fix it was rebased from."""

	text = get_html(cookies, f'/group/guest/patching/-/osb_patcher/fixes/{fix_id}/fixes', {'p_p_state': 'pop_up'})

	return [cells[1] for cells in table_rows(text) if len(cells) > 1 and cells[1].isdigit()]

def ticket_set(content):
	return frozenset(t.strip() for t in content.split(',') if t.strip())

def describe(fix):
	return f"{fix['id']}  {fix['projectVersion']:<22} {fix['status']:<16} {fix['type']:<10} v{fix['version']}  {fix['content']}"

def main():
	if len(sys.argv) < 2:
		print(__doc__, file=sys.stderr)
		sys.exit(1)

	if sys.argv[1] == '--edit-url':
		if len(sys.argv) != 5:
			print(__doc__, file=sys.stderr)
			sys.exit(1)

		edit_url(*sys.argv[2:5])
		return

	tickets = sorted(ticket_set(sys.argv[1].upper()))
	project_version = sys.argv[2] if len(sys.argv) > 2 else None

	cookies, auth_token = get_session()

	fixes = [fix for fix in search_fixes(cookies, tickets) if ticket_set(fix['content']) == set(tickets)]

	if not fixes:
		print(f'no fix on patcher.liferay.com has exactly {",".join(tickets)}')
		sys.exit(1)

	answers = []

	for fix in sorted(fixes, key=lambda fix: int(fix['id'])):
		print(describe(fix))

		if fix['type'] != 'Rebase':
			continue

		for source_id in source_fix_ids(cookies, fix['id']):
			source = view_fix(cookies, auth_token, source_id)
			print(f"    rebased from {describe(source)}  -> fix-pack-fix-{source_id}")

			if fix['status'] == 'Rebase Conflict' and (project_version is None or fix['projectVersion'] == project_version):
				answers.append((source_id, source['projectVersion'], fix['id']))

	answers = sorted(set(answers))

	if len(answers) == 1:
		source_id, base_tag, conflict_id = answers[0]
		print(f'SOURCE fix-pack-fix-{source_id} {base_tag} {conflict_id}')
	elif not answers:
		where = f' on {project_version}' if project_version else ''
		complete = [fix for fix in fixes if fix['status'] == 'Complete' and (project_version is None or fix['projectVersion'] == project_version)]
		detail = ''

		if project_version and complete:
			latest = max(complete, key=lambda fix: int(fix['id']))
			detail = f": fix {latest['id']} ({latest['type']}, git hash {latest['gitHash']}) is already Complete{where}"

		print(f"NO_CONFLICT there is no rebase conflict for {','.join(tickets)}{where}{detail}")
	else:
		print('more than one Rebase Conflict fix matches; pick one:')

		for source_id, base_tag, conflict_id in answers:
			print(f'    conflict fix {conflict_id}: fix-pack-fix-{source_id} on {base_tag}')

if __name__ == '__main__':
	main()
