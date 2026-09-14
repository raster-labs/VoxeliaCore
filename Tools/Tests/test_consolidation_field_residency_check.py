#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import subprocess
import sys
import unittest
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'Tools'))
import consolidation_field_residency_check as gate


class FieldResidencyBoundaryTests(unittest.TestCase):
    def setUp(self):
        self.sources = {p: (ROOT / p).read_text() for p in [gate.OWNER, gate.EXECUTOR, gate.UPLOAD, gate.HANDLE]}

    def test_no_parallel_owner_domain_or_payload_escape(self):
        self.assertEqual(gate.source_errors(self.sources), [])
        for path, text in [(gate.OWNER, 'public actor AnotherOwner {}'),
                           (gate.EXECUTOR, 'device.makeCommandQueue()'),
                           (gate.UPLOAD, 'import DICOMAdapter'),
                           (gate.HANDLE, 'public var buffer: MTLBuffer'),
                           (gate.EXECUTOR, 'ReferenceScalarPlaneRenderer.render()')]:
            sources = dict(self.sources)
            sources[path] += '\n' + text
            self.assertTrue(gate.source_errors(sources), text)

    def test_source_binding_upload_and_frame_admission_cannot_be_dropped(self):
        for path, token in [(gate.UPLOAD, 'encoder.append(field.fieldIdentity)'),
                            (gate.UPLOAD, 'encoder.append(UInt64(component))'),
                            (gate.UPLOAD, 'encoder.append(pipeline.contentIdentity)'),
                            (gate.UPLOAD, 'volume.storedValueExclusion.excludes(stored)'),
                            (gate.UPLOAD, 'MetalWideScalarConversion.requireExact(value, converted: converted)'),
                            (gate.EXECUTOR, 'expectedSourceIdentity: plan.source.identity'),
                            (gate.EXECUTOR, 'if resident == nil { try unsafe plan.source.fill(source) }'),
                            (gate.EXECUTOR, 'plan.lengths.dropFirst(includingSource ? 0 : 1)'),
                            (gate.OWNER, 'source.validateValues()')]:
            sources = dict(self.sources)
            sources[path] = sources[path].replace(token, 'removed')
            self.assertTrue(gate.source_errors(sources), token)

    def test_release_scope_and_complete_batch_receipts_are_required(self):
        for path, token in [(gate.OWNER, 'let shouldRelease = try finishResourceUse('),
                            (gate.OWNER, 'physicalLifetime.liveAllocationCount == retainedBufferCount'),
                            (gate.OWNER, 'try await ledger.release(releasing.permit)'),
                            (gate.OWNER, 'captured.append((slot, transition.observation))'),
                            (gate.OWNER, 'return captured'),
                            (gate.OWNER, 'defer { isEvictingAll = false }'),
                            (gate.EXECUTOR, 'private func executeBorrowedScalarPlane('),
                            (gate.EXECUTOR, 'try? await residency.release(use)')]:
            sources = dict(self.sources)
            sources[path] = sources[path].replace(token, 'removed')
            self.assertTrue(gate.source_errors(sources), token)
        sources = dict(self.sources)
        sources[gate.OWNER] = sources[gate.OWNER].replace('let shouldRelease = try finishResourceUse(',
            'var current = entries[handle.slot]\n    let shouldRelease = try finishResourceUse(')
        self.assertIn('async release retains a resource entry', gate.source_errors(sources))

    def test_existing_volume_conversion_is_preserved_exactly(self):
        before = subprocess.check_output(['git', 'show', gate.ENTRY + ':' + gate.OWNER], cwd=ROOT, text=True)
        current = self.sources[gate.OWNER]
        self.assertEqual(gate.conversion_errors(before, current), [])
        self.assertTrue(gate.conversion_errors(before, current.replace('sampleCount * 2', 'sampleCount * 3')
            if 'sampleCount * 2' in current.split(gate.TAIL)[1] else current.replace('guard sample.isFinite', 'guard true')))
        self.assertTrue(gate.conversion_errors(before, current.replace(gate.TAIL, 'missing')))


if __name__ == '__main__': unittest.main()
