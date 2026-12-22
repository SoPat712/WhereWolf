#!/usr/bin/env python3
"""Fast checks that need no Xcode: project paths, property lists, scripts and links between documents."""
import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
problems = []


def tracked(*patterns):
    out = subprocess.run(['git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard', *patterns], cwd=ROOT,
                         capture_output=True, text=True, check=True).stdout
    return [ROOT / name for name in out.split('\0') if name and (ROOT / name).exists()]


def check_property_lists():
    for path in tracked('*.plist', '*.entitlements', '*.xcprivacy'):
        # Xcode's preprocessor removes these lines before anything parses the file.
        text = re.sub(r'(?m)^#(if|endif|else).*$', '', path.read_text())
        try:
            plistlib.loads(text.encode())
        except Exception as error:
            problems.append(f'{path.relative_to(ROOT)}: {error}')
    for path in tracked('*.json', '*.storekit'):
        try:
            json.loads(path.read_text())
        except ValueError as error:
            problems.append(f'{path.relative_to(ROOT)}: {error}')


def check_scripts():
    for path in tracked('*.py'):
        try:
            compile(path.read_text(), str(path), 'exec')
        except SyntaxError as error:
            problems.append(f'{path.relative_to(ROOT)}: {error}')


def check_sources_belong_to_the_project():
    project = (ROOT / 'WhereWolf.xcodeproj/project.pbxproj').read_text()
    for path in tracked('*.swift', '*.m'):
        if not re.search(r'(?<![\w+-])' + re.escape(path.name) + r'(?![\w.])', project):
            problems.append(f'{path.relative_to(ROOT)} is not in WhereWolf.xcodeproj')


def check_no_file_is_built_twice():
    project = (ROOT / 'WhereWolf.xcodeproj/project.pbxproj').read_text()
    for files in re.findall(r'isa = PBX(?:Sources|Resources)BuildPhase;.*?files = \((.*?)\);', project, re.S):
        names = re.findall(r'/\* (.+?) in (?:Sources|Resources) \*/', files)
        for name in sorted({name for name in names if names.count(name) > 1}):
            problems.append(f'{name} is in one target of WhereWolf.xcodeproj twice')


def anchors(path):
    found = set()
    fenced = False
    for line in path.read_text().splitlines():
        if line.startswith('```'):
            fenced = not fenced
        match = None if fenced else re.match(r'#{1,6} +(.+)', line)
        if match:
            title = re.sub(r'\[([^\]]*)\]\([^)]*\)', r'\1', match[1]).strip().lower()
            found.add(re.sub(r'[^\w\- ]', '', title).replace(' ', '-'))
    return found


def check_document_links():
    for path in tracked('*.md'):
        text = re.sub(r'```.*?```', '', path.read_text(), flags=re.S)
        for target in re.findall(r'\]\(([^)\s]+)\)', text):
            if re.match(r'[a-z]+:|\{\{', target):
                continue
            name, _, anchor = target.partition('#')
            file = (path.parent / name).resolve() if name else path
            if not file.exists():
                problems.append(f'{path.relative_to(ROOT)} links to missing {target}')
            elif anchor and file.suffix == '.md' and anchor not in anchors(file):
                problems.append(f'{path.relative_to(ROOT)} links to missing heading {target}')


for check in (check_property_lists, check_scripts, check_sources_belong_to_the_project,
              check_no_file_is_built_twice, check_document_links):
    check()
print('\n'.join(problems) or 'Project checks passed.')
sys.exit(bool(problems))
