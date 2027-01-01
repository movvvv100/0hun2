"""리허설의 좌표 이동과 기존 시간 지도 연결을 검증한다."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class WalkRehearsal(unittest.TestCase):
    def test_connects_only_to_confirmed_routes(self):
        source = (ROOT / "TimeVisuals.swift").read_text()
        stage = (ROOT / "WalkRehearsal.swift").read_text()
        project = (ROOT / "LOCALMATE.xcodeproj/project.pbxproj").read_text()
        self.assertIn('accessibilityIdentifier("timeMap.walkRehearsal")', source)
        self.assertIn('RehearsalRoute(outbound: out.polyline, inbound: back.polyline)', source)
        self.assertIn('if let preview { openRehearsal(pair, preview) }', source)
        self.assertIn('WalkRehearsalView(session: session)', source)
        self.assertIn('VisitAssessment(place: session.place', stage)
        self.assertIn('실제 경로 · 가상 무대', stage)
        self.assertIn('WalkRehearsal.swift', project)

    @unittest.skipUnless(shutil.which("swift"), "Swift required")
    def test_progress_follows_distance_not_vertex_count(self):
        source = (ROOT / "WalkRehearsal.swift").read_text()
        source += """
let a = RehearsalPoint(x: 0, z: 0)
let b = RehearsalPoint(x: 5, z: 0)
let c = RehearsalPoint(x: 5, z: 15)
let path = RehearsalPath([a, a, b, c])!
precondition(path.points.count == 3)
precondition(path.length == 20)
precondition(path.location(at: 0) == a)
precondition(path.location(at: 0.25) == b)
precondition(path.location(at: 0.5) == .init(x: 5, z: 5))
precondition(path.location(at: 1) == c)
precondition(path.location(at: 2) == c)
precondition(path.location(at: -1) == a)
precondition(path.location(at: .nan) == a)
precondition(path.facing(at: 0).from.distance(to: path.facing(at: 0).to) > 0)
precondition(path.facing(at: 1).from.distance(to: path.facing(at: 1).to) > 0)
precondition(RehearsalPath([a, a]) == nil)
precondition(RehearsalPath([a, .init(x: .infinity, z: 0)]) == nil)
let dense = RehearsalPath((0...500).map { .init(x: Double($0), z: 0) })!
precondition(dense.displayPoints.count <= 321)
precondition(dense.displayPoints.first == dense.points.first)
precondition(dense.displayPoints.last == dense.points.last)
let reverse = RehearsalPath([c, b, a])!
precondition(reverse.location(at: 0) == c && reverse.location(at: 1) == a)
"""
        with tempfile.TemporaryDirectory() as tmp:
            script = Path(tmp) / "RehearsalCheck.swift"
            script.write_text(source)
            result = subprocess.run(["swift", "-module-cache-path", tmp, str(script)],
                                    text=True, capture_output=True, timeout=120)
            self.assertEqual(result.returncode, 0, result.stderr)
