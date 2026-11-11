#!/usr/bin/env python3
"""Install the Finder Quick Action for this checkout into the current account."""
import plistlib
from pathlib import Path
import shlex
import uuid

root = Path(__file__).resolve().parent
workflow = Path.home() / 'Library/Services/Add to Threshold Examples.workflow'
contents = workflow / 'Contents'
contents.mkdir(parents=True, exist_ok=True)
command = '/usr/bin/python3 ' + shlex.quote(str(root / 'add-example-scenes.py')) + ' "$@"'
action = {
    'AMActionVersion': '2.0.3',
    'AMApplication': ['Automator'],
    'AMParameterProperties': {'COMMAND_STRING': {}, 'inputMethod': {}, 'shell': {}},
    'ActionBundlePath': '/System/Library/Automator/Run Shell Script.action',
    'ActionName': 'Run Shell Script',
    'ActionParameters': {'COMMAND_STRING': command, 'inputMethod': 1, 'shell': '/bin/bash'},
    'BundleIdentifier': 'com.apple.RunShellScript',
    'CFBundleVersion': '2.0.3',
    'CanShowSelectedItemsWhenRun': False,
    'CanShowWhenRun': True,
    'Category': ['AMCategoryUtilities'],
    'Class Name': 'RunShellScriptAction',
    'InputUUID': str(uuid.uuid4()).upper(),
    'OutputUUID': str(uuid.uuid4()).upper(),
    'UUID': str(uuid.uuid4()).upper(),
    'isViewVisible': True,
}
document = {'AMApplicationBuild': '523', 'AMApplicationVersion': '2.10',
            'AMDocumentVersion': '2', 'actions': [{'action': action, 'isViewVisible': True}],
            'connectors': {}, 'workflowMetaData': {
                'serviceApplicationBundleID': 'com.apple.finder',
                'serviceApplicationPath': '/System/Library/CoreServices/Finder.app',
                'serviceInputTypeIdentifier': 'com.apple.Automator.fileSystemObject',
                'serviceOutputTypeIdentifier': 'com.apple.Automator.nothing',
                'serviceProcessesInput': True, 'workflowTypeIdentifier': 'com.apple.Automator.servicesMenu'}}
with (contents / 'document.wflow').open('wb') as f:
    plistlib.dump(document, f)
with (contents / 'Info.plist').open('wb') as f:
    plistlib.dump({'NSServices': [{'NSMenuItem': {'default': 'Add to Threshold Examples'},
                                   'NSMessage': 'runWorkflowAsService',
                                   'NSSendFileTypes': ['public.item'],
                                   'NSRequiredContext': {'NSApplicationIdentifier': 'com.apple.finder'}}]}, f)
print(f'Installed {workflow}')
