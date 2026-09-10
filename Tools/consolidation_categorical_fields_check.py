#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Typed categorical fields and packed masks; no product or renderer adoption claim."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
os.environ['PYTHONDONTWRITEBYTECODE'] = '1'
sys.dont_write_bytecode = True
from consolidation_coordinates_check import command

ROOT = Path(__file__).resolve().parents[1]
BASE = '76c2576f2e20e84cde295840259ebfdd3ae82205'
RECORD = 'Governance/CONSOLIDATION_CATEGORICAL_FIELDS.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
NEW = {'Sources/VoxeliaImaging/CategoricalLabelVolume.swift', 'Sources/VoxeliaImaging/BinaryVoxelMask.swift', 'Sources/VoxeliaImaging/CategoricalVolumeSampling.swift', 'Tests/VoxeliaCoreFoundationTests/CategoricalImagingTests.swift'}
ALIGNMENT = {'Sources/VoxeliaImaging/ImagingRefusalRegistry.swift', 'Tests/VoxeliaCoreFoundationTests/ScalarVolumeExclusionSentinelTests.swift', 'Tests/VoxeliaCoreFoundationTests/PH09ConsolidatedAcceptanceTests.swift', 'Sources/VoxeliaImaging/ImagingContractError.swift', 'Tests/VoxeliaCoreFoundationTests/PH02RefusalRegistryTests.swift', 'Tests/VoxeliaCoreFoundationTests/PA04InteractionTransactionTests.swift', 'Tests/VoxeliaCoreFoundationTests/ScalarVolumeSupportExclusionTests.swift'}
SWIFT = NEW | ALIGNMENT
ALLOWED = SWIFT | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/consolidation_categorical_fields_check.py', 'Tools/Tests/test_consolidation_categorical_fields_check.py'}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside categorical foundation inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == SWIFT
    valid = valid and record.get('packedMasks') is True and record.get('completeGeometryBinding') is True
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged',
        'shaderChanged', 'rendererAdded', 'inputProfileExpanded', 'activeSegmentationMade', 'acceptanceClaim', 'releaseClaim'])
    return [] if valid else ['categorical scope or qualification claim differs']


def compact(source):
    return re.sub(r'\s+', '', re.sub(r'(?m)//[^\n]*', '', source))


def source_errors(sources):
    label = compact(sources['CategoricalLabelVolume.swift'])
    mask = compact(sources['BinaryVoxelMask.swift'])
    sample = compact(sources['CategoricalVolumeSampling.swift'])
    required = [
        ('layout.componentCount==1,layout.components[0].interpretation==.label,!layout.encoding.isSigned', label),
        ('geometry.dimensions==layout.dimensions', label), ('storage.count==layout.byteCount', label),
        ('field.append(sourceIdentity.digest)', label), ('counts.count<maximumDistinctLabels', label),
        ('guardgeometry==other.geometryelse', mask), ('count/8+(count.isMultiple(of:8)?0:1)', mask),
        ('packedBits.byte(at:expected-1)&~finalMask==0', mask), ('bytes[bytes.count-1]&=Self.finalByteMask', mask),
        ('trySelf.requireBudget(storage.count,budget:budget)', mask), ('Task.checkCancellation()', mask),
        ('VoxelCoordinateProjection(geometry:', sample), ('index.x>=-0.5,index.x<Double(size.x)-0.5', sample),
        ('index.y>=-0.5,index.y<Double(size.y)-0.5', sample), ('index.z>=-0.5,index.z<Double(size.z)-0.5', sample),
        ('max(0,index.x).rounded(.toNearestOrAwayFromZero)', sample),
        ('MemoryLayout<UInt32?>.stride', sample), ('encoder.append(value!=nil)', sample),
        ('request.grid.pixelCount<=maximumSampleCount', sample), ('bytes<=budget.maximumBytes', sample),
    ]
    errors = ['categorical invariant missing: ' + token for token, source in required if token not in source]
    if mask.count('trySelf.requireBudget(storage.count,budget:budget)') != 2:
        errors.append('both binary combination and inversion require output admission')
    for token in ['importVoxeliaMedical', 'importDICOMAdapter', 'importOneRender', 'Float(', 'LinearCalibration',
                  'fatalError(', 'preconditionFailure(', 'try!', '@unchecked']:
        if token in label + mask + sample: errors.append('prohibited categorical dependency or scalar conversion: ' + token)
    return errors


def aligned_predecessor(path, source):
    if path.endswith('ImagingContractError.swift'):
        return source.replace('    case samplingWorkOverflow\n', '    case samplingWorkOverflow\n'
            '    case invalidCategoricalLayout\n    case invalidBinaryMaskPadding\n'
            '    case maskGeometryMismatch\n    case categoricalSelectionLimitExceeded\n')
    if path.endswith('ImagingRefusalRegistry.swift'):
        rows = ''.join('        row("%03d", .safety, "%s"),\n' % (41+i, name) for i, name in enumerate([
            'invalidCategoricalLayout', 'invalidBinaryMaskPadding', 'maskGeometryMismatch', 'categoricalSelectionLimitExceeded']))
        cases = ''.join('        case .%s: all[%d]\n' % (name, 40+i) for i, name in enumerate([
            'invalidCategoricalLayout', 'invalidBinaryMaskPadding', 'maskGeometryMismatch', 'categoricalSelectionLimitExceeded']))
        return source.replace('        row("040", .safety, "samplingBudgetExceeded"),\n',
            '        row("040", .safety, "samplingBudgetExceeded"),\n' + rows).replace(
            '        case .samplingBudgetExceeded: all[39]\n', '        case .samplingBudgetExceeded: all[39]\n' + cases)
    if path.endswith('PH02RefusalRegistryTests.swift'):
        return source.replace('"VOX-IMG-036", "VOX-IMG-037", "VOX-IMG-038", "VOX-IMG-039", "VOX-IMG-040",',
            '"VOX-IMG-036", "VOX-IMG-037", "VOX-IMG-038", "VOX-IMG-039", "VOX-IMG-040",\n'
            '        "VOX-IMG-041", "VOX-IMG-042", "VOX-IMG-043", "VOX-IMG-044",').replace(
            '      .samplingBudgetExceeded(field: .outputBytes, required: 1, maximum: 0),',
            '      .samplingBudgetExceeded(field: .outputBytes, required: 1, maximum: 0),\n'
            '      .invalidCategoricalLayout, .invalidBinaryMaskPadding, .maskGeometryMismatch, .categoricalSelectionLimitExceeded,'
            ).replace('count == 40', 'count == 44')
    replacements = {
        'PA04InteractionTransactionTests.swift': [('allRows.count == 211', 'allRows.count == 215')],
        'PH09ConsolidatedAcceptanceTests.swift': [('rows.count == 198', 'rows.count == 202')],
        'ScalarVolumeExclusionSentinelTests.swift': [('all.count == 40', 'all.count == 44')],
        'ScalarVolumeSupportExclusionTests.swift': [('registry.count == 40', 'registry.count == 44'),
            ('registry.last?.code == "VOX-IMG-040"', 'registry.last?.code == "VOX-IMG-044"')],
    }
    for before, after in replacements[Path(path).name]: source = source.replace(before, after)
    return source


def alignment_errors(path, before, after):
    return [] if after == aligned_predecessor(path, before) else [
        "historical source/witness differs beyond four-refusal alignment: " + path]


def evaluate(root, replay=False):
    def git(*args):
        result = command(root, 'git', *args)
        if result.returncode: raise ValueError('Git input unavailable')
        return result.stdout
    git('merge-base', '--is-ancestor', BASE, 'HEAD')
    errors = inventory_errors(git('diff', '--name-only', BASE, '--').splitlines()
                              + git('ls-files', '--others', '--exclude-standard').splitlines())
    if any(not (root / p).is_file() or (root / p).is_symlink() for p in ALLOWED):
        errors.append('required regular file missing')
    record = json.loads((root / RECORD).read_text())
    errors += record_errors(record)
    for path in SWIFT:
        if hashlib.sha256((root / path).read_bytes()).hexdigest() != record.get('sourceSHA256', {}).get(path):
            errors.append('reviewed categorical source digest differs: ' + path)
    sources = {Path(p).name: (root / p).read_text() for p in NEW if p.startswith('Sources/')}
    errors += source_errors(sources)
    for path in ALIGNMENT:
        errors += alignment_errors(path, git('show', BASE + ':' + path), (root / path).read_text())
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
            dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C32-categorical-fields-and-masks':
        errors.append('conceptual reuse history or new entry differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_volume_clipping_check', 'consolidation_categorical_fields_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-categorical-predecessor-', dir='/tmp') as directory:
            clone = Path(directory) / 'source'
            if command(root, 'git', 'clone', '--quiet', '--no-local', '--no-checkout', str(root), str(clone)).returncode:
                return errors + ['reference clone failed']
            if command(clone, 'git', 'checkout', '--quiet', '--detach', BASE).returncode:
                return errors + ['reference checkout failed']
            for script in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
                result = command(clone, 'bash', script)
                print(json.dumps({'reference': BASE, 'gate': script, 'exitCode': result.returncode}), flush=True)
                if result.returncode:
                    print(result.stdout, result.stderr)
                    errors.append('reference check failed: ' + script)
    return errors


if __name__ == '__main__':
    if sys.argv[1:] not in (['lint'], ['conformance']): sys.exit(2)
    try: errors = evaluate(ROOT, replay=sys.argv[1] == 'conformance')
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(json.dumps({'status': 'failed', 'reason': str(error)})); sys.exit(2)
    print(json.dumps({'gate': 'core-categorical-fields', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
