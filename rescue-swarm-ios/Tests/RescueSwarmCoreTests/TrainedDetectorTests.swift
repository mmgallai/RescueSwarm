import CoreML
import Foundation
import XCTest
@testable import RescueSwarmCore

final class TrainedDetectorTests: XCTestCase {
    var app: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("App") }

    func testGeometryAndFailOpen() {
        let grid = PatchGeometry.grid(width: 1001, height: 751)
        XCTAssertEqual(grid.count, 16)
        XCTAssertEqual(grid.reduce(0) { $0 + $1.width * $1.height }, 1001 * 751)
        XCTAssertEqual(PatchGeometry.grid(width: 4000, height: 3000, overlap: true)[0], PatchRect(x: 0, y: 0, width: 1100, height: 825))
        XCTAssertEqual(PatchGeometry.kept(scores: Array(repeating: -.infinity, count: 16), cutoff: -3), Array(0..<16))
        XCTAssertEqual(PatchGeometry.kept(scores: [], cutoff: -3), Array(0..<16))
        var scores = Array(repeating: -4.0, count: 16); scores[2] = -2; scores[1] = -1; scores[3] = InferencePipeline.cutoff
        XCTAssertEqual(PatchGeometry.kept(scores: scores, cutoff: InferencePipeline.cutoff), [1, 2, 3])
        XCTAssertTrue(PatchGeometry.kept(scores: Array(repeating: -4, count: 16), cutoff: -3).isEmpty)
    }

    func testGlobalNMSDoesNotDoubleCountOverlappingCropBoxes() {
        let a = Detection(label: "person", confidence: 0.8, box_xyxy: [10,20,30,60])
        let duplicate = Detection(label: "person", confidence: 0.7, box_xyxy: [11,20,31,60])
        let b = Detection(label: "person", confidence: 0.6, box_xyxy: [100,100,120,140])
        XCTAssertEqual(PatchGeometry.nms([a,duplicate,b]), [a,b])
    }

    func testUprightDecodeAndInvalidCrop() throws {
        let image = try InferencePipeline.upright(jpeg(width: 200, height: 100, orientation: 6))
        XCTAssertEqual(image.width, 100); XCTAssertEqual(image.height, 200)
        XCTAssertThrowsError(try InferencePipeline.upright(Data("bad".utf8)))
        XCTAssertThrowsError(try DecisionPreparation.tensor(rgb: [0,0,0], width: 1, height: 1,
            rect: PatchRect(x:0,y:0,width:2,height:1)))
    }

    func testDecisionTensorMatchesAcrossRGBAndRGBA() throws {
        let width = 11, height = 9
        var rgb = [UInt8](), rgba = [UInt8]()
        for pixel in 0..<(width * height) {
            let channels = [UInt8(pixel), UInt8(255 - pixel), UInt8(pixel * 2)]
            rgb.append(contentsOf: channels)
            rgba.append(contentsOf: channels)
            rgba.append(UInt8(pixel % 3))
        }
        let rect = PatchRect(x: 2, y: 1, width: 7, height: 5)
        let reference = try DecisionPreparation.tensor(rgb: rgb, width: width, height: height, rect: rect)
        let actual = try DecisionPreparation.tensor(pixels: rgba, bytesPerPixel: 4, width: width,
                                                    height: height, rect: rect)
        let count = reference.count * MemoryLayout<Float>.size
        XCTAssertEqual(Data(bytes: actual.dataPointer, count: count), Data(bytes: reference.dataPointer, count: count))
    }

    func testPythonTensorAndScoreParity() async throws {
        guard let path = ProcessInfo.processInfo.environment["TRAINED_FIXTURES"] else { throw XCTSkip("Export workflow supplies Python reference tensors") }
        let root = URL(fileURLWithPath: path)
        let rows = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("fixtures.json"))) as! [[String: Any]]
        let gateURL = app.appendingPathComponent("DecisionD90.mlpackage")
        let compiled = try await MLModel.compileModel(at: gateURL)
        let config = MLModelConfiguration(); config.computeUnits = .cpuOnly
        let gate = try MLModel(contentsOf: compiled, configuration: config)
        var audit: [[String: Any]] = []
        for row in rows {
            let id = row["id"] as! String, w = row["width"] as! Int, h = row["height"] as! Int, r = row["rect"] as! [Int]
            let rgb = [UInt8](try Data(contentsOf: root.appendingPathComponent(id + ".rgb")))
            let tensor = try DecisionPreparation.tensor(rgb: rgb, width: w, height: h, rect: PatchRect(x:r[0], y:r[1], width:r[2], height:r[3]))
            let expected = try Data(contentsOf: root.appendingPathComponent(id + ".f32"))
            let values = expected.withUnsafeBytes { bytes in (0..<(expected.count/4)).map { Float(bitPattern: bytes.loadUnaligned(fromByteOffset: $0*4, as: UInt32.self)) } }
            let p = tensor.dataPointer.assumingMemoryBound(to: Float.self)
            let errors = values.indices.map { abs(values[$0] - p[$0]) }
            // Different fused arithmetic can move half-integer rounding by one intensity.
            XCTAssertLessThan(errors.max()!, 1.01 / (255 * 0.224))
            XCTAssertLessThan(errors.reduce(0,+)/Float(errors.count), 0.0001)
            let input = try MLDictionaryFeatureProvider(dictionary: ["pixels": MLFeatureValue(multiArray: tensor)])
            let prediction = try await gate.prediction(from: input)
            let score = try XCTUnwrap(prediction.featureValue(for: "score")?.multiArrayValue?[0].doubleValue)
            let reference = row["score"] as! Double
            XCTAssertEqual(score, reference, accuracy: 0.01)
            XCTAssertEqual(score >= InferencePipeline.cutoff, reference >= InferencePipeline.cutoff)
            audit.append(["id": id, "max_tensor_error": errors.max()!, "swift_score": score, "python_score": reference])
        }
        try JSONSerialization.data(withJSONObject: audit, options: [.prettyPrinted, .sortedKeys]).write(to: root.appendingPathComponent("swift-audit.json"))
    }

    func testActualTrainedModelsAndReportRoundTrip() async throws {
        let detector = try await PersonDetector.load(from: app.appendingPathComponent("YOLO26nD85.mlpackage"), computeUnits: .cpuOnly)
        let compiled = try await MLModel.compileModel(at: app.appendingPathComponent("DecisionD90.mlpackage"))
        let gate = try MLModel(contentsOf: compiled)
        for mode in [InferenceMode.trained, .filtered] {
            let pipeline = InferencePipeline(mode: mode, detector: detector, decision: gate)
            let result = pipeline.process(jpeg(width: 64,height: 48), task: 0, attempt: 1, imageID: "blank.jpg")
            XCTAssertEqual(result.status, "success", result.error ?? "")
            XCTAssertEqual(result.image_size, ImageSize(width:64,height:48))
            XCTAssertEqual(result.pipeline_metrics?.total_patches, 16)
            XCTAssertEqual(result.detector_config?.checkpoint_sha256, InferencePipeline.yoloSHA)
            XCTAssertNil(result.pipeline_metrics?.decision_fallback)
            let roundtrip = try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(result))
            XCTAssertEqual(roundtrip.pipeline_metrics?.kept_patches, result.pipeline_metrics?.kept_patches)
            XCTAssertEqual(roundtrip.detector_config, result.detector_config)
        }
        let fallback = InferencePipeline(mode: .filtered, detector: detector)
        let result = fallback.process(jpeg(width:64,height:48), task:0, attempt:1,imageID:"blank.jpg")
        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.pipeline_metrics?.kept_patches.count, 16)
        XCTAssertNotNil(result.pipeline_metrics?.decision_fallback)
        XCTAssertEqual(fallback.process(Data(),task:0,attempt:1,imageID:"bad").status,"failure")
        let cancelled = Task.detached {
            while !Task.isCancelled { await Task.yield() }
            return fallback.process(jpeg(width:64,height:48),task:0,attempt:1,imageID:"cancelled.jpg")
        }
        cancelled.cancel()
        let stopped = await cancelled.value
        XCTAssertEqual(stopped.status, "failure")
        XCTAssertTrue(stopped.error?.contains("CancellationError") == true)
        XCTAssertNil(stopped.pipeline_metrics) // Stop before decoding or evaluating a crop.
    }
}
