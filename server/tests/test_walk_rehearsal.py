"""리허설의 좌표 이동과 기존 시간 지도 연결을 검증한다."""
from pathlib import Path
import shutil
import json
import sys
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
        self.assertIn('RouteDioramaView(session: session, confirmAlternative:', source)
        self.assertIn('try await WalkingRoute.pair(candidate, from: start, to: home)', source)
        self.assertIn('VisitAssessment(place: activePreview.place', stage)
        self.assertIn('Apple 도보 안내선', stage)
        self.assertIn('WalkRehearsal.swift', project)
        self.assertIn('let aMarkers = a.markers()', stage)
        self.assertIn('outwardMarkers = aMarkers', stage)
        self.assertIn('accessibilityIdentifier("rehearsal.camera")', stage)
        self.assertIn('RehearsalAlternative.options(current: session.place.id', stage)
        self.assertIn('chooseAlternative(option.id, delays)', stage)
        self.assertIn('TimeChoices(data, window).eligible.first(where: { $0.id == id })', source)
        self.assertIn('transferredDelays: rehearsalHandoff?.id == p.id', source)
        self.assertIn('출발점과 복귀점이 같은 기존 후보', stage)

    def test_bundled_landmarks_are_from_existing_osm_snapshot(self):
        sys.path.insert(0, str(ROOT / "server"))
        from build_rehearsal_landmarks import build
        resource = ROOT / "contracts/yongsan_rehearsal_osm.json"
        bundled = json.loads(resource.read_text(encoding="utf-8"))
        self.assertEqual(bundled, build())
        self.assertEqual(len(bundled["records"]), 31)
        self.assertIn("ODbL 1.0", bundled["attribution"])
        self.assertEqual(len({row["id"] for row in bundled["records"]}), 31)
        project = (ROOT / "LOCALMATE.xcodeproj/project.pbxproj").read_text()
        self.assertIn('A10000000000000000000038, A10000000000000000000063', project)
        stage = (ROOT / "WalkRehearsal.swift").read_text()
        self.assertIn('RehearsalLandmark.select(projected, on: a)', stage)
        self.assertIn('accessibilityIdentifier("rehearsal.lighting")', stage)
        self.assertIn('session.alternativeRoutes[option.id]', stage)
        self.assertIn('영업·층·출입 가능 미확인', stage)
        self.assertIn('session.confirmedPairs[id], let route = session.alternativeRoutes[id]', stage)
        self.assertIn('.id(activePreview.place.id)', stage)
        self.assertIn('switchPreview(option.id)', stage)
        self.assertIn('accessibilityIdentifier("rehearsal.routeSwitch")', stage)
        self.assertIn('accessibilityIdentifier("rehearsal.lookControls")', stage)
        self.assertIn('참고 자료 없음 · 경로만', stage)
        self.assertIn('OSM 도로선 참고 · 폭 미확인', stage)
        self.assertNotIn('drawBackdrop(', stage)
        self.assertIn('도로 폭·층·출입 가능·공사·혼잡은 미확인', stage)
        self.assertIn('stroke([path.points]', stage)
        self.assertIn('RehearsalCamera.wide', stage)
        self.assertIn('RehearsalStreetGeometry.occludes(volume.ring', stage)

    def test_geometry_bundle_reproducible_and_attributed(self):
        sys.path.insert(0, str(ROOT / "server"))
        from build_rehearsal_geometry import build, RAW, OUTPUT
        raw = json.loads(RAW.read_text(encoding="utf-8"))
        bundle = json.loads(OUTPUT.read_text(encoding="utf-8"))
        # JSON arrays and Python tuple bbox are equivalent after serialization.
        self.assertEqual(bundle, json.loads(json.dumps(build(raw))))
        self.assertIn("ODbL 1.0", bundle["attribution"])
        self.assertEqual(bundle["timestamp"], raw["osm3s"]["timestamp_osm_base"])
        self.assertEqual(len(bundle["buildings"]), 137)
        self.assertEqual(len(bundle["features"]), 65)
        self.assertEqual({k: sum(f["kind"] == k for f in bundle["features"]) for k in ("crossing", "entrance", "steps")},
                         {"crossing": 50, "entrance": 9, "steps": 6})
        self.assertLess(OUTPUT.stat().st_size, 100_000)
        self.assertTrue(all(len(b["ring"]) >= 3 for b in bundle["buildings"]))
        project = (ROOT / "LOCALMATE.xcodeproj/project.pbxproj").read_text()
        self.assertIn("A10000000000000000000064", project)
        self.assertIn("A10000000000000000000065, A10000000000000000000067", project)
        stage = (ROOT / "WalkRehearsal.swift").read_text()
        self.assertIn("if route.outwardGeometry.hasData { drawStreet", stage)
        self.assertIn("if building.outlineOnly", stage)
        self.assertIn("!scenario.unavailable.contains($0.id)", stage)
        self.assertIn("assessment.fits, !simulatedClosed", stage)
        self.assertIn("rehearsal.scenarioCard", stage)

    def test_street_lines_reproducible_ground_reference_only(self):
        sys.path.insert(0, str(ROOT / "server"))
        from build_rehearsal_lines import build, RAW, OUTPUT, ground_reference
        raw = json.loads(RAW.read_text(encoding="utf-8"))
        bundle = json.loads(OUTPUT.read_text(encoding="utf-8"))
        self.assertEqual(bundle, json.loads(json.dumps(build(raw))))
        self.assertEqual(len(raw["elements"]), 215)
        self.assertEqual(len(bundle["lines"]), 181)
        self.assertEqual(sum(line["reference"] == "path" for line in bundle["lines"]), 73)
        self.assertIn("ODbL 1.0", bundle["attribution"])
        self.assertEqual(bundle["timestamp"], raw["osm3s"]["timestamp_osm_base"])
        self.assertLess(OUTPUT.stat().st_size, 50_000)
        source = {"w" + str(row["id"]): row for row in raw["elements"]}
        for line in bundle["lines"]:
            self.assertTrue(ground_reference(source[line["id"]]["tags"]))
            self.assertEqual(line["points"], [[p["lat"],p["lon"]] for p in source[line["id"]]["geometry"]])
        for tags in ({"bridge":"yes"}, {"tunnel":"yes"}, {"layer":"1"}, {"level":"0;1"}, {"indoor":"yes"}):
            self.assertFalse(ground_reference(tags))
        project = (ROOT / "LOCALMATE.xcodeproj/project.pbxproj").read_text()
        self.assertIn("A10000000000000000000067, A10000000000000000000060", project)

    def test_interaction_polish_uses_playback_clock_and_free_walk(self):
        source = (ROOT / "WalkRehearsal.swift").read_text()
        for contract in [
            'rate.advanced(progress: progress', 'rehearsal.playbackDock', 'rehearsal.speed',
            'prefixPoints(at: progress)', 'cameraHeading.update', 'scenePhase',
            'scroll.scrollTo("rehearsalScenario"', 'focusSceneRequest', 'enabled = false',
        ]:
            self.assertIn(contract, source)

    def test_guided_rehearsal_ui_wiring_and_data_boundaries(self):
        source = (ROOT / "WalkRehearsal.swift").read_text()
        for contract in [
            'guide.encounter(from: progress, to: next', 'progress = stop.fraction',
            'guide.confirm()', 'guide.dismissPending()', 'guide.start()',
            'guideFraction: nextGuide?.fraction', 'reviewedGuideIDs: guide.reviewed[leg] ?? []',
            'scroll.scrollTo("rehearsalGuideReview"', 'rehearsal.guideStart',
            'rehearsal.guideReview', 'rehearsal.guideSummary', '복귀 동선 시작',
            'guide.reset()', 'guard !waitingForReview', 'OSM 참고 좌표',
            'outwardGuide = RehearsalGuideStop.build(path: a',
            'returnGuide = RehearsalGuideStop.build(path: b',
        ]:
            self.assertIn(contract, source)
        self.assertNotIn('MKDirections', source)

    def test_immersive_style_and_shared_comparison_preserve_data(self):
        source = (ROOT / "WalkRehearsal.swift").read_text()
        for contract in [
            'RehearsalFacade.panels(ring: ring, height: building.height)',
            'styledMass(building, shape: form)', 'if building.outlineOnly { continue }',
            'RehearsalOverviewFrame', 'camera = value', 'rehearsal.enterWalk',
            'bounds.fittedDistance(azimuth: azimuth, elevation: elevation, aspect: viewportAspect)',
            'up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1)',
            'drawAvatar()', 'walkCycle.advance(elapsed: elapsed',
            'scenarioHalo.isHidden = !scenarioActive', '가상 상황 · ',
            'localFrame.convert($0, from: other.localFrame)', 'SharedRouteComparison',
            'rehearsal.compare3D', 'prepareComparison(comparison, leg: leg)',
            'rehearsal.checkpointPhoto', 'PhotosPicker(selection: $photoItem',
            '사용자 추가 사진 · 촬영 위치 및 시점 미검증',
            'rehearsal.quality', 'quality == .lite', 'reduceMotion',
        ]:
            self.assertIn(contract, source)
        self.assertNotIn('drawBackdrop(', source)
        self.assertNotIn('MKDirections', source)
        self.assertNotIn('URLSession', source)

    @unittest.skipUnless(shutil.which("swift"), "Swift required")
    def test_progress_follows_distance_not_vertex_count(self):
        source = (ROOT / "WalkRehearsal.swift").read_text()
        source += "\n" + (ROOT / "TimeVisuals.swift").read_text()
        source += "\n" + (ROOT / "RouteDiorama.swift").read_text()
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
let cornerDense = RehearsalPath((0...400).map { RehearsalPoint(x: Double($0), z: $0 % 2 == 0 ? 0 : 5) })!
precondition(cornerDense.displayPoints == cornerDense.points)
let middleFraction = cornerDense.cumulative[200] / cornerDense.length
let traversed = cornerDense.prefixPoints(at: middleFraction)
precondition(traversed.count >= 201)
precondition(Array(traversed.prefix(200)) == Array(cornerDense.points.prefix(200)))
precondition(traversed.last!.distance(to: cornerDense.points[200]) < 1e-7)
precondition(cornerDense.prefixPoints(at: 1) == cornerDense.points)
precondition(cornerDense.prefixPoints(at: .nan) == [cornerDense.points[0]])

let standard = RehearsalPlaybackRate.standard
precondition(abs(standard.advanced(progress: 0, length: 100, elapsed: 0.1) * 100 - 1) < 1e-8)
precondition(abs(standard.advanced(progress: 0, length: 200, elapsed: 0.1) * 200 - 1) < 1e-8)
precondition(abs(standard.advanced(progress: 0, length: 100, elapsed: 10) * 100 - 1.2) < 1e-8)
precondition(standard.speed(for: 12) == 2)
precondition(RehearsalPlaybackRate.relaxed.speed(for: 200) < standard.speed(for: 200))
precondition(RehearsalPlaybackRate.fast.speed(for: 200) > standard.speed(for: 200))
precondition(standard.advanced(progress: 0.999, length: 100, elapsed: 0.1) == 1)
precondition(standard.advanced(progress: 0.5, length: 0, elapsed: 0.1) == 0.5)
precondition(standard.advanced(progress: 0.5, length: 200, elapsed: -.infinity) == 0.5)

var heading = RehearsalHeadingFollower()
let startHeading = 179.0 * Double.pi / 180
let endHeading = -startHeading
_ = heading.update(target: startHeading, elapsed: 0, continuous: false)
let nextHeading = heading.update(target: endHeading, elapsed: 0.033, continuous: true)
let shortestDelta = atan2(sin(nextHeading - startHeading), cos(nextHeading - startHeading))
precondition(shortestDelta > 0 && shortestDelta < 2 * Double.pi / 180)
_ = heading.update(target: 0, elapsed: 0, continuous: false)
precondition(heading.update(target: .pi / 2, elapsed: 0.033, continuous: true) <= 3.5 * 0.033 + 1e-8)
precondition(heading.update(target: -.pi / 2, elapsed: 0, continuous: false) == -.pi / 2)

var hold = RehearsalOcclusionHold()
precondition(hold.update(blocked: true, elapsed: 0, continuous: false))
precondition(hold.update(blocked: false, elapsed: 0.1, continuous: true))
precondition(hold.update(blocked: false, elapsed: 0.1, continuous: true))
precondition(!hold.update(blocked: false, elapsed: 0.1, continuous: true))
precondition(hold.update(blocked: true, elapsed: 0.1, continuous: true))
precondition(!hold.update(blocked: false, elapsed: 0, continuous: false))
let bounds = RehearsalBounds([a, c])
precondition(bounds.overlaps(.init(x: -1, z: 7), .init(x: 6, z: 7)))
precondition(!bounds.overlaps(.init(x: -1, z: 16), .init(x: 6, z: 16)))

let comfortable = cornerDense.comfortFacing(at: 0.5)
precondition(comfortable.from.distance(to: comfortable.to) > 0)

let reverse = RehearsalPath([c, b, a])!
precondition(reverse.location(at: 0) == c && reverse.location(at: 1) == a)
let corner = RehearsalPath([.init(x: 0, z: 0), .init(x: 0, z: -30), .init(x: 30, z: -30)])!
let marks = corner.markers()
precondition(marks.first?.kind == .start && marks.last?.kind == .end)
let right = marks.first { $0.kind == .right }!
precondition(right.meters == 30 && right.fraction == 0.5)
precondition(corner.nextMarker(at: 0, in: marks) != nil)
precondition(corner.previousMarker(at: 0, in: marks) == nil)
precondition(corner.nextMarker(at: 1, in: marks) == nil)
precondition(corner.nextMarker(at: 0.99999999, in: marks)?.kind == .end)
precondition(corner.previousMarker(at: 0.00000001, in: marks)?.kind == .start)
precondition(corner.previousMarker(at: 1, in: marks)?.kind != .end)
let leftward = RehearsalPath(Array(corner.points.reversed()))!
precondition(leftward.markers().contains { $0.kind == .left })
let turnAround = RehearsalPath([.init(x: 0, z: 0), .init(x: 0, z: 30), .init(x: 0, z: 0)])!
precondition(turnAround.markers().contains { $0.kind == .turnaround })
let straight = dense.markers()
precondition(straight.allSatisfy { $0.kind == .start || $0.kind == .passing || $0.kind == .end })
precondition(straight.count == 5 && straight.map(\.meters) == straight.map(\.meters).sorted())
let noisy = RehearsalPath((0...500).map { .init(x: Double($0), z: $0 % 2 == 0 ? 0 : 0.15) })!
precondition(noisy.markers().allSatisfy { $0.kind == .start || $0.kind == .passing || $0.kind == .end })
let zigzag = RehearsalPath((0...100).map { .init(x: Double($0) * 9, z: $0 % 2 == 0 ? 0 : 30) })!
precondition(zigzag.markers().count <= 17)
precondition(RehearsalPath([a, .init(x: 1, z: 0)])!.markers().count == 2)

func place(_ id: String, walk: Int = 3, back: Int = 3, known: Bool = true,
           close: Int? = nil, order: Int? = nil, minimum: Int = 8, cap: Int = 100) -> TimeMapData.Place {
    TimeMapData.Place(id: id, name: id, lat: 0, lon: 0, walk: walk, back: back,
                      required: walk + back + 5 + minimum, stayCap: cap, hoursKnown: known,
                      closesIn: close, orderClosesIn: order)
}
let board = DioramaBounds([a, c], padding: 1)
let clipped = board.clip(.init(x: -10, z: 5), .init(x: 15, z: 5))!
precondition(abs(clipped[0].x + 1) < 0.000001 && abs(clipped[1].x - 6) < 0.000001)
precondition(board.clip(.init(x: -10, z: -2), .init(x: 15, z: -2)) == nil)
let dashed = DioramaStroke.dashed([a, b, c], unit: 4)
precondition(dashed.allSatisfy { strip in strip[0].x == strip[1].x || strip[0].z == strip[1].z })
precondition(dashed.first == [a, .init(x: 4, z: 0)])
let checkpoints = DioramaCheckpoint.make(path: path, guide: [], end: "arrival")
precondition(checkpoints.map(\.id) == [1, 2] && checkpoints.first?.point == a && checkpoints.last?.point == c)
let normalAssessment = VisitAssessment(place: place("museum", walk: 14, back: 14, cap: 25),
                                       window: VisitWindow(minutes: 60), buffer: 7, route: .init(out: 14, back: 14), delays: .init())
let normalBudget = DioramaBudget(assessment: normalAssessment, cap: 25, minutes: 60, buffer: 7, closed: false)
precondition(normalBudget.out == 14 && normalBudget.back == 14 && normalBudget.stay == 25 && normalBudget.spare == 0 && normalBudget.overflow == 0)
let closedBudget = DioramaBudget(assessment: normalAssessment, cap: 25, minutes: 60, buffer: 7, closed: true)
precondition(closedBudget.stay == 0 && closedBudget.spare == 25)
let lateBudget = DioramaBudget(assessment: normalAssessment, cap: 25, minutes: 30, buffer: 7, closed: false)
precondition(lateBudget.overflow == 30 && lateBudget.spare == 0)
let deltaMetrics = DioramaComparisonMetrics(a: normalBudget, b: closedBudget, minutes: 60)
precondition(deltaMetrics.scale == 60 && deltaMetrics.walkDelta == 0 && deltaMetrics.stayDelta == -25 && deltaMetrics.slackDelta == 25)
let overflowMetrics = DioramaComparisonMetrics(a: lateBudget, b: closedBudget, minutes: 30)
precondition(overflowMetrics.scale == 60)
let farBuilding = RehearsalStreetGeometry.Building(id: "far", ring: [.init(x: 2000, z: 2000), .init(x: 2010, z: 2000), .init(x: 2010, z: 2010)], height: 10, heightKind: "sample")
let nearBuilding = RehearsalStreetGeometry.Building(id: "near", ring: [.init(x: 30, z: 20), .init(x: 40, z: 20), .init(x: 40, z: 30), .init(x: 30, z: 30)], height: 10, heightKind: "sample")
let crossingBuilding = RehearsalStreetGeometry.Building(id: "crossing", ring: [.init(x: 1, z: -2), .init(x: 4, z: -2), .init(x: 4, z: 2), .init(x: 1, z: 2)], height: 10, heightKind: "sample")
let boundaryBuilding = RehearsalStreetGeometry.Building(id: "boundary", ring: [.init(x: 85, z: 20), .init(x: 110, z: 20), .init(x: 110, z: 30), .init(x: 85, z: 30)], height: 10, heightKind: "sample")
let referenceLine = RehearsalStreetGeometry.Line(id: "road", reference: "road", points: [.init(x: -200, z: 10), .init(x: 200, z: 10)])
let district = DioramaDistrict(routes: [path], geometry: .init(buildings: [farBuilding, nearBuilding, crossingBuilding, boundaryBuilding], lines: [referenceLine]), coverage: [.init(x: -50, z: -50), .init(x: 50, z: 50)])
precondition(district.footprints.map(\.building.id) == ["boundary", "crossing", "near"])
precondition(district.volumeCount == 1)
precondition(district.footprints.allSatisfy { $0.edges.flatMap { $0 }.allSatisfy { district.bounds.contains($0) } })
precondition(district.roads.count == 1 && district.roads[0].count == 2 && district.coverage?.width == 100)
let alternativePath = RehearsalPath([a, .init(x: 240, z: 0)])!
let comparedDistrict = DioramaDistrict(routes: [path, alternativePath], geometry: .init(buildings: [nearBuilding]), coverage: [])
precondition(comparedDistrict.bounds.contains(alternativePath.points.last!) && comparedDistrict.coverage == nil)
let candidates = [place("current"), place("closer"), place("verified"), place("unknown", known: false),
                  place("orderClosed", order: 7), place("closed", close: 8),
                  place("ineligible", walk: 10, back: 10), place("badRoute"), place("closer")]
let window = VisitWindow(minutes: 30, minimum: 8, walkLimit: 8, roundWalk: 15)
var assumptions = DelayAssumptions()
assumptions.order = true
assumptions.detour = true
let confirmed = ["verified": WalkPair(out: 3, back: 4), "badRoute": WalkPair(out: 20, back: 20)]
let options = RehearsalAlternative.options(current: "current", candidates: candidates, window: window,
                                           buffer: 5, routes: confirmed, delays: assumptions)
precondition(options.map(\.id) == ["verified", "closer", "unknown"])
precondition(options[0].confirmed && !options[1].confirmed)
precondition(options[0].assessment.out == 6 && options[0].assessment.waiting == 5)
precondition(options[0].assessment.usable == 10 && options[0].assessment.margin == 2)
precondition(options.allSatisfy { $0.assessment.fits })
let tierWindow = VisitWindow(minutes: 60)
let tierCandidates = [place("near1", walk: 1, back: 1), place("near2", walk: 2, back: 2), place("medium", walk: 4, back: 4), place("far", walk: 8, back: 8), place("farther", walk: 12, back: 12)]
let tierOptions = RehearsalAlternative.options(current: "other", candidates: tierCandidates, window: tierWindow, buffer: 5, routes: [:], delays: .init(), limit: 10)
let diverse = DioramaAlternatives.choose(tierOptions, excluding: ["near1"], verifiedGeometry: [], limit: 4)
precondition(diverse.map(\.id) == ["near2", "medium", "far", "farther"])
precondition(DioramaAlternatives.choose(tierOptions, excluding: [], verifiedGeometry: ["farther"], limit: 2).first?.id == "farther")
assumptions.slow = true
assumptions.rain = true
precondition(RehearsalAlternative.options(current: "current", candidates: candidates, window: window,
                                          buffer: 5, routes: confirmed, delays: assumptions).isEmpty)
precondition(RehearsalAlternative.options(current: "current", candidates: candidates, window: window,
                                          buffer: 5, routes: confirmed, delays: DelayAssumptions(), limit: 0).isEmpty)
let pilotShops = RehearsalLandmarkCatalog.shops(try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
let pilotOSM = RehearsalLandmarkCatalog.osm(try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
precondition(!pilotShops.isEmpty && pilotShops.count < 4428)
precondition(pilotShops.allSatisfy { $0.inPilot && $0.source == .shops })
precondition(pilotOSM.count == 31 && pilotOSM.allSatisfy { $0.inPilot && $0.source == .osm })
precondition(pilotOSM.contains { $0.name == "용산역사박물관" })
precondition(RehearsalLandmarkCatalog.shops(Data("bad".utf8)).isEmpty)
precondition(RehearsalLandmarkCatalog.osm(Data("bad".utf8)).isEmpty)
let corridorPath = RehearsalPath([.init(x: 0, z: 0), .init(x: 120, z: 0)])!
let p1 = RehearsalLandmark.nearest(.init(x: 50, z: 20), on: corridorPath)!
precondition(abs(p1.along - 50) < 0.001 && abs(p1.offset - 20) < 0.001)
let p2 = RehearsalLandmark.nearest(.init(x: -10, z: 0), on: corridorPath)!
precondition(p2.along == 0 && p2.offset == 10)
let p3 = RehearsalLandmark.nearest(.init(x: 10, z: -20), on: corner)!
precondition(abs(p3.along - 20) < 0.001 && abs(p3.offset - 10) < 0.001)
func ref(_ name: String, _ lat: Double, _ source: RehearsalLandmarkRecord.Source = .shops) -> RehearsalLandmarkRecord {
    .init(name: name, category: source == .osm ? "공원" : "카페", lat: lat, lon: 126.9648, address: nil, source: source)
}
let coLocated: [(record: RehearsalLandmarkRecord, point: RehearsalPoint)] = [
    (ref("중복", 37.53), .init(x: 20, z: 4)),
    (ref("중복", 37.53), .init(x: 20, z: 4)),
    (ref("문화 장소", 37.53, .osm), .init(x: 20, z: 4)),
    (ref("밀집", 37.5301), .init(x: 25, z: 3)),
    (ref("별도", 37.5305), .init(x: 70, z: 20)),
    (ref("범위 밖", 37.531), .init(x: 100, z: 31))
]
let selected = RehearsalLandmark.select(coLocated, on: corridorPath)
precondition(selected.count == 2)
precondition(selected[0].name == "문화 장소" && selected[0].records.count == 2)
precondition(selected[1].name == "별도")
precondition(selected.allSatisfy { $0.offset <= 30 })
precondition(RehearsalLandmark.select(coLocated, on: corridorPath, limit: 1).count == 1)
precondition(RehearsalLandmark.select(coLocated, on: corridorPath, limit: 0).isEmpty)
let remotePath = RehearsalPath([.init(x: 1000, z: 1000), .init(x: 1200, z: 1000)])!
precondition(RehearsalLandmark.select(coLocated, on: remotePath).isEmpty)
let backPath = RehearsalPath(Array(corridorPath.points.reversed()))!
let backRefs = RehearsalLandmark.select(coLocated, on: backPath)
precondition(backRefs.map(\.name) == Array(selected.map(\.name).reversed()))
let north = RehearsalPoint(x: 0, z: -1)
let rightLook = RehearsalLook().adjusted(horizontal: 90, vertical: 100)
let east = rightLook.direction(for: north)
precondition(abs(east.x - 1) < 0.0001 && abs(east.z) < 0.0001)
precondition(rightLook.pitch == 25 && rightLook.slope > 0)
precondition(rightLook.adjusted(horizontal: 180, vertical: -100) == RehearsalLook(yaw: -90, pitch: -25))
precondition(rightLook.adjusted(horizontal: .nan, vertical: .infinity) == rightLook)
precondition(RehearsalLook().adjusted(horizontal: 360) == RehearsalLook())
precondition(abs(corridorPath.stepped(from: 0.5, meters: 10) - 7.0 / 12) < 0.00001)
precondition(corridorPath.stepped(from: 0.99, meters: 10) == 1)
precondition(corridorPath.stepped(from: 0.01, meters: -10) == 0)
precondition(corridorPath.stepped(from: 0.5, meters: .nan) == 0.5)
precondition(corridorPath.stepped(from: .nan, meters: 0) == 0)
let refs = selected.map(\.point)
let blocks = RehearsalBackdrop.blocks(on: corridorPath, references: refs)
precondition(!blocks.isEmpty && blocks.count <= 36)
precondition(blocks.map(\.center) == RehearsalBackdrop.blocks(on: corridorPath, references: refs).map(\.center))
func checkBackdrop(_ path: RehearsalPath, refs: [RehearsalPoint], blocks: [RehearsalBackdrop.Block]) {
    precondition(blocks.count <= 36)
    for (i, block) in blocks.enumerated() {
        precondition(RehearsalLandmark.nearest(block.center, on: path)!.offset >= block.radius + 3.4)
        precondition(refs.allSatisfy { $0.distance(to: block.center) >= block.radius + 3 })
        precondition(blocks.prefix(i).allSatisfy { $0.center.distance(to: block.center) >= $0.radius + block.radius + 1.5 })
    }
}
checkBackdrop(corridorPath, refs: refs, blocks: blocks)
let hairpin = RehearsalPath([.init(x: 0, z: 0), .init(x: 120, z: 0), .init(x: 120, z: 8), .init(x: 0, z: 8)])!
checkBackdrop(hairpin, refs: refs, blocks: RehearsalBackdrop.blocks(on: hairpin, references: refs))
precondition(RehearsalBackdrop.blocks(on: corridorPath, references: refs, limit: 1).count == 1)
precondition(RehearsalBackdrop.blocks(on: corridorPath, references: refs, limit: 0).isEmpty)
precondition(RehearsalBackdrop.blocks(on: RehearsalPath([a,b])!, references: []).isEmpty)
let catalog = RehearsalGeometryCatalog.load(try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3])))!
precondition(catalog.buildings.count == 137 && catalog.features.count == 65)
precondition(catalog.buildings.contains { $0.height != nil && $0.heightKind == "OSM 높이" })
precondition(catalog.buildings.contains { $0.height == nil && $0.levels != nil && $0.renderHeight == $0.levels! * 3 })
precondition(catalog.buildings.contains { $0.height == nil && $0.levels == nil && $0.renderHeight == 6 })
precondition(RehearsalGeometryCatalog.load(Data("bad".utf8)) == nil)
func rectangle(_ x: Double, _ z: Double, _ w: Double, _ h: Double) -> [RehearsalPoint] {
    [.init(x:x,z:z), .init(x:x+w,z:z), .init(x:x+w,z:z+h), .init(x:x,z:z+h)]
}
let nearbyBuilding = RehearsalStreetGeometry.Building(id:"near", ring:rectangle(30,10,20,10),height:12,heightKind:"OSM 높이")
let overlappingBuilding = RehearsalStreetGeometry.Building(id:"overlap",ring:rectangle(20,-4,10,8),height:12,heightKind:"OSM 높이")
let distantBuilding = RehearsalStreetGeometry.Building(id:"far",ring:rectangle(20,80,5,5),height:8,heightKind:"OSM 높이")
let edgeSteps = RehearsalStreetGeometry.Feature(id:"steps",kind:"steps",label:"계단",points:[.init(x:60,z:-20),.init(x:60,z:20)])
let farCrossing = RehearsalStreetGeometry.Feature(id:"farC",kind:"crossing",label:"횡단",points:[.init(x:40,z:19)])
let result = RehearsalStreetGeometry.select(buildings:[nearbyBuilding,overlappingBuilding,distantBuilding],features:[edgeSteps,farCrossing],timestamp:"2027-01-01",on:corridorPath)
precondition(result.buildings.map(\.id) == ["overlap","near"])
precondition(result.buildings[0].outlineOnly && !result.buildings[1].outlineOnly)
precondition(result.features.count == 1 && result.features[0].id == "steps")
precondition(abs(result.features[0].along - 60) < 0.00001 && result.features[0].offset == 0)
let interior = RehearsalPath([.init(x:23,z:0),.init(x:27,z:0)])!
precondition(RehearsalStreetGeometry.proximity(overlappingBuilding.ring,closed:true,to:interior)!.gap == 0)
precondition(!RehearsalStreetGeometry.select(buildings:[distantBuilding],features:[farCrossing],timestamp:"", on:corridorPath).hasData)
let closeLine = RehearsalStreetGeometry.Line(id:"road",reference:"road",points:[.init(x:0,z:20),.init(x:120,z:20)])
let remoteLine = RehearsalStreetGeometry.Line(id:"remote",reference:"path",points:[.init(x:0,z:70),.init(x:120,z:70)])
let lineSelection = RehearsalStreetGeometry.select(buildings:[],features:[],timestamp:"",on:corridorPath,lines:[closeLine,remoteLine],lineTimestamp:"2027-01-01")
precondition(lineSelection.hasData && lineSelection.lines.map(\.id) == ["road"])
precondition(lineSelection.lines[0].points == closeLine.points)
precondition(RehearsalStreetGeometry.occludes(overlappingBuilding.ring,from:.init(x:0,z:0),to:.init(x:40,z:0)))
precondition(!RehearsalStreetGeometry.occludes(overlappingBuilding.ring,from:.init(x:0,z:12),to:.init(x:40,z:12)))
precondition(RehearsalStreetGeometry.occludes(overlappingBuilding.ring,from:.init(x:25,z:0),to:.init(x:40,z:0)))
let lineCatalog = RehearsalLineCatalog.load(try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[4])))!
precondition(lineCatalog.lines.count == 181)

// Schematic appearance: deterministic, capped window panels entirely on the polygon's wall range.
let facadeRing = [RehearsalPoint(x: 0, z: 0), .init(x: 12, z: 0), .init(x: 12, z: 8), .init(x: 0, z: 8)]
let facade = RehearsalFacade.panels(ring: facadeRing, height: 12)
precondition(!facade.isEmpty && facade.count <= 96)
precondition(facade == RehearsalFacade.panels(ring: facadeRing, height: 12))
precondition(facade.allSatisfy { $0.bottom >= 0 && $0.top <= 12 && $0.top > $0.bottom })
precondition(RehearsalFacade.panels(ring: facadeRing, height: 90, limit: 12).count == 12)
precondition(RehearsalFacade.panels(ring: facadeRing, height: .nan).isEmpty)
precondition(RehearsalFacade.panels(ring: [], height: 8).isEmpty)
let reverseFacade = RehearsalFacade.panels(ring: Array(facadeRing.reversed()), height: 12)
precondition(reverseFacade.count == facade.count)
precondition((0..<5).contains(RehearsalFacade.palette("w123")))
let sharedA = RehearsalLocalFrame(originX: 100, originZ: 400, scale: 2)
let sharedB = RehearsalLocalFrame(originX: 106, originZ: 390, scale: 3)
precondition(sharedA.convert(.init(x: 0, z: 0), from: sharedB) == RehearsalPoint(x: 3, z: -5))
precondition(sharedA.convert(.init(x: 4, z: 2), from: sharedB) == RehearsalPoint(x: 9, z: -2))
precondition(sharedA.convert(.init(x: 1, z: 1), from: .init(originX: 0, originZ: 0, scale: 0)) == nil)
let districtFrame = RehearsalOverviewFrame(points: facadeRing, buildingHeight: 30)
precondition(districtFrame.center == .init(x: 6, z: 4) && districtFrame.height == 30)
precondition(districtFrame.distance >= 48 && districtFrame.distance.isFinite)
let longDistrict = RehearsalOverviewFrame(points: [.init(x: -400, z: -35), .init(x: 400, z: 35)], buildingHeight: 45)
let narrow = longDistrict.fittedDistance(azimuth: .pi / 4, elevation: 51 * .pi / 180, aspect: 0.60)
let regular = longDistrict.fittedDistance(azimuth: .pi / 4, elevation: 51 * .pi / 180, aspect: 0.85)
let wide = longDistrict.fittedDistance(azimuth: .pi / 4, elevation: 51 * .pi / 180, aspect: 1.5)
precondition(narrow > regular && regular >= wide)
precondition(regular < longDistrict.radius * 3.45)
precondition(longDistrict.fittedDistance(azimuth: .pi / 4, elevation: 51 * .pi / 180, aspect: .nan).isFinite)
precondition(RehearsalOverviewFrame(points: [], buildingHeight: .nan).distance.isFinite)
var cycle = RehearsalWalkCycle()
let cycleFrame = cycle.advance(elapsed: 0.033, walking: true)
precondition(abs(cycleFrame.swing) <= 0.5 && cycleFrame.bob <= 0.045)
let pausedCycle = cycle.advance(elapsed: 10, walking: false)
precondition(pausedCycle.swing == 0 && pausedCycle.bob == 0)

// Guided rehearsal uses nearby source references and actual route projection, never a new path.
let guidePath = RehearsalPath([.init(x: 0, z: 0), .init(x: 120, z: 0), .init(x: 120, z: 120)])!
let guideCrossing = RehearsalStreetGeometry.Feature(id: "c", kind: "crossing", label: "crossing reference", points: [.init(x: 60, z: 2)], along: 60, offset: 2)
let guideSteps = RehearsalStreetGeometry.Feature(id: "steps", kind: "steps", label: "steps reference", points: [.init(x: 120, z: 65)], along: 185, offset: 0)
let distant = RehearsalStreetGeometry.Feature(id: "distant", kind: "entrance", label: "too far", points: [.init(x: 90, z: 99)], along: 90, offset: 99)
let invalid = RehearsalStreetGeometry.Feature(id: "invalid", kind: "entrance", label: "invalid", points: [], along: .nan, offset: 0)
let guideGeometry = RehearsalStreetGeometry(features: [guideSteps, distant, invalid, guideCrossing], timestamp: "2027-01-01")
let guideStops = RehearsalGuideStop.build(path: guidePath, markers: guidePath.markers(), landmarks: [], geometry: guideGeometry, leg: .outbound)
precondition(!guideStops.isEmpty && guideStops.count <= 7)
precondition(guideStops.last?.kind == .arrival && guideStops.last?.fraction == 1)
precondition(guideStops.contains { $0.id == "feature:c" && $0.offset == 2 })
precondition(guideStops.contains { $0.id == "feature:steps" && $0.offset == 0 })
precondition(!guideStops.contains { $0.id == "feature:distant" || $0.id == "feature:invalid" })
precondition(guideStops.allSatisfy { $0.fraction > 0 && $0.fraction <= 1 && $0.meters.isFinite })
precondition(zip(guideStops, guideStops.dropFirst()).allSatisfy { pair in pair.1.meters - pair.0.meters >= 18 })
precondition(guidePath.location(at: guideStops.first { $0.id == "feature:c" }!.fraction) == .init(x: 60, z: 0))
let fallbackStops = RehearsalGuideStop.build(path: guidePath, markers: guidePath.markers(), landmarks: [], geometry: .init(), leg: .inbound)
precondition(fallbackStops.allSatisfy { [.bend, .passing, .arrival].contains($0.kind) && $0.offset == nil })
precondition(fallbackStops.last?.title == "복귀 지점 도착")
let shortGuide = RehearsalGuideStop.build(path: path, markers: [], landmarks: [], geometry: .init(), leg: .outbound)
precondition(shortGuide.count == 1 && shortGuide[0].kind == .arrival)
let many = (0..<11).map { i in
    RehearsalStreetGeometry.Feature(id: "many:\\(i)", kind: "crossing", label: "reference", points: [], along: Double(20 + i * 30), offset: 0)
}
let longGuidePath = RehearsalPath([.init(x: 0, z: 0), .init(x: 400, z: 0)])!
let capped = RehearsalGuideStop.build(path: longGuidePath, markers: [], landmarks: [], geometry: .init(features: many), leg: .outbound)
precondition(capped.count == 7 && capped.last?.kind == .arrival)
let reordered = RehearsalGuideStop.build(path: longGuidePath, markers: [], landmarks: [], geometry: .init(features: Array(many.reversed())), leg: .outbound)
precondition(capped == reordered)
var guide = RehearsalGuideState()
precondition(!guide.enabled && guide.encounter(from: 0, to: 1, stops: guideStops, leg: .outbound) == nil)
guide.start()
let firstGuide = guideStops[0]
precondition(guide.encounter(from: 0, to: 1, stops: guideStops, leg: .outbound) == firstGuide)
precondition(guide.count(guideStops, leg: .outbound) == 0)
precondition(guide.encounter(from: 0, to: 1, stops: guideStops, leg: .outbound) == nil)
guide.dismissPending()
precondition(guide.count(guideStops, leg: .outbound) == 0)
precondition(guide.encounter(from: firstGuide.fraction, to: 0, stops: guideStops, leg: .outbound) == nil)
precondition(guide.encounter(from: 0, to: firstGuide.fraction, stops: guideStops, leg: .outbound) == firstGuide)
guide.confirm()
guide.confirm()
precondition(guide.count(guideStops, leg: .outbound) == 1)
precondition(guide.count(guideStops, leg: .inbound) == 0)
precondition(guide.next(after: 0, stops: guideStops, leg: .outbound) != firstGuide)
precondition(guide.encounter(from: 0, to: 1, stops: guideStops, leg: .inbound) == firstGuide)
guide.confirm()
precondition(guide.count(guideStops, leg: .outbound) == 1 && guide.count(guideStops, leg: .inbound) == 1)
guide.start()
precondition(guide.enabled && guide.reviewed.isEmpty && guide.pending == nil)
guide.reset()
precondition(!guide.enabled && guide.reviewed.isEmpty)

precondition(RehearsalScenario.lost.stop(markers: corner.markers()) == 0.5)
precondition(RehearsalScenario.closed.stop(markers: corner.markers()) == 1)
var practice = RehearsalScenarioState()
var exerciseDelays = DelayAssumptions()
precondition(!practice.enabled)
precondition(!practice.encounter(from:0,to:1,stop:0.5,place:"current"))
practice.arm(.lost)
precondition(practice.enabled)
precondition(!practice.encounter(from:0,to:0.4,stop:0.5,place:"current"))
precondition(practice.encounter(from:0.4,to:0.6,stop:0.5,place:"current"))
precondition(practice.open && practice.triggered && practice.unavailable.isEmpty)
practice.consume(delays:&exerciseDelays)
precondition(exerciseDelays.detour && !practice.open)
precondition(!practice.encounter(from:0,to:1,stop:0.5,place:"current"))
practice.arm(.closed)
precondition(!practice.encounter(from:0,to:0.9,stop:1,place:"current"))
precondition(practice.encounter(from:0.9,to:1,stop:1,place:"current"))
precondition(practice.unavailable == ["current"] && practice.open)
practice.dismiss()
precondition(practice.unavailable.contains("current") && !practice.open)
practice.arm(.queue)
precondition(practice.encounter(from:0.9,to:1,stop:1,place:"other"))
practice.consume(delays:&exerciseDelays)
precondition(exerciseDelays.order && exerciseDelays.detour && !practice.unavailable.contains("other"))
practice.reset()
precondition(practice.unavailable.isEmpty && !practice.triggered && !practice.enabled)

"""
        with tempfile.TemporaryDirectory() as tmp:
            script = Path(tmp) / "RehearsalCheck.swift"
            script.write_text(source)
            result = subprocess.run(["swift", "-module-cache-path", tmp, str(script),
                                     str(ROOT / "contracts/yongsan_shops.json"), str(ROOT / "contracts/yongsan_rehearsal_osm.json"),
                                     str(ROOT / "contracts/yongsan_rehearsal_geometry.json"),
                                     str(ROOT / "contracts/yongsan_rehearsal_lines.json")],
                                    text=True, capture_output=True, timeout=120)
            self.assertEqual(result.returncode, 0, result.stderr)
