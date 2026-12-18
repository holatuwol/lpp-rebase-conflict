#!/usr/bin/env python3
"""Find the engineering tickets (LPD, LPS, ...) that hold the code of a customer ticket (LPE), from Jira.

Usage: jira_links.py <TICKET>

A customer ticket such as LPE-18953 is usually fixed under an engineering ticket such as LPD-107169, and only the
engineering ticket's key appears in commit messages. This reads the ticket on liferay.atlassian.net with the Jira session
from Firefox (firefox_cookies.py) and prints every linked issue, one per line:
  LINK <key> <link type> <status> <summary>
then, when the links point at engineering tickets (any project but LPE, LPP, LRP, and the LSV security reports and
BPR backport requests, which hold no code):
  CODE_TICKETS <key>[,<key>...]
or, when there are none:
  NO_CODE_TICKETS <TICKET>                 (exit 1)

Backports are tracked in BPR tickets linked to the engineering ticket, whose summaries name the ticket whose commits
were backported ("2023.q3 LPS-205549 | ..."). Sometimes that is another ticket than the engineering ticket, which then
has no commits of its own. So for each code ticket this also reads its links and prints, when its BPR tickets name
other tickets:
  BPR_TICKETS <code ticket> <key>[,<key>...]     (LPS/LPD/... keys from the BPR summaries, most named first)

Exits with 2 when Firefox has no valid liferay.atlassian.net session: sign in at https://liferay.atlassian.net in
Firefox, wait ~15 seconds so Firefox saves its session, and run again. Only reads from Jira.
"""

import json
import re
import sys
from os.path import dirname

import requests

sys.path.insert(0, dirname(__file__))

from firefox_cookies import get_firefox_cookies

BASE_URL = 'https://liferay.atlassian.net'
EXIT_LOGIN_REQUIRED = 2
CUSTOMER_PROJECTS = {'LPE', 'LPP', 'LRP'}
NON_CODE_PROJECTS = CUSTOMER_PROJECTS | {'BPR', 'LSV'}
KEY_PATTERN = re.compile(r'\b([A-Z][A-Z0-9]+-\d+)\b')

def login_required(message):
	print(f'{message}: sign in at {BASE_URL} in Firefox, wait ~15 seconds, then run this again', file=sys.stderr)
	sys.exit(EXIT_LOGIN_REQUIRED)

def get_issue(cookies, key, fields):
	r = requests.get(
		f'{BASE_URL}/rest/api/3/issue/{key}', cookies=cookies, params={'fields': fields},
		headers={'Accept': 'application/json'}, allow_redirects=False)

	if r.status_code in (401, 403) or 300 <= r.status_code < 400:
		login_required(f'Jira returned {r.status_code}, the Firefox session has expired')

	return r

def get_bpr_tickets(cookies, code_ticket):
	"""Returns the ticket keys, other than code_ticket and non-code projects, that the summaries of code_ticket's
	linked BPR tickets name, most named first."""

	r = get_issue(cookies, code_ticket, 'issuelinks')

	if r.status_code != 200:
		return []

	counts = {}

	for link in json.loads(r.text)['fields'].get('issuelinks', []):
		for direction in ('outwardIssue', 'inwardIssue'):
			issue = link.get(direction)

			if issue is None or not issue['key'].startswith('BPR-'):
				continue

			for key in KEY_PATTERN.findall(issue.get('fields', {}).get('summary', '')):
				if key != code_ticket and key.split('-')[0] not in NON_CODE_PROJECTS:
					counts[key] = counts.get(key, 0) + 1

	return sorted(counts, key=lambda key: -counts[key])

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

			if key.split('-')[0] not in NON_CODE_PROJECTS and key not in code_tickets:
				code_tickets.append(key)

	if code_tickets:
		print(f"CODE_TICKETS {','.join(code_tickets)}")

		for code_ticket in code_tickets:
			bpr_tickets = get_bpr_tickets(cookies, code_ticket)

			if bpr_tickets:
				print(f"BPR_TICKETS {code_ticket} {','.join(bpr_tickets)}")
	else:
		print(f'NO_CODE_TICKETS {ticket}')
		sys.exit(1)

if __name__ == '__main__':
	main()
