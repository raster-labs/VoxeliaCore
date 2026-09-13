#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_frame_transport_check as gate


class FrameTransportGateTests(unittest.TestCase):
    def test_live_candidate(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_previous_runtime_graph_shader_and_checker_unchanged(self):
        for path in ['Package.swift', 'Sources/VoxeliaImaging/ScalarFrameTimeline.swift',
                     'Sources/VoxeliaMetal/MetalVolumeExecutor.swift', 'Shaders/VoxeliaVolume.metal',
                     'Tools/consolidation_frame_timeline_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_no_adoption_or_qualification_claim(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key, value in record.items():
            if isinstance(value, bool):
                self.assertTrue(gate.record_errors(dict(record, **{key: not value})))

    def test_clock_state_and_overflow_guards_are_required(self):
        source = (gate.ROOT / gate.SOURCE).read_text()
        mutations = [('time.isFinite', 'true'), ('time >= anchor', 'true'),
            ('elapsed.isFinite, total.isFinite', 'true'), ('!position.isCompleted', 'true'),
            ('guard !current.isPlaying else', 'guard true else'),
            ('current.timelinePosition.isCompleted ? 0', 'false ? 0'),
            ('current + min(delta, count - 1 - current)', 'current + delta'),
            ('delta <= -current ? 0 : current + delta', 'current + delta'),
            ('delta % count', 'delta'), ('count - current', 'count'),
            ('remainder >= distance ? remainder - distance', 'remainder > distance ? remainder - distance'),
            ('distance > current ? count - (distance - current)', 'distance >= current ? count - (distance - current)'),
            ('(0..<timeline.frameCount).contains(frameIndex)', 'true'),
            ('timeline.entryStarts[frameIndex]', 'timeline.entryStarts[0]'),
            ('current.isPlaying ? nil : current.timelinePosition.periodOffset', 'current.timelinePosition.periodOffset')]
        for old, new in mutations:
            with self.subTest(old=old):
                self.assertIn(old, source)
                self.assertTrue(gate.transport_errors(source.replace(old, new) + '\n// ' + old))

    def test_owner_platform_and_external_client(self):
        source = (gate.ROOT / gate.SOURCE).read_text()
        for suffix in ['\nimport VoxeliaMedical\n', '\nimport OnePixel\n', '\nlet x = try! bad()\n',
                       '\nlet clock = ProcessInfo.processInfo.systemUptime\n', '\nlet task = Task {}\n']:
            self.assertTrue(gate.transport_errors(source + suffix))
        self.assertTrue(gate.transport_errors(source.replace('#if !arch(arm64)', '#if false')))
        client = (gate.ROOT / gate.CLIENT).read_text()
        self.assertEqual(gate.client_errors(client), [])
        self.assertTrue(gate.client_errors(client.replace('import VoxeliaImaging', '@testable import VoxeliaImaging')))


if __name__ == '__main__':
    unittest.main()
