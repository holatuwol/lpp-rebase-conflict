#!/usr/bin/env python3
"""Find the patcher.liferay.com fix that a rebase conflict should start from.

Usage: patcher_fix.py <TICKET>[,<TICKET>...] [<project version>]
       patcher_fix.py --submit [--dry-run] <conflict fix id> <branch> <git remote url>
       patcher_fix.py --add [--dry-run] <TICKET>[,<TICKET>...] <project version> <branch> <git remote url>
       patcher_fix.py --wait <conflict fix id> [<interval seconds> [<timeout seconds>]]

Lists the fixes whose content is exactly the given tickets. For each Rebase fix (type Rebase, which is what Patcher
creates when it carries an existing fix to another project version, and which ends in status Rebase Conflict when that
fails), it also prints the fix it was rebased from: the one fix on that fix's "View Fixes" page. That source fix's
fix-pack-fix-<id> tag on the upstream remote holds the commits to rebase, on top of the release tag named after its
project version.

The last line is machine-readable when there is one answer:
  SOURCE fix-pack-fix-<id> <base tag> <conflict fix id>
preceded by the pages to check by hand: SOURCE_URL (the source fix on patcher.liferay.com), SOURCE_COMPARE (its
commits on GitHub, against its release tag) and CONFLICT_URL (the Rebase Conflict fix).
or, when there is no Rebase Conflict fix but an Auto Fix (type Auto Fix: patcher cherry-picks the tickets' commits from
master onto the release tag, so there is no source fix and no fix-pack-fix tag) on that project version ended in Failed
or Conflict, preceded by AUTO_FIX_URL (that fix on patcher.liferay.com):
  AUTO_FIX <tickets> <project version> <auto fix id>
or, when there is neither but a fix of another type (usually Patch: someone's own branch, named by its Committish and
Git Remote URL) on that project version ended in Failed or Conflict, preceded by FAILED_FIX_URL (that fix on
patcher.liferay.com) and FAILED_FIX_SOURCE <git remote url> <committish> (the branch patcher failed to build):
  FAILED_FIX <tickets> <project version> <failed fix id>
or, when no fix of those tickets exists on that project version at all (nothing to update: add one with --add):
  NO_FIX <tickets> <project version>
or, when none of these (on that project version):
  NO_CONFLICT there is no rebase conflict for <tickets> [on <version>][: fix <id> (...) is already Complete on <version>]

With --submit, updates the conflict fix on patcher.liferay.com the way its edit form's Update button does: it reads the
form, keeps every value it has (product, project version, fix name, workaround), sets Committish to the branch and Git
Remote URL to the fork, turns Auto Fix off, and posts it. --dry-run prints the form instead of posting it. Refuses
(exit 1) when the fix is neither in status Rebase Conflict nor a Failed or Conflict Auto Fix or Patch, or when the form
does not have the fields it expects.

With --add, creates a new fix the way the "Add Fix" form (fixes/create) does, for when no fix of those tickets exists
on that project version to update, or as a fresh fix beside a failed one: fix name the tickets, product and project
version looked up by the project version's name, Committish the branch, Git Remote URL the fork, Auto Fix off. Refuses
(exit 1) when a fix with exactly those tickets on that project version is Complete or still in progress (only Failed,
Conflict and Rebase Conflict fixes may sit beside the new one), when the project version is unknown, or when the form
does not have the fields it expects. Prints ADDED fix <id> when it can find the new fix.
--dry-run prints the form instead of posting it.

With --wait, polls the conflict fix (it keeps its fix id when it is updated; its type becomes Patch) every interval
(default 60 s) until patcher finishes with it: exit 0 when it is Complete, 1 when it ends in Conflict, Failed or
Rebase Conflict after leaving the status it had when --wait started, or when nothing has started by the timeout (default 7200 s), 2 when the session expires.
Prints one line per change: STATUS <fix id> <status> <type> <jenkins url>.

Reads the session cookies from Firefox (firefox_cookies.py) and scrapes the p_auth token. Exits with status 2 when
Firefox has no valid patcher.liferay.com session: sign in at LOGIN_URL in Firefox, wait ~15 seconds so Firefox saves
its session, and run again.
"""

import html
import json
import re
import sys
import time
from os.path import dirname

import requests

sys.path.insert(0, dirname(__file__))

from firefox_cookies import get_firefox_cookies

BASE_URL = 'https://patcher.liferay.com'
LOGIN_URL = BASE_URL + '/c/portal/login'
EXIT_LOGIN_REQUIRED = 2

NS = '_1_WAR_osbpatcherportlet_'

AUTO_FIX_FAILED = ('Conflict', 'Failed')
FIX_FAILED = AUTO_FIX_FAILED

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
		'jenkinsURL': jenkins_status_url(data.get('jenkinsResults')),
	}

def jenkins_status_url(jenkins_results):
	try:
		results = json.loads(jenkins_results or '[]')
		return results[-1]['statusURL'] if results else ''
	except (ValueError, KeyError, TypeError):
		return ''

def edit_form_fields(cookies, fix_id):
	"""The fields the fix's edit form posts, with their current values, and the form's action URL."""

	return form_fields(get_html(cookies, f'/group/guest/patching/-/osb_patcher/fixes/{fix_id}/edit'))

def form_fields(text):
	"""The fields the page's fix form posts, with their current values, and the form's action URL."""

	m = re.search(r'<form\b[^>]*\bid="' + NS + r'fm"[^>]*>(.*?)</form>', text, re.S)

	if m is None:
		return None, None

	form_tag = m.group(0)[:m.group(0).index('>') + 1]
	action = html.unescape(re.search(r'action="([^"]+)"', form_tag).group(1))
	body = m.group(1)
	fields = {}

	for tag in re.findall(r'<input\b[^>]*>', body):
		name = re.search(r'name="([^"]+)"', tag)
		value = re.search(r'value="([^"]*)"', tag)
		kind = re.search(r'type="([^"]+)"', tag)

		if name is None or (kind and kind.group(1) == 'checkbox' and not re.search(r'\bchecked\b', tag)):
			continue

		fields[name.group(1)] = html.unescape(value.group(1)) if value else ''

	for name, options in re.findall(r'<select\b[^>]*name="([^"]+)"[^>]*>(.*?)</select>', body, re.S):
		selected = re.search(r'<option\b(?=[^>]*\bselected\b)[^>]*value="([^"]*)"', options)
		fields[name] = html.unescape(selected.group(1)) if selected else ''

	for name, value in re.findall(r'<textarea\b[^>]*name="([^"]+)"[^>]*>(.*?)</textarea>', body, re.S):
		fields[name] = html.unescape(value).strip()

	return action, fields

def submit_fix(fix_id, committish, git_remote_url, dry_run):
	cookies, auth_token = get_session()
	fix = view_fix(cookies, auth_token, fix_id)

	print(describe(fix))

	if not is_conflict(fix):
		print(f"fix {fix_id} is a {fix['status']} {fix['type']} fix, neither Rebase Conflict nor a failed Auto Fix or Patch; not updating it", file=sys.stderr)
		sys.exit(1)

	action, fields = edit_form_fields(cookies, fix_id)

	expected = ['id', 'patcherProductVersionId', 'patcherProjectVersionId', 'patcherFixName', 'autoFix', 'committish', 'gitRemoteURL']
	missing = [name for name in expected if NS + name not in (fields or {})]

	if action is None or missing:
		print(f'the edit form of fix {fix_id} has changed (missing {missing or "the form"}); update it in the browser instead', file=sys.stderr)
		sys.exit(1)

	if fields[NS + 'id'] != str(fix_id) or ticket_set(fields[NS + 'patcherFixName']) != ticket_set(fix['content']) or \
			fields[NS + 'patcherProjectVersionId'] != fix['projectVersionId']:
		print(f'the edit form does not match fix {fix_id}: {fields}', file=sys.stderr)
		sys.exit(1)

	fields[NS + 'committish'] = committish
	fields[NS + 'gitRemoteURL'] = git_remote_url
	fields[NS + 'autoFix'] = 'false'
	fields.pop(NS + 'autoFixCheckbox', None)

	if dry_run:
		print(f'POST {action}')

		for name, value in fields.items():
			print(f'  {name[len(NS):] if name.startswith(NS) else name} = {value}')

		return

	r = requests.post(
		action, cookies=cookies, params={'p_auth': auth_token}, data=fields, allow_redirects=False)

	if r.status_code in (301, 302, 303):
		location = r.headers.get('location', '')

		if 'login' in location or 'authorize' in location:
			login_required('patcher.liferay.com asked to sign in again')

		print(f'SUBMITTED fix {fix_id}: Committish {committish}, Git Remote URL {git_remote_url}')
		return

	errors = [cell_text(e) for e in re.findall(r'<div class="alert alert-error"[^>]*>(.*?)</div>', r.text, re.S)]
	print(f'patcher.liferay.com did not accept the update ({r.status_code}): {"; ".join(errors) or "no error message"}', file=sys.stderr)
	sys.exit(1)

def project_versions(text):
	"""{project version name: (product version id, project version id)} from the data the create form embeds."""

	versions = {}

	for attributes in re.findall(r'modelAttributes:\{([^{}]*)\}', text):
		name = re.search(r'\bname:"([^"]*)"', attributes)
		project_id = re.search(r'\bpatcherProjectVersionId:(\d+)', attributes)
		product_id = re.search(r'\bpatcherProductVersionId:(\d+)', attributes)

		if name and project_id and product_id:
			versions[name.group(1)] = (product_id.group(1), project_id.group(1))

	return versions

def add_fix(tickets, project_version, committish, git_remote_url, dry_run):
	cookies, auth_token = get_session()

	existing = [
		fix for fix in search_fixes(cookies, tickets)
		if ticket_set(fix['content']) == set(tickets) and fix['projectVersion'] == project_version and fix['type'] != 'Excluded' and
			fix['status'] not in FIX_FAILED + ('Rebase Conflict',)]

	if existing:
		for fix in existing:
			print(describe(fix))

		print(f"a fix of {','.join(tickets)} on {project_version} is already Complete or in progress; not adding another", file=sys.stderr)
		sys.exit(1)

	text = get_html(cookies, '/group/guest/patching/-/osb_patcher/fixes/create', {NS + 'patcherProductVersionId': '0'})
	versions = project_versions(text)

	if project_version not in versions:
		print(f'patcher.liferay.com has no project version named {project_version}', file=sys.stderr)
		sys.exit(1)

	product_id, project_id = versions[project_version]
	action, fields = form_fields(text)
	expected = ['patcherProductVersionId', 'patcherProjectVersionId', 'patcherFixName', 'committish', 'gitRemoteURL']
	missing = [name for name in expected if NS + name not in (fields or {})]

	if action is None or missing:
		print(f'the create form has changed (missing {missing or "the form"}); add the fix in the browser instead', file=sys.stderr)
		sys.exit(1)

	fields[NS + 'patcherFixName'] = ','.join(tickets)
	fields[NS + 'patcherProductVersionId'] = product_id
	fields[NS + 'patcherProjectVersionId'] = project_id
	fields[NS + 'committish'] = committish
	fields[NS + 'gitRemoteURL'] = git_remote_url
	fields[NS + 'autoFix'] = 'false'
	fields.pop(NS + 'autoFixCheckbox', None)

	if dry_run:
		print(f'POST {action}')

		for name, value in fields.items():
			print(f'  {name[len(NS):] if name.startswith(NS) else name} = {value}')

		return

	r = requests.post(action, cookies=cookies, params={'p_auth': auth_token}, data=fields, allow_redirects=False)

	if r.status_code not in (301, 302, 303):
		errors = [cell_text(e) for e in re.findall(r'<div class="alert alert-error"[^>]*>(.*?)</div>', r.text, re.S)]
		print(f'patcher.liferay.com did not accept the new fix ({r.status_code}): {"; ".join(errors) or "no error message"}', file=sys.stderr)
		sys.exit(1)

	location = r.headers.get('location', '')

	if 'login' in location or 'authorize' in location:
		login_required('patcher.liferay.com asked to sign in again')

	added = [
		fix for fix in search_fixes(cookies, tickets)
		if ticket_set(fix['content']) == set(tickets) and fix['projectVersion'] == project_version]

	if added:
		fix = max(added, key=lambda fix: int(fix['id']))
		print(f"ADDED fix {fix['id']} ({fix_url(fix['id'])}): {','.join(tickets)} on {project_version}, Committish {committish}, Git Remote URL {git_remote_url}")
	else:
		print(f"ADDED a fix of {','.join(tickets)} on {project_version}, but the search does not list it yet; look for it on patcher.liferay.com")

def is_conflict(fix):
	return fix['status'] == 'Rebase Conflict' or (fix['type'] in ('Auto Fix', 'Patch') and fix['status'] in FIX_FAILED)

def wait_fix(fix_id, interval, timeout):
	started = False
	initial = None
	last = None
	elapsed = 0

	while True:
		cookies, auth_token = get_session()
		fix = view_fix(cookies, auth_token, fix_id)
		state = (fix['status'], fix['type'], fix['jenkinsURL'])

		if initial is None:
			initial = state

		if state != last:
			last = state
			print(f"STATUS {fix_id} {fix['status']} {fix['type']} {fix['jenkinsURL'] or '-'}", flush=True)

		if state != initial:
			started = True

		if fix['status'] == 'Complete':
			sys.exit(0)

		if started and fix['status'] in ('Conflict', 'Failed', 'Rebase Conflict'):
			sys.exit(1)

		if elapsed >= timeout:
			print(f'TIMEOUT after {elapsed} s: patcher has {"not finished" if started else "not started"} fix {fix_id}', flush=True)
			sys.exit(1)

		time.sleep(interval)
		elapsed += interval

def source_fix_ids(cookies, fix_id):
	"""The fixes listed on a fix's "View Fixes" page: for a Rebase fix, the fix it was rebased from."""

	text = get_html(cookies, f'/group/guest/patching/-/osb_patcher/fixes/{fix_id}/fixes', {'p_p_state': 'pop_up'})

	return [cells[1] for cells in table_rows(text) if len(cells) > 1 and cells[1].isdigit()]

def fix_url(fix_id):
	return f'{BASE_URL}/group/guest/patching/-/osb_patcher/fixes/{fix_id}'

def ticket_set(content):
	return frozenset(t.strip() for t in content.split(',') if t.strip())

def describe(fix):
	return f"{fix['id']}  {fix['projectVersion']:<22} {fix['status']:<16} {fix['type']:<10} v{fix['version']}  {fix['content']}"

def main():
	if len(sys.argv) < 2:
		print(__doc__, file=sys.stderr)
		sys.exit(1)

	if sys.argv[1] == '--submit':
		args = sys.argv[2:]
		dry_run = '--dry-run' in args
		args = [arg for arg in args if arg != '--dry-run']

		if len(args) != 3:
			print(__doc__, file=sys.stderr)
			sys.exit(1)

		submit_fix(*args, dry_run)
		return

	if sys.argv[1] == '--add':
		args = sys.argv[2:]
		dry_run = '--dry-run' in args
		args = [arg for arg in args if arg != '--dry-run']

		if len(args) != 4:
			print(__doc__, file=sys.stderr)
			sys.exit(1)

		add_fix(sorted(ticket_set(args[0].upper())), *args[1:], dry_run)
		return

	if sys.argv[1] == '--wait':
		if len(sys.argv) < 3:
			print(__doc__, file=sys.stderr)
			sys.exit(1)

		interval = int(sys.argv[3]) if len(sys.argv) > 3 else 60
		timeout = int(sys.argv[4]) if len(sys.argv) > 4 else 7200
		wait_fix(sys.argv[2], interval, timeout)
		return

	tickets = sorted(ticket_set(sys.argv[1].upper()))
	project_version = sys.argv[2] if len(sys.argv) > 2 else None

	cookies, auth_token = get_session()

	fixes = [fix for fix in search_fixes(cookies, tickets) if ticket_set(fix['content']) == set(tickets)]

	if not fixes:
		print(f'no fix on patcher.liferay.com has exactly {",".join(tickets)}')
		print(f'NO_FIX {",".join(tickets)} {project_version or "-"}')
		sys.exit(1)

	answers = []
	auto_fixes = []
	failed_fixes = []

	for fix in sorted(fixes, key=lambda fix: int(fix['id'])):
		print(describe(fix))

		if fix['type'] == 'Auto Fix' and fix['status'] in AUTO_FIX_FAILED and \
				(project_version is None or fix['projectVersion'] == project_version):
			auto_fixes.append(fix)

		if fix['type'] not in ('Auto Fix', 'Rebase') and fix['status'] in FIX_FAILED and \
				(project_version is None or fix['projectVersion'] == project_version):
			failed_fixes.append(fix)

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
		print(f'SOURCE_URL {fix_url(source_id)}')
		print(f'SOURCE_COMPARE https://github.com/liferay/liferay-portal-ee/compare/{base_tag}...fix-pack-fix-{source_id}')
		print(f'CONFLICT_URL {fix_url(conflict_id)}')
		print(f'SOURCE fix-pack-fix-{source_id} {base_tag} {conflict_id}')
	elif not answers and len(auto_fixes) == 1:
		fix = auto_fixes[0]
		print(f"AUTO_FIX_URL {fix_url(fix['id'])}")
		print(f"AUTO_FIX {','.join(tickets)} {fix['projectVersion']} {fix['id']}")
	elif not answers and auto_fixes:
		print('more than one failed Auto Fix matches; pick one:')

		for fix in auto_fixes:
			print(f"    auto fix {fix['id']} ({fix_url(fix['id'])}) on {fix['projectVersion']}: {fix['status']}")
	elif not answers and len(failed_fixes) == 1:
		fix = failed_fixes[0]
		action, fields = edit_form_fields(cookies, fix['id'])
		fields = fields or {}
		committish = fields.get(NS + 'committish', '')
		git_remote_url = fields.get(NS + 'gitRemoteURL', '')
		print(f"FAILED_FIX_URL {fix_url(fix['id'])}")

		if committish and git_remote_url:
			print(f'FAILED_FIX_SOURCE {git_remote_url} {committish}')
		else:
			print(f"FAILED_FIX_SOURCE - -   (fix {fix['id']} names no Committish or Git Remote URL; ask the user where its commits are)")

		print(f"FAILED_FIX {','.join(tickets)} {fix['projectVersion']} {fix['id']}")
	elif not answers and failed_fixes:
		print('more than one failed fix matches; pick one:')

		for fix in failed_fixes:
			print(f"    {fix['type'].lower()} fix {fix['id']} ({fix_url(fix['id'])}) on {fix['projectVersion']}: {fix['status']}")
	elif not answers and project_version and not any(fix['projectVersion'] == project_version for fix in fixes):
		print(f"NO_FIX {','.join(tickets)} {project_version}")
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
			print(f'    conflict fix {conflict_id} ({fix_url(conflict_id)}): fix-pack-fix-{source_id} on {base_tag} ({fix_url(source_id)})')

if __name__ == '__main__':
	main()
