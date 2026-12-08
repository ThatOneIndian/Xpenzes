#!/usr/bin/env python3
"""Writes shared/i18n/review.csv from strings.json for a native-speaker review (specs/localization.md).

    python3 shared/i18n/export_review.py

Columns: English, Japanese, Simplified Chinese, Traditional Chinese (Taiwan), Where, Reviewer notes.
"Where" says which app shows the string. {1}, {2} are filled in by the app (names, amounts, counts)
and must stay in the translation. Saved with a BOM so Excel and Numbers open it as UTF-8.
"""
import csv
import glob
import json
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))


def ios_keys():
    res = os.path.join(ROOT, 'ios', 'Xpenzes', 'Resources')
    catalog = json.load(open(os.path.join(res, 'Localizable.xcstrings')))
    plist = json.load(open(os.path.join(res, 'InfoPlist.xcstrings')))  # camera / photos prompts
    keys = {s['localizations']['en']['stringUnit']['value'] for s in plist['strings'].values() if 'en' in s.get('localizations', {})}
    for key in catalog['strings']:
        n = [0]
        def number(_):
            n[0] += 1
            return '{%d}' % n[0]
        keys.add(re.sub(r'%(?:\d\$)?(?:@|lld|d)', number, key).replace('%%', '%'))
    return keys


def android_keys():
    names = set()
    for path in glob.glob(os.path.join(ROOT, 'android', 'app', 'src', 'main', 'res', 'values', 'strings.xml')):
        names.update(re.findall(r'<(?:string|plurals) name="([a-z0-9_]+)"', open(path).read()))
    import sys
    sys.path.insert(0, os.path.join(ROOT, 'android', 'scripts'))
    from gen_strings import names_map, load_shared
    return {key for name, key in names_map(load_shared()).items() if name in names}


def main():
    data = {k: v for k, v in json.load(open(os.path.join(HERE, 'strings.json'))).items() if not k.startswith('_')}
    ios, android = ios_keys(), android_keys()
    path = os.path.join(HERE, 'review.csv')
    with open(path, 'w', newline='', encoding='utf-8-sig') as f:
        out = csv.writer(f)
        out.writerow(['English', 'Japanese', 'Simplified Chinese', 'Traditional Chinese (Taiwan)', 'Where', 'Reviewer notes'])
        for key in sorted(data, key=lambda k: (k.lower(), k)):
            where = ' + '.join(p for p, keys in (('iOS', ios), ('Android', android)) if key in keys) or 'unused'
            out.writerow([key, *data[key], where, ''])
    print(f'{len(data)} rows -> {os.path.relpath(path, ROOT)}')


if __name__ == '__main__':
    main()
