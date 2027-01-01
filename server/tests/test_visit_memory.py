"""기기 내 장소 보관의 저장/방문 분리, 재탐색 및 날짜 경계."""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class VisitMemoryTest(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swift"), "Swift 런타임 필요")
    def test_memory_model(self):
        source = (ROOT / "VisitMemory.swift").read_text(encoding="utf-8")
        source += '''
let a = MemoryPlace.server(id: "cafe-a", name: "같은 이름", address: "A점")
let b = MemoryPlace.server(id: "cafe-b", name: "같은 이름", address: "B점")
let c = MemoryPlace.server(id: "another", name: "다른 카페", address: nil)
let apple = MemoryPlace(id: "apple-cafe-a", name: a.name, address: a.address)
let jan1 = Date(timeIntervalSince1970: 1798761600)
let jan2 = jan1.addingTimeInterval(86400)
let jan3 = jan2.addingTimeInterval(86400)
let december = jan1.addingTimeInterval(-86400 * 31)
var memory = VisitMemoryData()
precondition(memory.saved.isEmpty && memory.visits.isEmpty)
precondition(memory.toggle(a, at: jan1))
precondition(memory.savedIDs == [a.id])
precondition(memory.visits.isEmpty)
precondition(!memory.isSaved(b.id) && !memory.isSaved(apple.id))
precondition(!memory.toggle(a, at: jan2))
precondition(memory.revisitIDs.isEmpty)
let first = UUID()
let second = UUID()
let third = UUID()
precondition(memory.record(id: first, place: a, at: jan1, purpose: "작업", feedback: .good))
precondition(!memory.record(id: first, place: a, at: jan2, purpose: "식사", feedback: .notGood))
precondition(memory.hasVisit(first) && memory.visits.count == 1)
precondition(memory.saved.isEmpty)
precondition(memory.revisitIDs == [a.id])
precondition(memory.record(id: second, place: a, at: jan2, purpose: "작업", feedback: .notGood))
precondition(memory.latestVisit(placeID: a.id)?.feedback == .notGood)
precondition(memory.revisitIDs.isEmpty)
precondition(memory.toggle(a, at: jan3))
precondition(memory.revisitIDs == [a.id])
precondition(memory.record(id: third, place: b, at: jan3, purpose: "카페", feedback: .good))
precondition(memory.revisitIDs == [a.id, b.id])
precondition(memory.record(id: UUID(), place: c, at: december, purpose: "구경", feedback: .unrated))
var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(secondsFromGMT: 0)!
precondition(memory.monthVisits(at: jan3, calendar: calendar).count == 3)
precondition(memory.monthVisits(at: december, calendar: calendar).count == 1)
precondition(memory.monthVisits(at: jan3, calendar: calendar).filter { $0.feedback == .good }.count == 2)
let json = try JSONEncoder().encode(memory)
let decoded = try JSONDecoder().decode(VisitMemoryData.self, from: json)
precondition(decoded == memory)
let suite = "localmate.memory-test-" + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
precondition(VisitMemoryPersistence.load(defaults) == VisitMemoryData())
precondition(VisitMemoryPersistence.save(memory, to: defaults))
precondition(VisitMemoryPersistence.load(defaults) == memory)
defaults.removePersistentDomain(forName: suite)
memory.removeSaved(a.id)
precondition(memory.visits.count == 4 && memory.revisitIDs == [b.id])
memory.removeVisit(second)
precondition(memory.revisitIDs == [a.id, b.id])
memory.clear()
precondition(memory.saved.isEmpty && memory.visits.isEmpty && memory.revisitIDs.isEmpty)
print("visit-memory model OK")
'''
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "memory.swift"
            path.write_text(source, encoding="utf-8")
            cache = ROOT / "build" / "module-cache"
            cache.mkdir(parents=True, exist_ok=True)
            env = dict(os.environ, CLANG_MODULE_CACHE_PATH=str(cache))
            result = subprocess.run(["swift", "-module-cache-path", str(cache), str(path)],
                                    capture_output=True, text=True, env=env, timeout=90)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("visit-memory model OK", result.stdout)

    def test_memory_reuses_only_eligible_places_and_user_confirmation(self):
        ui = (ROOT / "TimeVisuals.swift").read_text(encoding="utf-8")
        section = ui.split("private func controls(", 1)[1].split("private func actions(", 1)[0]
        self.assertIn("let places = choices.eligible", section)
        self.assertIn("memoryMatches(places, data: data)", section)
        self.assertIn('remembered.contains("server-\\($0.id)")', ui)
        agent = (ROOT / "AgentPicks.swift").read_text(encoding="utf-8")
        self.assertIn("guard agent.going?.visitID == target.visitID else { return }", agent)
        self.assertIn(".confirmationDialog", agent)
        self.assertIn("memory.data.hasVisit(going.visitID)", agent)
        project = (ROOT / "LOCALMATE.xcodeproj" / "project.pbxproj").read_text(encoding="utf-8")
        for path in ("VisitMemory.swift", "VisitMemoryView.swift"):
            self.assertIn(f"path = {path};", project)


if __name__ == "__main__":
    unittest.main()
