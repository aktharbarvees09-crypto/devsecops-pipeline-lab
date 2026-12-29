"""Deliberately insecure code for the SonarQube test.

tests/sonar_gate_test.sh copies this file into a scratch copy of app/ and expects the quality
gate to fail. The real app never imports it, and the normal scan excludes this folder.
"""

import tempfile

import requests


def fetch_report(url):
    # Turns off TLS certificate checks: open to man-in-the-middle attacks (SonarQube rule S4830)
    return requests.get(url, verify=False, timeout=10).text


def scratch_file_name():
    # Predictable temporary file name: another user can create it first (SonarQube rule S5445)
    return tempfile.mktemp()
