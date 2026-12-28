#!/usr/bin/env python3
"""Writes Xpenzes/Resources/Localizable.xcstrings from shared/i18n/strings.json.

The keys are the ones the Swift compiler extracts (SwiftUI literals, String(localized:)), read from
the .stringsdata files of the last build. Build first:

    cd ios
    xcodebuild build -project Xpenzes.xcodeproj -scheme Xpenzes -destination "$DEST" -derivedDataPath build
    python3 scripts/gen_strings.py          # write the catalog
    python3 scripts/gen_strings.py --check  # fail if a key has no translation (CI / feature-tester)

specs/localization.md. Keys without letters ("%@ %@", "💸") are left out: nothing to translate.
"""
import glob
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SHARED = os.path.join(ROOT, '..', 'shared', 'i18n', 'strings.json')
CATALOG = os.path.join(ROOT, 'Xpenzes', 'Resources', 'Localizable.xcstrings')
INFOPLIST = os.path.join(ROOT, 'Xpenzes', 'Resources', 'InfoPlist.xcstrings')
# The app and the widget extension share one catalog.
STRINGSDATA = [os.path.join(ROOT, 'build', 'Build', 'Intermediates.noindex', 'Xpenzes.build',
                            'Debug-iphonesimulator', f'{target}.build', 'Objects-normal', '*', '*.stringsdata')
               for target in ('Xpenzes', 'XpenzesWidget')]
LANGS = ['ja', 'zh-Hans', 'zh-Hant']
SPEC = re.compile(r'%%|%(?:\d+\$)?(@|lld|ld|d)')

# English plural forms (CJK has none). Key: iOS key.
PLURALS = {
    'across %lld groups': {'one': 'across %lld group', 'other': 'across %lld groups'},
    '%lld days left': {'one': '%lld day left', 'other': '%lld days left'},
    '%lld comments': {'one': '%lld comment', 'other': '%lld comments'},
    '%lld unread messages': {'one': '%lld unread message', 'other': '%lld unread messages'},
}

# Permission prompts (Info.plist). Same translations file, keyed by the English text.
INFOPLIST_KEYS = {
    'NSCameraUsageDescription': 'Allow Xpenzes to access your camera to scan receipts and take photos for group chats.',
    'NSPhotoLibraryUsageDescription': 'The app accesses your photos to let you select receipts to scan and photos to send.',
}


def has_words(key):
    return re.search('[A-Za-z]{2,}', SPEC.sub('', key)) is not None


def canonical(key):
    """'Resend in %llds' -> 'Resend in {1}s', and the specifier of each argument."""
    kinds = []

    def rep(m):
        if m.group(0) == '%%':
            return '%'
        kinds.append(m.group(1))
        return '{%d}' % len(kinds)
    return SPEC.sub(rep, key), kinds


def to_ios(text, kinds):
    """'{1}さん' -> '%@さん' (one argument) or '%1$@' (several). Literal % becomes %%."""
    text = text.replace('%', '%%')
    if len(kinds) == 1:
        return text.replace('{1}', '%' + kinds[0])
    for i, kind in enumerate(kinds, 1):
        text = text.replace('{%d}' % i, '%%%d$%s' % (i, kind))
    return text


def extracted_keys():
    found = [glob.glob(pattern) for pattern in STRINGSDATA]
    files = sum(found, [])
    if not all(found):
        sys.exit('No .stringsdata found. Build the app first (see the top of this file).')
    keys = set()
    for path in files:
        data = json.load(open(path))
        for entries in data.get('tables', {}).values():
            keys.update(e['key'] for e in entries)
    keys.update(PLURALS)  # looked up by key in Swift (L10n), so not extracted
    return sorted(k for k in keys if has_words(k))


def unit(value):
    return {'stringUnit': {'state': 'translated', 'value': value}}


def main():
    check = '--check' in sys.argv
    shared = {k: v for k, v in json.load(open(SHARED)).items() if not k.startswith('_')}
    strings, missing = {}, []
    for key in extracted_keys():
        canon, kinds = canonical(key)
        if canon not in shared:
            missing.append(canon)
            continue
        locs = {}
        for lang, text in zip(LANGS, shared[canon]):
            if sorted(re.findall(r'\{\d\}', text)) != sorted(re.findall(r'\{\d\}', canon)):
                missing.append(f'{canon} [{lang}: placeholders differ]')
            locs[lang] = unit(to_ios(text, kinds))
        if key in PLURALS:
            locs['en'] = {'variations': {'plural': {f: unit(v) for f, v in PLURALS[key].items()}}}
        strings[key] = {'extractionState': 'manual', 'localizations': locs}

    if missing:
        print('Missing in shared/i18n/strings.json:\n  ' + '\n  '.join(missing))
        sys.exit(1)

    catalog = {'sourceLanguage': 'en', 'strings': strings, 'version': '1.0'}
    plist = {'sourceLanguage': 'en', 'version': '1.0', 'strings': {
        key: {'extractionState': 'manual', 'localizations': {
            'en': unit(english), **{lang: unit(t) for lang, t in zip(LANGS, shared[english])}}}
        for key, english in INFOPLIST_KEYS.items()}}

    outputs = {CATALOG: catalog, INFOPLIST: plist}
    stale = []
    for path, content in outputs.items():
        text = json.dumps(content, ensure_ascii=False, indent=2, sort_keys=True) + '\n'
        current = open(path).read() if os.path.exists(path) else None
        if current != text:
            stale.append(os.path.relpath(path, ROOT))
            if not check:
                open(path, 'w').write(text)
    if check and stale:
        sys.exit('Out of date (run scripts/gen_strings.py): ' + ', '.join(stale))
    print(f'{len(strings)} strings, {len(LANGS)} languages' + (' — up to date' if check else ''))


main()
