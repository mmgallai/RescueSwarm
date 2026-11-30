import CoreML
import Foundation
import XCTest
@testable import RescueSwarmCore

final class TrainedValidationTests: XCTestCase {
    func testActualPipelinesOnCorrectedValidation() async throws {
        guard let path = ProcessInfo.processInfo.environment["TRAINED_VALIDATION"] else { throw XCTSkip("Dedicated trained-model workflow supplies corrected validation") }
        let root = URL(fileURLWithPath: path)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("manifest.json"))) as! [String: Any]
        let rows = manifest["images"] as! [[String:Any]]
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("App")
        let detector = try await PersonDetector.load(from: app.appendingPathComponent("YOLO26nD85.mlpackage"))
        let compiled = try await MLModel.compileModel(at: app.appendingPathComponent("DecisionD90.mlpackage"))
        let config = MLModelConfiguration(); config.computeUnits = .all
        let gate = try MLModel(contentsOf: compiled, configuration: config)
        let baseline = InferencePipeline(mode: .trained, detector: detector)
        let filtered = InferencePipeline(mode: .filtered, detector: detector, decision: gate)
        var results: [[String: Any]] = []
        for (task,row) in rows.enumerated() {
            let id = row["id"] as! String
            let data = try Data(contentsOf: root.appendingPathComponent(row["path"] as! String))
            let image = try InferencePipeline.upright(data)
            XCTAssertEqual(image.width,row["width"] as? Int); XCTAssertEqual(image.height,row["height"] as? Int)
            try Data(InferencePipeline.rgb(image)).write(to: root.appendingPathComponent(id + ".rgb"))
            let a = baseline.process(data,task:task,attempt:1,imageID:id)
            let b = filtered.process(data,task:task,attempt:1,imageID:id)
            XCTAssertEqual(a.status,"success",a.error ?? ""); XCTAssertEqual(b.status,"success",b.error ?? "")
            XCTAssertEqual(a.pipeline_metrics?.kept_patches.count,16)
            results.append(["id":id,"trained":try JSONSerialization.jsonObject(with:JSONEncoder().encode(a)),
                "filtered":try JSONSerialization.jsonObject(with:JSONEncoder().encode(b))])
            print("TRAINED_VALIDATION \(task + 1)/\(rows.count) \(id)")
        }
        try JSONSerialization.data(withJSONObject:results,options:[.prettyPrinted,.sortedKeys]).write(to:root.appendingPathComponent("swift-pipelines.json"))
    }
}
