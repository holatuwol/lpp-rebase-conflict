#!/usr/bin/env python3
"""Find the engineering tickets (LPD, LPS, ...) that hold the code of a customer ticket (LPE), from Jira.

Usage: jira_links.py <TICKET>

A customer ticket such as LPE-18953 is usually fixed under an engineering ticket such as LPD-107169, and only the
engineering ticket's key appears in commit messages. This reads the ticket on liferay.atlassian.net with the Jira session
from Firefox (firefox_cookies.py) and prints every linked issue, one per line:
  LINK <key> <link type> <status> <summary>
then, when the links point at engineering tickets (any project but LPE):
  CODE_TICKETS <key>[,<key>...]
or, when there are none:
  NO_CODE_TICKETS <TICKET>                 (exit 1)

Exits with 2 when Firefox has no valid liferay.atlassian.net session: sign in at https://liferay.atlassian.net in
Firefox, wait ~15 seconds so Firefox saves its session, and run again. Only reads from Jira.
"""

import json
import sys
from os.path import dirname

import requests

sys.path.insert(0, dirname(__file__))

from firefox_cookies import get_firefox_cookies

BASE_URL = 'https://liferay.atlassian.net'
EXIT_LOGIN_REQUIRED = 2
CUSTOMER_PROJECTS = {'LPE', 'LPP', 'LRP'}

def login_required(message):
	print(f'{message}: sign in at {BASE_URL} in Firefox, wait ~15 seconds, then run this again', file=sys.stderr)
	sys.exit(EXIT_LOGIN_REQUIRED)

def main():
	if len(sys.argv) != 2:
		print(__doc__, file=sys.stderr)
		sys.exit(1)

	ticket = sys.argv[1].upper()

	cookies = get_firefox_cookies('liferay.atlassian.net', ['tenant.session.token'])

	if cookies is None:
		login_required('no Firefox profile has a liferay.atlassian.net session cookie')

	r = requests.get(
		f'{BASE_URL}/rest/api/3/issue/{ticket}', cookies=cookies, params={'fields': 'summary,status,issuelinks'},
		headers={'Accept': 'application/json'}, allow_redirects=False)

	if r.status_code in (401, 403) or 300 <= r.status_code < 400:
		login_required(f'Jira returned {r.status_code}, the Firefox session has expired')

	if r.status_code == 404:
		print(f'{ticket} does not exist in Jira, or this session cannot see it', file=sys.stderr)
		sys.exit(1)

	r.raise_for_status()

	fields = json.loads(r.text)['fields']

	print(f"{ticket} {fields['status']['name']}: {fields['summary']}")

	code_tickets = []

	for link in fields.get('issuelinks', []):
		for direction in ('outwardIssue', 'inwardIssue'):
			issue = link.get(direction)

			if issue is None:
				continue

			key = issue['key']
			link_type = link['type']['outward' if direction == 'outwardIssue' else 'inward']
			issue_fields = issue.get('fields', {})

			print(f"LINK {key} [{link_type}] {issue_fields.get('status', {}).get('name', '?')}: {issue_fields.get('summary', '')}")

			if key.split('-')[0] not in CUSTOMER_PROJECTS and key not in code_tickets:
				code_tickets.append(key)

	if code_tickets:
		print(f"CODE_TICKETS {','.join(code_tickets)}")
	else:
		print(f'NO_CODE_TICKETS {ticket}')
		sys.exit(1)

if __name__ == '__main__':
	main()
