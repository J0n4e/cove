import XCTest
@testable import Cove

/// Translate / Sync run as background jobs in Bazarr; Cove waits for the job before rescanning.
final class BazarrJobsTests: XCTestCase {
    private let json = """
    {"data":[{"job_id":55,"job_name":"Synced movies with Radarr","status":"completed"},
             {"job_id":61,"job_name":"Translating from EN to RO using Gemini","status":"running"},
             {"job_id":62,"job_name":"Syncing /movies/Grin/Grin.ro.srt","status":"pending"}]}
    """

    func testDecode() {
        let j = BazarrDecode.jobs(Data(json.utf8))
        XCTAssertEqual(j.count, 3)
        XCTAssertEqual(j[1], BazarrJob(id: 61, name: "Translating from EN to RO using Gemini", status: "running"))
    }

    func testStartedOnlyNewMatchingJobs() {
        let j = BazarrDecode.jobs(Data(json.utf8))
        XCTAssertEqual(BazarrJobs.started(j, after: 60, action: .translate).map(\.id), [61])
        XCTAssertEqual(BazarrJobs.started(j, after: 60, action: .sync).map(\.id), [62])
        XCTAssertTrue(BazarrJobs.started(j, after: 0, action: .sync).allSatisfy { !$0.name.contains("Radarr") })
        XCTAssertTrue(BazarrJobs.started(j, after: 62, action: .translate).isEmpty)
    }

    func testState() {
        XCTAssertEqual(BazarrJobs.state([BazarrJob(id: 1, name: "Translated", status: "completed")]), .done)
        XCTAssertEqual(BazarrJobs.state([BazarrJob(id: 1, name: "Translating", status: "running")]), .running)
        XCTAssertEqual(BazarrJobs.state([BazarrJob(id: 1, name: "x", status: "pending")]), .running)
        XCTAssertEqual(BazarrJobs.state([BazarrJob(id: 1, name: "x", status: "failed")]), .failed)
        XCTAssertTrue(BazarrJobs.waits(.translate)); XCTAssertTrue(BazarrJobs.waits(.sync))
        XCTAssertFalse(BazarrJobs.waits(.delete))
    }

    func testRequest() {
        XCTAssertEqual(BazarrAPI.jobs().method, "GET")
        XCTAssertEqual(BazarrAPI.jobs().path, "/api/system/jobs")
    }
}
