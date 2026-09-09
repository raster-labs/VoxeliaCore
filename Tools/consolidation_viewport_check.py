#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Generic viewport successor; preserve the existing numerical and renderer authorities."""
from __future__ import annotations

import json
import re
import subprocess
from pathlib import Path

ENTRY = '1733b938f62b6bd8e676900f8677483b1d47ca44'
ROOT = Path(__file__).resolve().parents[1]
POINT = 'Sources/VoxeliaSpatial/FinitePoint2D.swift'
VIEWPORT = 'Sources/VoxeliaImaging/ScalarPlaneViewport.swift'
TEST = 'Tests/VoxeliaCoreFoundationTests/ScalarPlaneViewportTests.swift'
RECORD = 'Governance/CONSOLIDATION_PLANE_VIEWPORT.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
ADDITIONS = {POINT, VIEWPORT, TEST, RECORD,
             'Tools/consolidation_viewport_check.py', 'Tools/Tests/test_consolidation_viewport_check.py'}


def source_errors(point: str, viewport: str) -> list[str]:
    errors = []
    for path, source, imports in [(POINT, point, set()), (VIEWPORT, viewport, {'VoxeliaCore', 'VoxeliaSpatial'})]:
        code = re.sub(r'(?m)//[^\n]*', '', source)
        found = set(re.findall(r'(?m)^\s*import\s+(\w+)', code))
        if found != imports:
            errors.append('generic viewport dependency differs: ' + path)
        for token in ['DICOM', 'Hounsfield', 'WindowLevel', 'Patient', 'Medical', 'CGImage', 'Metal',
                      'makeBuffer', 'Task', 'Unsafe', 'sin(', 'cos(']:
            if token in code:
                errors.append('non-geometric responsibility: ' + token)
        if '#if !arch(arm64)' not in source or '// SPDX-License-Identifier: MIT' not in source:
            errors.append('platform/license contract missing: ' + path)
    for token in ['canonicalFinite(x, field: .pointX)', 'canonicalFinite(y, field: .pointY)']:
        if token not in point:
            errors.append('finite point admission missing: ' + token)
    for token in ['ScalarSamplingGrid(frame: frame', 'zAxis: reference.frame.zAxis',
                  'magnification.isFinite', 'magnification > 0', 'Double(exactly: columns)',
                  'Double(exactly: rows)', 'physicalWidth.isFinite', 'physicalHeight.isFinite',
                  'pixelsPerUnit.isFinite', '(1 / pixelsPerUnit).isFinite',
                  'encoder.append(referenceGrid.contentIdentity)', 'encoder.append(grid.contentIdentity)',
                  'encoder.append(magnification)', 'encoder.append(translation.x)', 'encoder.append(translation.y)',
                  'encoder.append(quarterTurn.rawValue)', 'encoder.append(UInt8(reflectColumns ? 1 : 0))',
                  'encoder.append(UInt8(reflectRows ? 1 : 0))']:
        if token not in viewport:
            errors.append('viewport admission/identity contract missing: ' + token)
    return errors


def preserved_errors(before: dict[str, bytes], current: dict[str, bytes]) -> list[str]:
    return ['preserved source/reference changed: ' + path for path, payload in before.items()
            if current.get(path) != payload]


def record_errors(record: dict) -> list[str]:
    if record.get('entryCoreRevision') != ENTRY or any(record.get(key) is not False for key in [
            'sourceCopiedFromLegacy', 'qualificationClaim', 'liveProductAdoptionClaim', 'legacyDecommissioningClaim']):
        return ['viewport successor scope differs']
    return []


def evaluate(root: Path) -> list[str]:
    def git(*args: str) -> bytes:
        return subprocess.check_output(['git', *args], cwd=root)
    errors = source_errors((root / POINT).read_text(), (root / VIEWPORT).read_text())
    errors.extend(record_errors(json.loads((root / RECORD).read_text())))
    paths = git('ls-tree', '-r', '--name-only', ENTRY, 'Sources', 'Tests', 'Governance', 'Package.swift',
                'Tools/consolidation_context_check.py', 'Tools/Tests/test_consolidation_context_check.py').decode().splitlines()
    before = {p: git('show', ENTRY + ':' + p) for p in paths if p != LEDGER}
    current = {p: (root / p).read_bytes() for p in before if (root / p).is_file()}
    errors.extend(preserved_errors(before, current))
    old_ledger = json.loads(git('show', ENTRY + ':' + LEDGER))
    new_ledger = json.loads((root / LEDGER).read_text())
    items = new_ledger.pop('items', [])
    old_items = old_ledger.pop('items')
    if new_ledger != old_ledger or items[:len(old_items)] != old_items or len(items) != len(old_items) + 1:
        errors.append('conceptual reuse history is not one append-only item')
    elif items[-1].get('id') != 'C07-C14-viewport' or items[-1].get('sourceCommit') != 'acc1296bcfb5f5764eaada1efd9268a36b0a8a07':
        errors.append('viewport conceptual reuse source differs')
    return errors
